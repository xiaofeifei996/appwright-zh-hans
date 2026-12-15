import Foundation

/// What the person sees when getting the SDK fails: a short sentence-case title, one plain
/// sentence or two, and the action that helps. No implementation terms reach them.
public struct SDKProblem: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case signIn
        case openAgreement(URL)
        case retry
        case chooseFile
        case none
    }

    public let title: String
    public let message: String
    public let action: Action

    public static func download(_ error: SDKDownloadError) -> SDKProblem {
        switch error {
        case .sessionExpired:
            SDKProblem(title: "Sign in again", message: "Your Apple sign-in has expired. Sign in again to continue the download.", action: .signIn)
        case .agreementRequired(let url):
            SDKProblem(title: "Accept Apple's agreement",
                       message: "Apple needs you to accept the latest Apple Developer agreement before you can download. Accept it, then try again.",
                       action: .openAgreement(url))
        case .offline:
            SDKProblem(title: "You're offline", message: "Connect to the internet and try again. The download continues from where it stopped.",
                       action: .retry)
        case let .insufficientStorage(needed, available):
            SDKProblem(title: "Not enough storage",
                       message: "The download needs \(megabytes(needed)) free, and this iPhone has \(megabytes(available)). Free up some space and try again.",
                       action: .retry)
        case .checksumMismatch, .corruptDownload:
            SDKProblem(title: "The download was damaged", message: "Some files didn't arrive intact. Try again to download them.", action: .retry)
        case .rangeUnsupported:
            SDKProblem(title: "Apple's server can't send the SDK",
                       message: "Apple's server offered all of Xcode instead of just the iOS SDK. Try again later.", action: .retry)
        case .server:
            SDKProblem(title: "Apple's server isn't responding", message: "Try again in a few minutes.", action: .retry)
        case .unexpectedResponse:
            SDKProblem(title: "The download didn't start", message: "Apple's server answered in a way Appwright didn't expect. Try again.",
                       action: .retry)
        case .indexUnavailable:
            SDKProblem(title: "Can't prepare the download", message: "Appwright couldn't read its list of SDK files. Update Appwright, then try again.",
                       action: .none)
        case .updateRequired:
            SDKProblem(title: "Update Appwright", message: "This iOS SDK needs a newer version of Appwright.", action: .none)
        case .writeFailed:
            SDKProblem(title: "Couldn't save the SDK", message: "Free up some storage, then try again.", action: .retry)
        case .cancelled:
            SDKProblem(title: "Download cancelled", message: "Get the iOS SDK whenever you're ready to build.", action: .none)
        }
    }

    public static func importing(_ error: SDKImportError, version: String) -> SDKProblem {
        switch error {
        case .notASliceZip:
            SDKProblem(title: "Can't read this file", message: "Choose the SDK zip you made on your Mac.", action: .chooseFile)
        case .missingFile(let path):
            SDKProblem(title: "Files are missing",
                       message: "The zip doesn't include \(name(path)). Make it again on your Mac, then choose the new zip.", action: .chooseFile)
        case .checksumMismatch(let path):
            SDKProblem(title: "Wrong Xcode version",
                       message: "\(name(path)) doesn't match iOS \(version). Make the zip from Xcode \(version), then choose it again.", action: .chooseFile)
        case let .insufficientStorage(needed, available):
            SDKProblem(title: "Not enough storage",
                       message: "Importing needs \(megabytes(needed)) free, and this iPhone has \(megabytes(available)). Free up some space and try again.",
                       action: .chooseFile)
        case let .unsupportedVersion(declared):
            SDKProblem(title: "Can't use this SDK", message: "This version of Appwright can't use the iOS \(declared) SDK.", action: .chooseFile)
        case .indexUnavailable:
            SDKProblem(title: "Can't prepare the import", message: "Appwright couldn't read its list of SDK files. Update Appwright, then try again.",
                       action: .none)
        case .writeFailed:
            SDKProblem(title: "Couldn't save the SDK", message: "Free up some storage, then try again.", action: .chooseFile)
        }
    }

    static func megabytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .decimal)
    }

    private static func name(_ path: String) -> String { (path as NSString).lastPathComponent }
}
