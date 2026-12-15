import EditRunKit
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Where chat titles come from: Apple's on-device model when this device has it, otherwise nothing (the generator
/// then falls back to the first prompt's opening line). FoundationModels is weak-linked (project.yml) and every use is
/// behind `#available(iOS 26, *)`, so the app still launches on iOS 17-25.
enum ChatTitlerFactory {
    static func make() -> (any ChatTitling)? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.availability == .available {
            return FoundationModelsTitler()
        }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(iOS 26, *)
struct FoundationModelsTitler: ChatTitling {
    static let instructions = "Title this coding chat in 2 to 5 words, Title Case, no punctuation. Reply with the title only."

    func title(prompt: String, summary: String) async throws -> String {
        // A fresh session per title: nothing carries over between chats.
        let session = LanguageModelSession(instructions: Self.instructions)
        let input = "Request: \(prompt.prefix(ChatTitle.summaryLimit))\n\nResult: \(summary.prefix(ChatTitle.summaryLimit))"
        return try await session.respond(to: input).content
    }
}
#endif
