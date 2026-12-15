import Observation

/// Holds the one spike for the app's lifetime, so leaving and re-entering the screen can't start a second run.
@MainActor @Observable
final class BackgroundSpikeOwner {
    private var spike: BackgroundSpike?

    func spike(for env: EditorEnvironment) -> BackgroundSpike {
        if let spike { return spike }
        let created = BackgroundSpike(env: env)
        spike = created
        return created
    }
}
