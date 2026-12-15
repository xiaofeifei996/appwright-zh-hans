import EditRunKit
import Foundation

// sdk-fetch-e2e --url <xip url> --index <index.json> --out <dir> [--profile device|mac] [--concurrency n] [--window-mb n]
//                [--cookie-env NAME] [--version 27.2]
// The device profile (default) is what the iPhone app uses.
// Installs the pinned iOS SDK into <out>/iphoneos-<ver>, the same way the app does. Without
// --cookie-env it talks to a local Range server with a dummy cookie. With it, the download cookie is read
// from that environment variable (a Cookie header value, as with-apple-cookie sets), for Apple's real host.
// --version picks the cataloged SDK (default: the newest). The index must match that pin.

struct DummySession: AppleSessionProvider {
    func downloadCookie() async throws -> AppleDownloadCookie { AppleDownloadCookie(name: "ADCDownloadAuth", value: "e2e-dummy")! }
}

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    return args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
}

guard let url = argument("--url").flatMap(URL.init(string:)), let indexPath = argument("--index"), let out = argument("--out") else {
    FileHandle.standardError.write(Data("usage: sdk-fetch-e2e --url <xip url> --index <index.json> --out <dir>\n".utf8))
    exit(2)
}

func config() -> SDKDownloadConfig {
    let base: SDKDownloadConfig = argument("--profile") == "mac" ? .mac : .device
    return SDKDownloadConfig(concurrency: argument("--concurrency").flatMap(Int.init) ?? base.concurrency,
                             window: argument("--window-mb").flatMap(Int.init).map { $0 << 20 } ?? base.window)
}

let catalog = SDKCatalog.Catalog.bundled
let pin = argument("--version").map { catalog.pin(sdkName: "iphoneos", version: $0) } ?? catalog.newest(sdkName: "iphoneos")
guard let pin else {
    FileHandle.standardError.write(Data("sdk-fetch-e2e: no cataloged iphoneos SDK \(argument("--version") ?? "")\n".utf8))
    exit(2)
}

let session: any AppleSessionProvider = argument("--cookie-env").map { EnvironmentAppleSession(variable: $0) } ?? DummySession()
let installer = SDKInstaller.live(
    loader: SDKIndexLoader(bundled: FileIndexSource(url: URL(fileURLWithPath: indexPath)), remote: nil, pin: pin),
    session: session, sdkRoot: URL(fileURLWithPath: out),
    config: config(), xipURL: url, cookieScope: CookieScope(origin: url))  // the origin is the URL given: a local server or Apple's host
let sampler = MemorySampler()
sampler.start()
let started = Date()
let reporter = Task {
    var lastTenth = -1
    for await p in installer.progress {
        let tenth = p.totalBytes > 0 ? p.completedBytes * 10 / p.totalBytes : 0
        if tenth != lastTenth || p.phase != .downloading {
            lastTenth = tenth
            print("progress \(p.phase) \(p.completedBytes / 1_000_000)/\(p.totalBytes / 1_000_000) MB")
        }
    }
}
do {
    try await installer.start()
    await reporter.value
    print(String(format: "installed in %.1f s", Date().timeIntervalSince(started)))
    let peak = sampler.stop()
    print(String(format: "peak footprint %.1f MB, peak malloc in use %.1f MB", Double(peak.footprint) / 1e6, Double(peak.inUse) / 1e6))
} catch let error as SDKDownloadError {
    print("error: \(error) — \(error.message)")
    exit(1)
}
