import EditRunKit
import SwiftUI

/// The app's scheduled notifications (P-12): what it asked Appwright to deliver, soonest first, with Remove All.
struct GuestNotificationsSheet: View {
    let projectID: UUID
    /// nil when notifications aren't wired (the list stays empty).
    let scheduler: GuestNotificationScheduler?

    @State private var rows: [GuestNotificationList.Row]?
    @State private var isConfirmingRemoveAll = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Notifications")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { SheetCloseButton() } }
                .safeAreaInset(edge: .bottom) { if rows?.isEmpty == false { removeAllBar } }
                .confirmationDialog("Remove all scheduled notifications?", isPresented: $isConfirmingRemoveAll,
                                    titleVisibility: .visible) {
                    Button("Remove All", role: .destructive) { Task { await removeAll() } }
                } message: {
                    Text("This app's notifications won't be delivered. The app can schedule new ones the next time it runs.")
                }
        }
        .task { await reload() }
    }

    @ViewBuilder private var content: some View {
        switch rows {
        case nil:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case let rows? where rows.isEmpty:
            ContentUnavailableView("No Scheduled Notifications", systemImage: "bell.slash",
                                   description: Text("Notifications this app schedules appear here until they're delivered."))
        case let rows?:
            List(rows) { row in GuestNotificationRow(row: row) }
        }
    }

    private var removeAllBar: some View {
        Button("Remove All", systemImage: "trash", role: .destructive) { isConfirmingRemoveAll = true }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity)
            .padding()
            .background(.bar)
    }

    private func reload() async {
        rows = GuestNotificationList.rows(await scheduler?.pending(projectID: projectID) ?? [])
    }

    private func removeAll() async {
        await scheduler?.removeAll(projectID: projectID)
        await reload()
    }
}

private struct GuestNotificationRow: View {
    let row: GuestNotificationList.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.title).font(.body)
            if let detail = row.detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { schedule }
                VStack(alignment: .leading, spacing: 2) { schedule }
            }
            .labelStyle(CompactLabelStyle())
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var schedule: some View {
        if let date = row.nextFireDate {
            Label { Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()) }
                icon: { Image(systemName: "clock") }
        } else {
            Label("Waiting to be delivered", systemImage: "clock")
        }
        if let repeatLabel = row.repeatLabel {
            Label(repeatLabel, systemImage: "repeat")
        }
    }
}
