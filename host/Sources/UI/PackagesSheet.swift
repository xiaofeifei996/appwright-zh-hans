import EditRunKit
import SwiftUI

/// The project's Swift packages: each one added by hand or by the agent with its version, license and the products the
/// app imports, then what they pulled in. Swipe to remove (behind a confirmation). Add and Update change the pins, and
/// like every other project change they are off while an agent request runs.
struct PackagesSheet: View {
    @Bindable var model: PackagesModel
    let isLocked: Bool

    @State private var removal: String?

    private var isEmpty: Bool { model.packages.isEmpty }
    private var isChangeable: Bool { !isLocked && !model.isBusy }

    var body: some View {
        NavigationStack {
            List {
                if let line = model.progressLine, !model.isShowingForm { activitySection(line) }
                if let error = model.error, !model.isShowingForm { Section { PackageProblem(text: error) } }
                if !model.roots.isEmpty { rootsSection }
                if !model.dependencies.isEmpty { dependenciesSection }
            }
            .overlay {
                if isEmpty && !model.isBusy {
                    if model.isLoading {
                        ProgressView()
                    } else {
                        ContentUnavailableView("No Packages", systemImage: "shippingbox",
                                               description: Text("Add a Swift package from GitHub, or let the agent add one."))
                    }
                }
            }
            .navigationTitle("Packages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { SheetCloseButton() }
                ToolbarItem(placement: .primaryAction) {
                    Button("Update", systemImage: "arrow.triangle.2.circlepath", action: model.update)
                        .disabled(!isChangeable || model.roots.isEmpty)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Package", systemImage: "plus", action: model.openForm).disabled(!isChangeable)
                }
            }
            .sheet(isPresented: $model.isShowingForm) {
                AddPackageForm(model: model)
                    .presentationDetents([.medium, .large])
            }
            .confirmationDialog("Remove \(removal ?? "")?", isPresented: isConfirmingRemoval,
                                titleVisibility: .visible, presenting: removal) { name in
                Button("Remove Package", role: .destructive) { if isChangeable { model.remove(name) } }
            } message: { _ in
                Text("Code that imports it will stop compiling until you take the import out.")
            }
        }
        .task { await model.refresh() }
    }

    private func activitySection(_ line: String) -> some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ProgressView()
                Text(line).font(.body)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var rootsSection: some View {
        Section {
            ForEach(model.roots, id: \.url) { package in
                PackageRow(package: package)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Remove", systemImage: "trash", role: .destructive) { removal = package.name }.disabled(!isChangeable)
                    }
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) { removal = package.name }.disabled(!isChangeable)
                    }
            }
        } header: {
            Text("In the app")
        } footer: {
            Text("Compiled on this device the first time you build, then kept. Packages come from GitHub release tags.")
        }
    }

    private var dependenciesSection: some View {
        Section {
            ForEach(model.dependencies, id: \.url) { PackageRow(package: $0) }
        } header: {
            Text("Needed by those")
        } footer: {
            Text("Added and removed with the packages that need them.")
        }
    }

    private var isConfirmingRemoval: Binding<Bool> {
        Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })
    }
}

private struct PackageRow: View {
    let package: InstalledPackage

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(package.name).font(.body).lineLimit(2)
            Text(versionLine).font(.footnote).foregroundStyle(.secondary)
            if package.isRoot { Text(usageLine).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var versionLine: String { [package.tag, package.license].compactMap { $0 }.joined(separator: " · ") }

    private var usageLine: String {
        package.usedProducts.isEmpty
            ? "Not imported yet · products: \(package.products.joined(separator: ", "))"
            : "Used: \(package.usedProducts.joined(separator: ", "))"
    }
}

/// An error line: a red symbol and body-size text in the primary colour, so it reads at any text size.
struct PackageProblem: View {
    let text: String

    var body: some View {
        Label {
            Text(text).font(.body)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
        .accessibilityElement(children: .combine)
    }
}
