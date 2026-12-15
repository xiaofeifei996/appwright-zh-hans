import EditRunKit
import SwiftUI
import UIKit
import os

/// Import screenshot scenes (`-ui-demo import-…`): a GitHub fetch that writes a scripted tree instead of downloading,
/// and what the project list does on launch.
struct ImportDemo {
    enum Start {
        /// The + menu, opened the way a tap opens it.
        case menu
        /// The GitHub sheet, empty or with `gitHubText` typed.
        case gitHubSheet
        /// The GitHub sheet with this typed and Import tapped.
        case gitHubSheetSubmitted(String)
        /// An import run straight from the list (collision, report).
        case gitHub(String)
        /// A collision, then Replace tapped while the target's agent is busy.
        case gitHubThenReplace(String)
    }

    let start: Start
    var gitHubText = ""
    /// Every project's agent counts as busy, so Replace is refused.
    var isAgentBusy = false
    var fetchGitHub: ProjectImportModel.FetchGitHub?

    /// A fetch that writes `files` as the repo and records it as `o/r` at `main`.
    static func repo(_ files: [String: Data], repo: String = "octo/weather") -> ProjectImportModel.FetchGitHub {
        { _, work in
            let root = work.appendingPathComponent("repo")
            for (path, data) in files {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
            return GitHubRepoFetch(root: root, origin: ProjectOrigin(repo: repo, ref: "main", sha: String(repeating: "0", count: 40)))
        }
    }

    /// Screenshots only: SwiftUI has no way to open a toolbar menu, so this finds the navigation bar's menu button and
    /// asks its context menu interaction to present, as a tap would.
    @MainActor
    static func openMenu(labeled label: String) async {
        #if DEBUG
        let log = Logger(subsystem: "studio.blackpaw.appwright", category: "ui-demo")
        try? await Task.sleep(for: .seconds(1.5))
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        let bars = windows.flatMap { all(UINavigationBar.self, in: $0) }
        let items = bars.compactMap(\.topItem).flatMap { ($0.rightBarButtonItems ?? []) + $0.trailingItemGroups.flatMap(\.barButtonItems) }
        let menuItems = items.filter { $0.menu != nil }
        log.notice("menu opener: \(bars.count) bars, \(items.count) items, \(menuItems.count) with menus")
        let interactions = menuItems.compactMap { $0.value(forKey: "view") as? UIView }
            .flatMap { [$0] + all(UIView.self, in: $0) }
            .flatMap { view in view.interactions.compactMap { $0 as? UIContextMenuInteraction }.map { (view, $0) } }
        guard let (view, interaction) = interactions.first else { log.notice("menu opener: no interaction"); return }
        let selector = NSSelectorFromString("_presentMenuAtLocation:")
        guard let method = class_getInstanceMethod(type(of: interaction), selector) else {
            log.notice("menu opener: no present method"); return
        }
        typealias Present = @convention(c) (AnyObject, Selector, CGPoint) -> Void
        let present = unsafeBitCast(method_getImplementation(method), to: Present.self)
        present(interaction, selector, CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        log.notice("menu opener: presented")
        #endif
    }

    private static func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + all(type, in: $0) }
    }
}
