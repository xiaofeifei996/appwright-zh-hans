import Foundation

extension AgentChat {
    /// The requests whose start and end states are still saved, so a review is possible (the card's Review button shows
    /// for these, unlocked). Undo and pruning remove a request's states, and with them its place here.
    public func reviewableRequestIndexes() -> Set<Int> {
        Set((thread?.requests ?? []).compactMap { request in
            guard request.outcome != "answered", let id = request.snapshotID, snapshots.hasEnd(id: id) else { return nil }
            return request.index
        })
    }

    /// Reviews one finished request with a fresh-context reviewer (see `AgentReviewer`): no chat history, only the
    /// request's prompt, the diff between its start and end snapshots, and read-only tools over the end snapshot.
    /// The result replaces any earlier review of the request and is saved with the thread. A failed or cancelled review
    /// changes nothing. The chat is locked (`isBusy`) for the duration, so no request runs against the thread meanwhile.
    ///
    /// Throws `busy` while a request or another review runs, `awaitingAnswer`/`paused` while the agent waits on the user,
    /// `reviewUnavailable` when the request can't be reviewed, `CancellationError` on cancel.
    @discardableResult
    public func review(requestIndex: Int) async throws -> AgentReview {
        guard !isBusy else { throw AgentChatError.busy }
        guard pendingAsk == nil else { throw AgentChatError.awaitingAnswer }
        guard pendingPause == nil else { throw AgentChatError.paused }
        guard interrupted == nil, let current = thread,
              let request = current.requests.first(where: { $0.index == requestIndex }), request.outcome != "answered",
              let id = request.snapshotID,
              let before = try snapshots.sources(id: id), let after = try snapshots.endSources(id: id) else {
            throw AgentChatError.reviewUnavailable
        }
        isReviewing = true
        defer { isReviewing = false; reviewLiveCost = nil }
        let input = AgentReviewInput.make(intent: request.prompt, before: before.files, after: after.files,
                                          otherChanges: AgentReviewInput.otherChanges(in: request.log))
        let model = resolveModel(current.provider, current.model)
        let result = try await AgentReviewer(backend: makeBackend(model), clock: clock)
            .run(input: input, sources: after, model: model, onCost: { [self] in reviewLiveCost = $0 })

        // The lock kept the thread as it was; it is matched by identity anyway, in case a future caller loosens that.
        guard var latest = thread,
              let position = latest.requests.firstIndex(where: { $0.index == request.index && $0.firstMessageIndex == request.firstMessageIndex })
        else { return result }
        latest.requests[position].replaceReview(with: result)
        thread = latest
        save(latest)
        return result
    }
}
