import EditRunKit
import SwiftUI

/// The Apps tab: a launch-only grid of installed apps. Tap launches (or returns to a running app); long-press opens
/// the project, edits the icon, stops the app or deletes it.
struct AppsHomeView: View {
    let env: EditorEnvironment
    let launcher: GuestLauncher
    let onOpenProject: (UUID) -> Void
    let onShowProjects: () -> Void

    @State private var model: AppsHomeModel
    @State private var iconTarget: HomeApp?
    @State private var homeScreenTarget: HomeApp?
    @State private var exportTarget: HomeApp?
    @State private var deleteTarget: HomeApp?
    @State private var crashLog: GuestCrashLogItem?
    @State private var isShowingSettings = false
    @State private var isShowingSigning = false
    /// A scripted scenario runs once: this task restarts whenever the tab reappears (after every guest cover).
    @State private var didDriveScenario = false
    @Environment(RuntimeServices.self) private var runtime

    init(env: EditorEnvironment, launcher: GuestLauncher, onOpenProject: @escaping (UUID) -> Void,
         onShowProjects: @escaping () -> Void) {
        self.env = env
        self.launcher = launcher
        self.onOpenProject = onOpenProject
        self.onShowProjects = onShowProjects
        _model = State(initialValue: AppsHomeModel(store: env.store, installRoot: env.installRoot, launcher: launcher))
    }

    /// The column minimum scales with text size, so at accessibility sizes the grid drops to fewer, wider columns
    /// and names stay whole instead of breaking mid-word.
    @ScaledMetric(relativeTo: .caption) private var columnMinimum: CGFloat = 88
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: columnMinimum, maximum: max(120, columnMinimum * 1.4)), spacing: 12, alignment: .top)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    PipelineNoticeView(needsRestart: false, notice: env.runLinks.notice, launch: noticeStatus,
                                       onImportCertificate: { if !runtime.beginImportFromNotice() { isShowingSigning = true } },
                                       store: runtime.installingStore,
                                       crash: noticeCrash, onShowLog: { crashLog = GuestCrashLogItem(report: $0) })
                    content
                }
            }
            .navigationTitle("Apps")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { SettingsToolbarButton { isShowingSettings = true } }
            }
            .sheet(isPresented: $isShowingSettings) { SettingsSheet(env: env) }
            .sheet(isPresented: $isShowingSigning) { SettingsSheet(env: env, initialPath: [.signingRuntime]) }
            .background(Color(.systemGroupedBackground))
            .onAppear(perform: model.reload)
            .task(id: env.session.lastBuildRevision) { model.reload() }
            .task(id: launcher.lastReport) { model.reload() }
            .task {
                guard !didDriveScenario else { return }
                didDriveScenario = true
                await env.scenario?.driveHome(launcher: launcher, reload: model.reload)
                if env.scenario?.opensRunningProject == true, let id = launcher.runningProjectID { onOpenProject(id) }
                if env.scenario?.editsFirstAppIcon == true {
                    model.reload()
                    iconTarget = model.apps.first
                }
                if env.scenario?.opensAddToHomeScreen == true {
                    model.reload()
                    homeScreenTarget = model.apps.first
                }
                if env.scenario?.exportDemo != nil {
                    model.reload()
                    exportTarget = model.apps.first
                }
            }
            .sheet(item: $crashLog) { GuestCrashLogSheet(report: $0.report) }
            .sheet(item: $iconTarget) { app in
                EditIconSheet(appName: app.project.name, icon: app.project.icon) { model.setIcon($0, for: app) }
                    .presentationDetents([.large])
            }
            .sheet(item: $homeScreenTarget) { app in
                AddToHomeScreenSheet(app: BuiltApp(id: app.id, name: app.project.name, icon: app.project.icon),
                                     scrollsToEnd: DebugLaunch.contains("-scroll-end"))
                    .presentationDetents([.large])
            }
            .sheet(item: $exportTarget) { app in
                ExportToStoreSheet(app: BuiltApp(id: app.id, name: app.project.name, icon: app.project.icon),
                              model: ExportModel.make(project: app.project, env: env),
                                  store: env.scenario?.exportStore ?? runtime.installingStore)
                    .presentationDetents([.large])
            }
            .confirmationDialog("Delete “\(deleteTarget?.project.name ?? "")”?", isPresented: isConfirmingDelete,
                                titleVisibility: .visible, presenting: deleteTarget) { app in
                Button("Delete App", role: .destructive) { Task { await model.remove(app) } }
            } message: { _ in
                Text("The installed app and its data will be removed. The project stays in Projects.")
            }
            .alert("Something Went Wrong", isPresented: isShowingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }

    @ViewBuilder private var content: some View {
        if model.apps.isEmpty && model.isLoaded {
            ContentUnavailableView {
                Label("No Apps Yet", systemImage: "square.grid.2x2")
            } description: {
                Text("Apps you build and run show up here, ready to launch.")
            } actions: {
                Button("Go to Projects", action: onShowProjects).buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(.top, 80)
        } else {
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(model.apps) { app in tile(app) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
    }

    private func tile(_ app: HomeApp) -> some View {
        let isRunning = launcher.runningProjectID == app.id
        return Button {
            let tappedAt = ContinuousClock.now
            Task { await model.open(app, tappedAt: tappedAt) }
        } label: {
            VStack(spacing: 7) {
                AppIconView(icon: app.project.icon, size: 68)
                    .overlay(alignment: .topTrailing) { if isRunning { RunningDot() } }
                    .opacity(model.launchingProjectID == app.id ? 0.55 : 1)
                Text(app.project.name)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open Project", systemImage: "folder") { onOpenProject(app.id) }
            Button("Edit Icon", systemImage: "paintpalette") { iconTarget = app }
            Button("Add to Home Screen", systemImage: "plus.app") { homeScreenTarget = app }
            Button(StoreCopy.exportLabel(runtime.installingStore), systemImage: "square.and.arrow.up") { exportTarget = app }
                .disabled(!ExportAvailability.state(isInstalled: true,
                                                    isAgentRunning: env.agentChats.isRunning(projectID: app.id),
                                                    isAppRunning: isRunning).isEnabled)
            if isRunning { Button("Stop", systemImage: "stop.fill") { launcher.stop() } }
            Button("Delete App", systemImage: "trash", role: .destructive) { deleteTarget = app }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isRunning ? "\(app.project.name), running" : app.project.name)
        .accessibilityHint(isRunning ? "Shows the app" : "Launches the app")
        .accessibilityAddTraits(.isButton)
    }

    /// Only what needs the user's attention: a launch under way, one that was blocked, or a crash. A running app
    /// is shown by its dot.
    private var noticeStatus: LaunchStatus {
        if model.launchingProjectID != nil { return .preparing }
        guard let report = launcher.lastReport, report.record.source == .home else { return .none }
        switch LaunchStatus(report.record) {
        case .blocked(let outcome, let detail): return .blocked(outcome, detail: detail)
        case .exited(.crashed, let detail, let ranFor): return .exited(.crashed, detail: detail, ranForMs: ranFor)
        default: return .none
        }
    }

    /// The crash behind the notice, when it is the home launch's.
    private var noticeCrash: GuestCrashReport? {
        guard let report = launcher.lastReport, report.record.source == .home,
              let detail = launcher.lastCrash, detail.projectID == report.projectID else { return nil }
        return detail.report
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })
    }

    private var isShowingError: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}

private struct RunningDot: View {
    var body: some View {
        Circle()
            .fill(Color.green)
            .frame(width: 13, height: 13)
            .overlay { Circle().strokeBorder(Color(.systemBackground), lineWidth: 2.5) }
            .offset(x: 4, y: -4)
            .accessibilityHidden(true)
    }
}
