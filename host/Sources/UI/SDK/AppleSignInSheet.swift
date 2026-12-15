import EditRunKit
import SwiftUI
import WebKit

/// Apple's sign-in, in a web view with a throwaway data store. It opens Apple's download page for the pinned
/// Xcode; after sign-in (2FA included) Apple sets its download session cookie and starts the download, which the
/// view cancels. Only `ADCDownloadAuth` is read, handed over in memory, and the store goes with the view.
struct AppleSignInSheet: View {
    let url: URL
    let onSignedIn: (AppleDownloadCookie) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            AppleSignInWebView(url: url, isLoading: $isLoading, onSignedIn: onSignedIn)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in to Apple")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    if isLoading { ToolbarItem(placement: .topBarTrailing) { ProgressView() } }
                }
        }
    }
}

private struct AppleSignInWebView: UIViewRepresentable {
    static let cookieName = "ADCDownloadAuth"
    static let downloadHost = "download.developer.apple.com"

    let url: URL
    @Binding var isLoading: Bool
    let onSignedIn: (AppleDownloadCookie) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        view.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        private let parent: AppleSignInWebView
        private var isDone = false

        init(parent: AppleSignInWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            // The download itself starts once the session is set: stop it and read the session instead.
            guard navigationResponse.response.url?.host == AppleSignInWebView.downloadHost else { return .allow }
            await harvest(from: webView.configuration.websiteDataStore.httpCookieStore)
            return .cancel
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { parent.isLoading = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.isLoading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { parent.isLoading = false }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in await harvest(from: cookieStore) }
        }

        @MainActor private func harvest(from store: WKHTTPCookieStore) async {
            guard !isDone else { return }
            let cookies = await store.allCookies()
            guard let match = cookies.first(where: { $0.name == AppleSignInWebView.cookieName && AppleDownloadCookie.isAppleDomain($0.domain) }),
                  let cookie = AppleDownloadCookie(name: match.name, value: match.value) else { return }
            isDone = true
            parent.onSignedIn(cookie)
        }
    }
}
