import Foundation

extension AgentRunner {
    /// Runs the turn's calls in order and appends their results as one user message. A call that already has a result
    /// in `pendingResults` is skipped, and `resumingAt` names the `run` call whose log row was written before the pause.
    /// `cutOff` names a call that must not run because the turn's output may have ended inside it; it gets an error.
    func runCalls(_ calls: [(id: String, name: String, input: JSONValue?)], resumingAt: String?, cutOff: String? = nil,
                  _ state: inout LoopState) async -> Outcome? {
        state.nudged = false
        for call in calls {
            if Task.isCancelled { return .cancelled }
            if pendingResults.contains(where: { if case .toolResult(let id, _, _, _, _) = $0 { id == call.id } else { false } }) {
                continue
            }
            if call.id == cutOff {
                pendingResults.append(.toolResult(toolUseID: call.id, text: Self.cutOffCall, isError: true))
                append(.toolError(name: call.name, message: Self.cutOffCall))
                continue
            }
            switch ToolValidator.validate(name: call.name, input: call.input) {
            case .failure(let error):
                pendingResults.append(.toolResult(toolUseID: call.id, text: error.message, isError: true))
                append(.toolError(name: call.name, message: error.message))
            case .success(.askUser(let questions)):
                switch await ask(AgentQuestionBatch(toolUseID: call.id, questions: questions), alone: calls.count == 1,
                                 &state) {
                case .stop(let outcome): return outcome
                case .result(let text, let isError):
                    pendingResults.append(.toolResult(toolUseID: call.id, text: text, isError: isError))
                    if isError { append(.toolError(name: call.name, message: text)) }
                }
            case .success(.requestNetworkAccess(let request)):
                switch await requestNetwork(request, callID: call.id, alone: calls.count == 1, &state) {
                case .stop(let outcome): return outcome
                case .result(let text, let isError):
                    pendingResults.append(.toolResult(toolUseID: call.id, text: text, isError: isError))
                    if isError { append(.toolError(name: call.name, message: text)) }
                }
            case .success(.run(let seconds, let screenshot, let steps)):
                if call.id != resumingAt { append(.toolCall(name: call.name, target: nil)) }
                switch await runTool(seconds: seconds, screenshot: screenshot, steps: steps, callID: call.id, &state) {
                case .stop(let outcome): return outcome
                case .result(let text, let isError, let shots):
                    pendingResults.append(.toolResult(toolUseID: call.id, text: text, isError: isError, screenshots: shots))
                    if isError { append(.toolError(name: call.name, message: text)) }
                }
            case .success(.designGuide(let topic)):
                append(.toolCall(name: call.name, target: topic))
                let (text, isError) = readGuide(topic)
                pendingResults.append(.toolResult(toolUseID: call.id, text: text, isError: isError))
                if isError { append(.toolError(name: call.name, message: text)) }
            case .success(.appleDocs(let path)):
                append(.toolCall(name: call.name, target: path))
                guard let (text, isError) = await lookUpDocs(path) else { return .cancelled }
                pendingResults.append(.toolResult(toolUseID: call.id, text: text, isError: isError))
                if isError { append(.toolError(name: call.name, message: text)) }
            case .success(.readPage(let url, let slice)):
                append(.toolCall(name: call.name, target: url))
                guard let (text, isError) = await readPage(url: url, slice: slice) else { return .cancelled }
                pendingResults.append(.toolResult(toolUseID: call.id, text: text, isError: isError))
                if isError { append(.toolError(name: call.name, message: text)) }
            case .success(.webSearch(let query)):
                append(.toolCall(name: call.name, target: query))
                guard let (text, isError) = await searchWeb(query) else { return .cancelled }
                pendingResults.append(.toolResult(toolUseID: call.id, text: text, isError: isError))
                if isError { append(.toolError(name: call.name, message: text)) }
            case .success(.downloadAsset(let url, let name)):
                append(.toolCall(name: call.name, target: name))
                guard let (text, isError) = await downloadAsset(url: url, name: name, &state) else { return .cancelled }
                pendingResults.append(.toolResult(toolUseID: call.id, text: text, isError: isError))
                if isError { append(.toolError(name: call.name, message: text)) }
            case .success(let tool):
                append(.toolCall(name: call.name, target: Self.target(of: tool)))
                if let message = countAttachmentCall(tool) ?? countPackageCall(tool) {
                    pendingResults.append(.toolResult(toolUseID: call.id, text: message, isError: true))
                    append(.toolError(name: call.name, message: message))
                    continue
                }
                phase = tool == .build ? .building : .tool(name: call.name)
                let outcome = await perform(tool)
                pendingResults.append(.toolResult(toolUseID: call.id, text: outcome.text, isError: outcome.isError,
                                                  attachment: outcome.attachment))
                if case .viewAttachment(let name) = tool, !outcome.isError {
                    append(.viewedAttachment(name: outcome.attachment?.name ?? name))
                }
                if let stop = record(outcome, of: call.name, &state) { return stop }
            }
        }
        // A cancel during the round's last tool must not deliver: the text stays queued for the chat to hand back.
        if Task.isCancelled { return .cancelled }
        deliverQueued()
        messages.append(AgentMessage(role: .user, content: pendingResults))
        pendingResults = []
        onCheckpoint(messages)
        return nil
    }

    enum AskResult {
        case result(text: String, isError: Bool)
        case stop(Outcome)
    }

    /// Runs an `ask_user` call: an error result if it can't be honoured, otherwise pauses the run on the user's
    /// answers. The thread already ends with the assistant's `tool_use` (it is the turn's only call), and it is
    /// checkpointed before waiting so a relaunch can resume it.
    func ask(_ batch: AgentQuestionBatch, alone: Bool, _ state: inout LoopState) async -> AskResult {
        guard alone else { return .result(text: Self.askNotAlone, isError: true) }
        guard askRounds < caps.maxAskRounds else {
            return .result(text: Self.askRoundsExhausted(caps.maxAskRounds), isError: true)
        }
        guard let askUser else { return .result(text: Self.askUnavailable, isError: true) }

        askRounds += 1
        append(.askedQuestions(count: batch.questions.count))
        phase = .asking(batch)
        loopSnapshot = state
        onCheckpoint(messages)
        let asked = clock()
        askStartedAt = asked
        let answers: [AgentAnswer]
        do { answers = try await askUser(batch) } catch {
            endAsk(since: asked)
            return .stop(Task.isCancelled || error is CancellationError ? .cancelled
                         : .apiError("the question handler failed: \(error.localizedDescription)"))
        }
        endAsk(since: asked)
        if Task.isCancelled { return .stop(.cancelled) }
        if let problem = AskUser.problem(in: answers, for: batch.questions) { return .stop(.apiError("invalid answers: \(problem)")) }

        let decided = answers.filter(\.youDecide).count
        questionRounds.append(QuestionRound(asked: batch.questions.count, answered: batch.questions.count - decided))
        return .result(text: AskUser.result(for: batch.questions, answers: answers), isError: false)
    }

    /// Runs a `request_network_access` call. A domain the project already approved is answered at once; otherwise the run
    /// waits on an approval batch exactly like `ask_user` (checkpointed first, so a relaunch can resume it). The chat
    /// saves an approval when it delivers the answer, so the project's list is the one record of what was approved.
    func requestNetwork(_ request: NetworkAccessRequest, callID: String, alone: Bool,
                                _ state: inout LoopState) async -> AskResult {
        let domain = request.domain.value
        guard alone else { return .result(text: RequestNetworkAccess.alone, isError: true) }
        if executor.approvedDomains().contains(domain) {
            append(.networkAccess(domain: domain, approved: true))
            return .result(text: RequestNetworkAccess.alreadyApproved(domain: domain), isError: false)
        }
        let asked = log.filter { if case .askedNetworkAccess = $0.kind { true } else { false } }.count
        guard asked < caps.maxNetworkRequests else {
            return .result(text: Self.networkRequestsExhausted(caps.maxNetworkRequests), isError: true)
        }
        guard let askUser else { return .result(text: RequestNetworkAccess.unavailable, isError: true) }

        let batch = RequestNetworkAccess.batch(toolUseID: callID, request: request)
        append(.askedNetworkAccess(domain: domain))
        phase = .asking(batch)
        loopSnapshot = state
        onCheckpoint(messages)
        let start = clock()
        askStartedAt = start
        let answers: [AgentAnswer]
        do { answers = try await askUser(batch) } catch {
            endAsk(since: start)
            return .stop(Task.isCancelled || error is CancellationError ? .cancelled
                         : .apiError("the question handler failed: \(error.localizedDescription)"))
        }
        endAsk(since: start)
        if Task.isCancelled { return .stop(.cancelled) }
        if let problem = AskUser.problem(in: answers, for: batch.questions) { return .stop(.apiError("invalid answers: \(problem)")) }
        append(.networkAccess(domain: domain, approved: batch.isApproved(by: answers)))
        return .result(text: batch.resultText(for: answers), isError: false)
    }

    func endAsk(since start: Date) {
        askingSeconds += clock().timeIntervalSince(start)
        askStartedAt = nil
        // The final checkpoint of a run that ends here must not look like a pause.
        phase = .tool(name: AskUser.name)
    }

    /// A build is run on its own task so cancelling the run doesn't abandon it half-way.
    func perform(_ tool: ToolCall) async -> ToolOutcome {
        guard tool == .build else { return await executor.run(tool) }
        return await Task { await self.executor.run(tool) }.value
    }

    func record(_ outcome: ToolOutcome, of tool: String, _ state: inout LoopState) -> Outcome? {
        if outcome.effect.changesProject { state.changedProject = true }
        switch outcome.effect {
        case .none:
            if outcome.isError { append(.toolError(name: tool, message: outcome.text)) }
        case .wroteFile(let name, let bytes, let change):
            state.dirty = true
            let entry = append(.fileWritten(name: name, bytes: bytes, linesAdded: change.added,
                                            linesRemoved: change.removed))
            hunks[entry.id] = change.hunk
        case .deletedFile(let name):
            state.dirty = true
            append(.fileDeleted(name: name))
        case .wroteAsset(let name, let bytes, let change):
            state.dirty = true  // the guest bundle must be repackaged with the new assets
            append(.assetWritten(name: name, bytes: bytes, linesAdded: change?.added, linesRemoved: change?.removed))
        case .deletedAsset(let name):
            state.dirty = true
            append(.assetDeleted(name: name))
        case .addedToApp(let attachment, let asset, let bytes):
            state.dirty = true  // the guest bundle must be repackaged with the copied asset
            append(.addedToApp(attachment: attachment, asset: asset, bytes: bytes))
        case .addedPackage(let package, let project):
            packageRecords = project.map(PackageRecord.init)
            append(.addedPackage(name: package.name, tag: package.tag, license: package.license))
        case .removedPackage(let name, let project):
            state.dirty = true  // code that imported it no longer builds, so the last build is stale
            packageRecords = project.map(PackageRecord.init)
            append(.removedPackage(name: name))
        case .setIcon(_, let name):
            // nothing the build or the run's files depend on
            if let name { append(.namedApp(name: name)) }
        case .updatedNotes:
            append(.updatedNotes)  // agent/notes.md is outside the build and the run's files
        case .renamedApp(let name):
            append(.renamedApp(name: name))  // nothing the build or the run's files depend on
        case .built(.succeeded):
            for package in outcome.compiledPackages {
                append(.compiledPackage(name: package.name, index: package.index, total: package.total,
                                        milliseconds: package.milliseconds))
            }
            builds += 1
            state.lastBuildSucceeded = true
            state.dirty = false
            state.lastRun = nil
            state.nudgedAboutCrash = false
            lastRunReport = nil
            append(.build(succeeded: true, errorCount: 0, errors: nil))
        case .built(.failed(let diagnostics)):
            builds += 1
            failedBuilds += 1
            state.lastBuildSucceeded = false
            append(.build(succeeded: false, errorCount: diagnostics.filter { $0.severity == .error }.count,
                          errors: AgentBuildError.first(diagnostics)))
            if failedBuilds >= caps.maxFailedBuilds { return .failedBuilds(diagnostics) }
        case .built(.unavailable(let reason)):
            return .buildUnavailable(reason)
        }
        return nil
    }

    func finishOrNudge(_ state: inout LoopState) async -> Outcome? {
        if state.lastBuildSucceeded && !state.dirty { return await finishBuilt(&state) }
        // Nothing in the project changed and the agent said something: that is the answer, so there is nothing to build.
        if !state.changedProject, !(Self.finalReply(in: messages)?.isEmpty ?? true) { return .answered }
        if state.nudged { return .endedWithoutBuild }
        state.nudged = true
        messages.append(AgentMessage(role: .user, content: [.text(Self.nudge)]))
        return nil
    }

    // MARK: Design guidance

    func readGuide(_ topic: String) -> (text: String, isError: Bool) {
        guard let reference else { return (Self.referenceUnavailable, true) }
        switch DesignGuideCatalog.read(topic, from: reference.guide) {
        case .failure(let error): return (error.message, true)
        case .success(let text):
            designGuideReads += 1
            append(.readDesignGuide(topic: topic))
            return (text, false)
        }
    }

    /// Nil when the run was cancelled during the fetch. Every lookup counts toward the cap: failures, and cache hits too
    /// (accepted: the cap bounds the model's own habit of looking things up, not network requests).
    func lookUpDocs(_ path: String) async -> (text: String, isError: Bool)? {
        guard let reference else { return (Self.referenceUnavailable, true) }
        guard docsLookups < caps.maxDocsLookups else { return (Self.docsCapReached(caps.maxDocsLookups), true) }
        phase = .tool(name: "apple_docs")
        let result: DocsResult
        do { result = try await reference.docs.lookup(path) } catch { return nil }
        if Task.isCancelled { return nil }
        docsLookups += 1
        switch result {
        case .page(let page):
            append(.lookedUpDocs(path: path, label: page.label))
            return (page.text, false)
        case .error(let message): return (message, true)
        }
    }

    // MARK: Web

    /// Nil when the run was cancelled during the read. Every call counts toward the cap, failures and repeats too, so
    /// the cap bounds the model's own habit rather than network requests.
    func readPage(url: String, slice: PageSlice) async -> (text: String, isError: Bool)? {
        guard let web else { return (Self.webUnavailable, true) }
        guard pageReads < caps.maxPageReads else { return (Self.pageReadCapReached(caps.maxPageReads), true) }
        pageReads += 1
        phase = .tool(name: AgentTools.readPageName)
        let result: WebReadResult
        do { result = try await web.reader.read(url: url, slice: slice) } catch { return nil }
        if Task.isCancelled { return nil }
        switch result {
        case .page(let text, let title, let host, let bytes):
            append(.readPage(url: url, title: title, host: host, slice: slice, bytes: bytes))
            return (text, false)
        case .error(let message): return (message, true)
        }
    }

    func searchWeb(_ query: String) async -> (text: String, isError: Bool)? {
        guard let web else { return (Self.webUnavailable, true) }
        guard let search = web.search else { return (BraveSearchClient.noKeyMessage, true) }
        guard webSearches < caps.maxWebSearches else { return (Self.searchCapReached(caps.maxWebSearches), true) }
        webSearches += 1
        phase = .tool(name: AgentTools.webSearchName)
        let result: WebSearchResult
        do { result = try await search.search(query) } catch { return nil }
        if Task.isCancelled { return nil }
        switch result {
        case .results(let hits):
            append(.searchedWeb(query: query, results: hits.count))
            return (WebSearchFormatter.text(query: query, hits: hits), false)
        case .error(let message): return (message, true)
        }
    }

    // MARK: Attachments

    /// Counts a `view_attachment` or `add_to_app` call, failed ones included. Returns the cap message instead when the
    /// request has used its calls; nil for every other tool and for a call within the cap.
    func countAttachmentCall(_ tool: ToolCall) -> String? {
        switch tool {
        case .viewAttachment:
            guard attachmentViews < caps.maxAttachmentViews else { return Self.attachmentViewCapReached(caps.maxAttachmentViews) }
            attachmentViews += 1
        case .addToApp:
            guard addedToApp < caps.maxAddToApp else { return Self.addToAppCapReached(caps.maxAddToApp) }
            addedToApp += 1
        default: break
        }
        return nil
    }

    /// Counts an `add_package` call, failed ones included; the cap message instead once the request has used its calls.
    func countPackageCall(_ tool: ToolCall) -> String? {
        guard case .addPackage = tool else { return nil }
        guard packageAdds < caps.maxPackageAdds else { return Self.packageCapReached(caps.maxPackageAdds) }
        packageAdds += 1
        return nil
    }

    // MARK: Downloads

    /// Nil when the run was cancelled during the download. Every call counts toward the cap, failures too, so a retry
    /// loop can't probe hosts without limit.
    func downloadAsset(url: String, name: String, _ state: inout LoopState) async -> (text: String, isError: Bool)? {
        guard let assets else { return (Self.downloadsUnavailable, true) }
        guard downloadCalls < caps.maxDownloads else { return (Self.downloadCapReached(caps.maxDownloads), true) }
        downloadCalls += 1
        phase = .tool(name: "download_asset")
        let result = await assets.download(url: url, name: name, into: executor.assetStore(), swiftFiles: executor.fileNames(),
                                          executableName: executor.executableName())
        if Task.isCancelled { return nil }
        switch result {
        case .failed(let message): return (message, true)
        case .downloaded(let stored, let bytes, let host):
            state.dirty = true  // the guest bundle must be repackaged with the new asset
            state.changedProject = true
            append(.assetDownloaded(name: stored, bytes: bytes, host: host))
            return ("Downloaded \(stored) (\(AssetSize.label(bytes))) from \(host).", false)
        }
    }
}
