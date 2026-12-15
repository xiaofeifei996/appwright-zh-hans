import EditRunKit
import SwiftUI

/// The agent asking to use a network domain: the globe, the domain in monospace, the agent's reason and Allow /
/// Don't Allow. Meant to sit inside a `List` section, in place of the question cards.
struct NetworkApprovalCard: View {
    let approval: NetworkApproval
    let onDecide: (_ allow: Bool) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text("Allow network access?").font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "globe").foregroundStyle(.tint)
            }
            Text(AgentFormat.breakable(approval.domain))
                .font(.body.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(approval.domain)
            Text(approval.reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if approval.isLocal {
                Label("On your local network", systemImage: "wifi")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            buttons
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var buttons: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button { onDecide(true) } label: { Text("Allow").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
            Button { onDecide(false) } label: { Text("Don't Allow").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
        }
        .controlSize(.large)
    }
}
