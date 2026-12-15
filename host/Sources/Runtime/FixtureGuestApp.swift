#if DEBUG
import OSLog
import SwiftUI
import UIKit

/// What the simulator stub guest draws for the agent-steps e2e (`-agent-steps-e2e`): a small to-do app the agent's
/// steps drive through the real P-11 act handler. A list that pushes a Detail screen (a SwiftUI `Toggle` and a UIKit
/// `UISwitch`, which covers the UIControl fallback), a text field with Add, enough rows to scroll, and Delete all behind
/// an alert. With `hangAfterAppear` it blocks its main thread for three seconds a second after appearing.
enum FixtureGuestApp {
    static let logger = Logger(subsystem: "fixture.todo", category: "app")
    static let launchedMessage = "fixture launched"
    /// An info-level line too, to show whether the guest's log capture sees that level (it's not persisted by default).
    static let infoMessage = "fixture info line"
    static let hangDelay: Duration = .seconds(1)
    static let hangSeconds: TimeInterval = 3

    /// The fixture's hosting controller. The e2e's act context walks its view and presented chain, and `back` pops it.
    @MainActor
    static func controller(hangAfterAppear: Bool = false) -> UIViewController {
        UIHostingController(rootView: FixtureTodoList(hangAfterAppear: hangAfterAppear))
    }
}

private struct FixtureTodoList: View {
    let hangAfterAppear: Bool
    @State private var items = ["Milk", "Eggs", "Bread"] + (1...14).map { "Item \($0)" }
    @State private var newItem = ""
    @State private var isConfirmingDelete = false
    /// The list appears again whenever the cover re-presents; the hang happens once per launch.
    @State private var hasHung = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("New item", text: $newItem)
                        .accessibilityLabel("New item")
                    Button("Add") {
                        let trimmed = newItem.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty else { return }
                        items.insert(trimmed, at: 0)
                        newItem = ""
                    }
                }
                Section {
                    ForEach(items, id: \.self) { item in
                        NavigationLink(item) { FixtureDetail(title: item) }
                    }
                }
                Section {
                    Button("Delete all", role: .destructive) { isConfirmingDelete = true }
                }
            }
            .navigationTitle("Groceries")
            .alert("Delete all?", isPresented: $isConfirmingDelete) {
                Button("Delete", role: .destructive) { items = [] }
                Button("Cancel", role: .cancel) {}
            }
        }
        .onAppear {
            FixtureGuestApp.logger.notice("\(FixtureGuestApp.launchedMessage, privacy: .public)")
            FixtureGuestApp.logger.info("\(FixtureGuestApp.infoMessage, privacy: .public)")
            guard hangAfterAppear, !hasHung else { return }
            hasHung = true
            Task { @MainActor in
                try? await Task.sleep(for: FixtureGuestApp.hangDelay)
                Thread.sleep(forTimeInterval: FixtureGuestApp.hangSeconds)
            }
        }
    }
}

private struct FixtureDetail: View {
    let title: String
    @State private var isDone = false
    @State private var remind = false

    var body: some View {
        Form {
            Toggle("Done", isOn: $isDone)
            // The row's text differs from the switch's label, so "Remind" names exactly one element.
            HStack {
                Text("Reminders")
                Spacer()
                FixtureSwitch(isOn: $remind, label: "Remind")
            }
        }
        .navigationTitle(title)
    }
}

/// A plain `UISwitch`, labelled for accessibility, so a tap has to go through the UIControl path.
private struct FixtureSwitch: UIViewRepresentable {
    @Binding var isOn: Bool
    let label: String

    func makeUIView(context: Context) -> UISwitch {
        let view = UISwitch()
        view.accessibilityLabel = label
        view.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return view
    }

    func updateUIView(_ view: UISwitch, context: Context) {
        if view.isOn != isOn { view.setOn(isOn, animated: false) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(isOn: $isOn) }

    final class Coordinator: NSObject {
        let isOn: Binding<Bool>
        init(isOn: Binding<Bool>) { self.isOn = isOn }
        @objc func changed(_ sender: UISwitch) { isOn.wrappedValue = sender.isOn }
    }
}
#endif
