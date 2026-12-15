import EditRunKit
import SwiftUI

/// The network domains the user approved for this app. Swipe to remove one; removing is off while an agent request
/// runs, like every other change to the project.
struct NetworkAccessSheet: View {
    let domains: [String]
    let isLocked: Bool
    let onRemove: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(domains, id: \.self) { domain in
                        NetworkDomainRow(domain: domain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Remove", systemImage: "trash", role: .destructive) { onRemove(domain) }
                                    .disabled(isLocked)
                            }
                            .contextMenu {
                                Button("Remove", systemImage: "trash", role: .destructive) { onRemove(domain) }
                                    .disabled(isLocked)
                            }
                    }
                } footer: {
                    Text("The agent asks before it writes code that connects to a new domain. This is your permission, "
                         + "not a firewall: nothing blocks the app at run time.")
                }
            }
            .overlay {
                if domains.isEmpty {
                    ContentUnavailableView("No Domains", systemImage: "globe",
                                           description: Text("Servers you allow the agent to use for this app appear here."))
                }
            }
            .navigationTitle("Network Access")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { SheetCloseButton() } }
        }
    }
}

private struct NetworkDomainRow: View {
    let domain: String

    private var isLocal: Bool {
        if case .success(let parsed) = NetworkDomain.parse(domain) { parsed.isLocal } else { false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(AgentFormat.breakable(domain))
                .font(.body.monospaced())
                .accessibilityLabel(domain)
            if isLocal {
                Text("On your local network").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
