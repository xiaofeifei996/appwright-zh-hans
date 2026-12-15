import Foundation

/// Launch arguments for screenshot scenes, demos and e2e scripts. Release builds see none: every read of the
/// process's arguments for those goes through here, so it compiles away outside DEBUG.
enum DebugLaunch {
    static var arguments: [String] {
        #if DEBUG
        ProcessInfo.processInfo.arguments
        #else
        []
        #endif
    }

    /// The argument after `flag`, for scene flags that take a value (`-missing-sdk-project 27.3`).
    static func value(after flag: String) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    static func contains(_ flag: String) -> Bool { arguments.contains(flag) }

    static func containsAny(of flags: Set<String>) -> Bool { !flags.isDisjoint(with: arguments) }

    /// `-ui-demo <scene> -ui-demo-scroll-bottom`: screenshot scenes that show the end of a long form.
    @MainActor static var startsScrolledToBottom: Bool {
        #if DEBUG
        UIDemo.startsScrolledToBottom(arguments)
        #else
        false
        #endif
    }
}
