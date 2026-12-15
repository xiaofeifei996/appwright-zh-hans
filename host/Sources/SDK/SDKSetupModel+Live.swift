import EditRunKit
import Foundation
import UIKit

extension SDKLibrary {
    /// The app's library: the indexes the catalog names, Application Support for the SDKs, URLSession downloads.
    static func live(catalog: SDKCatalog.Catalog, projectsRoot: URL, bundleResources: URL, buildPlatform: BuildPlatform) -> SDKLibrary {
        let locator = SDKLocator(sdkRoot: SDKLocator.defaultRoot(), bundleResources: bundleResources, catalog: catalog)
        func loader(_ pin: SDKCatalog.Pin) -> SDKIndexLoader {
            let index = bundleResources.appendingPathComponent("SDKIndex/\(pin.resourceName).json")
            return SDKIndexLoader(bundled: FileIndexSource(url: index), remote: nil, pin: pin)
        }
        return SDKLibrary(
            catalog: catalog, locator: locator, buildPlatform: buildPlatform,
            defaults: SDKDefaults(storage: .standard, catalog: catalog),
            makeInstaller: { pin, session in
                SDKInstaller.live(loader: loader(pin), session: session, sdkRoot: locator.sdkRoot, toolchain: ToolchainLock.gate)
            },
            loadSizes: { pin in
                (try? await loader(pin).load()).map {
                    SDKSetupModel.Sizes(download: $0.totals.downloadBytes, installed: $0.totals.installedBytes, xipURL: $0.xip.url)
                }
            },
            projectsUsing: { version in ProjectStore(root: projectsRoot).projects(usingSDK: version).map(\.name) },
            setIdleTimerDisabled: { UIApplication.shared.isIdleTimerDisabled = $0 })
    }
}
