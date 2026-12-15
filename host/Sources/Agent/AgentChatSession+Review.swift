import EditRunKit
import Foundation

/// Fresh-context reviews of finished requests (see `AgentChat.review`). The session owns the task, so the card's Cancel
/// and the sheet closing behave like a request's.
extension AgentChatSession {
    /// What a request card's review control shows, given what is running or waiting.
    func reviewState(of request: AgentRequestSummary) -> AgentReviewButtonState {
        let isLocked = isBusy || pendingAsk != nil || pendingPause != nil || interrupted != nil || unusableReason != nil
        return AgentReviewButtonState.state(request: request, hasEnd: chat.reviewableRequestIndexes().contains(request.index),
                                            isLocked: isLocked, reviewingIndex: reviewingIndex)
    }

    /// Starts a review of one request. Does nothing while anything else runs or waits, or without a key.
    func review(_ requestIndex: Int) {
        guard !isBusy, pendingAsk == nil, pendingPause == nil, interrupted == nil, unusableReason == nil else { return }
        guard hasKeyForNextRequest else { needsKey = true; return }
        needsKey = false
        lastError = nil
        reviewErrors[requestIndex] = nil
        reviewingIndex = requestIndex
        reviewTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await chat.review(requestIndex: requestIndex)
            } catch is CancellationError {
                // Cancelled by the user: the earlier review, if any, stays.
            } catch {
                reviewErrors[requestIndex] = error.localizedDescription
            }
            reviewingIndex = nil
            reviewTask = nil
        }
    }

    func cancelReview() { reviewTask?.cancel() }

    /// Sends the selected findings to the agent as an ordinary new request. Returns false when none are selected.
    @discardableResult
    func fixReviewFindings(of request: AgentRequestSummary, selected: Set<Int>) -> Bool {
        guard let findings = request.review?.findings,
              let prompt = AgentReviewFixPrompt.make(requestNumber: request.index + 1, findings: findings, selected: selected)
        else { return false }
        send(prompt)
        return isRunning
    }
}
