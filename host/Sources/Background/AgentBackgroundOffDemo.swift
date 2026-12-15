#if DEBUG
import AgentActivityModel
import EditRunKit
import Foundation

/// `-ui-demo agent-chat-background-off`: background services whose scheduler refuses to register the task, as on an
/// install whose store didn't rewrite `BGTaskSchedulerPermittedIdentifiers`. Nothing reaches the system: no task, no
/// Live Activity, no notification.
enum AgentBackgroundOffDemo {
    @MainActor
    static func services() -> BackgroundServices {
        BackgroundServices(
            scheduler: RegistrationRefusingScheduler(), makePresenter: { SilentPresenter() }, notifier: SilentNotifier(),
            lifecycle: UIKitLifecycle(), work: NoBackgroundWork(), observeLifecycle: { _ in NSObject() },
            defaults: UserDefaults(suiteName: "studio.blackpaw.appwright.background-off-demo") ?? .standard,
            counter: .shared, now: Date.init, schedule: BackgroundServices.sleepingScheduler,
            requestAgentSheet: { _ in }, withdrawAgentSheet: { _ in })
    }
}

@MainActor
private struct RegistrationRefusingScheduler: ContinuedProcessingScheduling {
    func submit(id: String, title: String, subtitle: String,
                onExpire: @escaping @MainActor () -> Void) async throws -> any ContinuedTaskHandle {
        throw BackgroundRefusal(stage: .register, description: "register returned false (identifier not permitted)")
    }
}

@MainActor
private struct SilentPresenter: AgentActivityPresenting {
    func start(_ attributes: AgentActivityAttributes, state: AgentActivityState) -> Bool { false }
    func update(_ state: AgentActivityState) {}
    func end(_ state: AgentActivityState) {}
}

@MainActor
private struct SilentNotifier: AgentNotifying {
    func requestAuthorization() {}
    func post(_ notification: AgentNotification) {}
}
#endif
