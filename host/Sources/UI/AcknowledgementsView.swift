import SwiftUI

/// The app's license and the third-party licenses it ships, read from the bundled files.
struct AcknowledgementsView: View {
    struct Document: Identifiable {
        let id: String
        let title: String
        let text: String
    }

    static let documents: [Document] = {
        let vendored = "LICENSES", others = "third-party-licenses"
        let entries: [(id: String, title: String, file: String, ext: String?, subdirectory: String?)] = [
            ("notice", "Notice", "NOTICE", nil, nil),
            ("license", "Appwright (AGPL-3.0)", "LICENSE", nil, nil),
            ("lc", "LiveContainer (AGPL-3.0)", "LiveContainer-LICENSE", nil, vendored),
            ("zsign", "zsign (MIT)", "zsign-LICENSE", nil, vendored),
            ("openssl", "OpenSSL (Apache-2.0)", "OpenSSL-LICENSE", "txt", vendored),
            ("litehook", "litehook (MIT)", "litehook-LICENSE", nil, vendored),
            ("runestone", "Runestone (MIT)", "Runestone-LICENSE", nil, others),
            ("swiftsoup", "SwiftSoup (MIT)", "SwiftSoup-LICENSE", nil, others),
            ("tsl", "TreeSitterLanguages (MIT)", "TreeSitterLanguages-LICENSE", nil, others),
            ("ts", "tree-sitter (MIT)", "tree-sitter-LICENSE", nil, others),
            ("tss", "tree-sitter-swift (MIT)", "tree-sitter-swift-LICENSE", nil, others),
            ("swift", "Swift compiler (Apache-2.0)", "Swift-LICENSE", "txt", others),
            ("swiftsyntax", "swift-syntax (Apache-2.0)", "swift-syntax-LICENSE", "txt", others),
            ("llvm", "LLVM and lld (Apache-2.0 with LLVM Exceptions)", "LLVM-LICENSE", "txt", others),
            ("cmark", "cmark-gfm (BSD-2-Clause)", "cmark-gfm-LICENSE", nil, others),
        ]
        return entries.map { entry in
            let text = Bundle.main.url(forResource: entry.file, withExtension: entry.ext, subdirectory: entry.subdirectory)
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            // A missing file stays visible: a license that silently drops out of the list is a legal gap.
            return Document(id: entry.id, title: entry.title, text: text ?? "The license file for \(entry.title) is missing from this build.")
        }
    }()

    var body: some View {
        List(Self.documents) { document in
            NavigationLink { DocumentView(document: document) } label: {
                // At accessibility sizes a long name shrinks to fit two lines instead of breaking mid-word.
                Text(document.title).lineLimit(2).minimumScaleFactor(0.4)
            }
        }
        .overlay {
            if Self.documents.isEmpty {
                ContentUnavailableView("No Licenses Bundled", systemImage: "doc.text")
            }
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct DocumentView: View {
        let document: Document

        var body: some View {
            ScrollView {
                Text(document.text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(document.title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
