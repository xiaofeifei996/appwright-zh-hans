// Starter template sources, kept as data: each file is written into a new project verbatim.

extension ProjectTemplate {
    static let gameFiles: [(name: String, contents: String)] = [
        ("App.swift", #"""
import SwiftUI

@main
struct GuestApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
"""#),
        ("GameState.swift", #"""
import Foundation
import Observation

/// What the scene tells SwiftUI: whether a round is on, and the score. The best score survives relaunches.
@Observable
final class GameState {
    enum Phase { case ready, playing, over }

    private static let bestKey = "bestScore"

    private(set) var phase: Phase = .ready
    private(set) var score = 0
    private(set) var best: Int

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        best = defaults.integer(forKey: Self.bestKey)
    }

    func start() {
        score = 0
        phase = .playing
    }

    func point() {
        guard phase == .playing else { return }
        score += 1
    }

    func end() {
        guard phase == .playing else { return }
        phase = .over
        if score > best {
            best = score
            defaults.set(best, forKey: Self.bestKey)
        }
    }
}
"""#),
        ("GameScene.swift", #"""
import SpriteKit

/// Orbs float up from the bottom. Tap one to pop it; let one escape off the top and the round is over.
/// Tap anywhere on the title or game-over screen to play again.
final class GameScene: SKScene {
    private let state: GameState
    private let palette: [UIColor] = [.systemBlue, .systemPink, .systemOrange, .systemGreen, .systemPurple, .systemTeal]
    private let orbName = "orb"
    private var riseDuration: TimeInterval = 4

    init(state: GameState) {
        self.state = state
        super.init(size: .zero)
        scaleMode = .resizeFill
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        switch state.phase {
        case .ready, .over: startRound()
        case .playing: pop(at: touch.location(in: self))
        }
    }

    private func startRound() {
        removeAllActions()
        children.filter { $0.name == orbName }.forEach { $0.removeFromParent() }
        riseDuration = 4
        state.start()
        run(.repeatForever(.sequence([.wait(forDuration: 0.7), .run { [weak self] in self?.spawnOrb() }])), withKey: "spawn")
    }

    private func spawnOrb() {
        guard state.phase == .playing, size.width > 0 else { return }
        let radius: CGFloat = 30
        let orb = SKShapeNode(circleOfRadius: radius)
        orb.name = orbName
        orb.fillColor = palette.randomElement() ?? .systemBlue
        orb.strokeColor = .clear
        orb.position = CGPoint(x: .random(in: radius...(size.width - radius)), y: -radius)
        addChild(orb)
        let rise = SKAction.moveTo(y: size.height + radius, duration: riseDuration)
        orb.run(.sequence([rise, .run { [weak self] in self?.escaped() }, .removeFromParent()]))
        riseDuration = max(1.6, riseDuration - 0.05)
    }

    private func pop(at point: CGPoint) {
        guard let orb = nodes(at: point).first(where: { $0.name == orbName }) else { return }
        orb.name = nil
        orb.removeAllActions()
        state.point()
        orb.run(.sequence([.group([.scale(to: 1.6, duration: 0.12), .fadeOut(withDuration: 0.12)]), .removeFromParent()]))
    }

    private func escaped() {
        guard state.phase == .playing else { return }
        removeAction(forKey: "spawn")
        state.end()
    }
}
"""#),
        ("ContentView.swift", #"""
import SwiftUI
import SpriteKit

struct ContentView: View {
    @State private var state: GameState
    @State private var scene: GameScene

    init() {
        let state = GameState()
        _state = State(initialValue: state)
        _scene = State(initialValue: GameScene(state: state))
    }

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            SpriteView(scene: scene, options: [.allowsTransparency])
                .ignoresSafeArea()
            VStack {
                scoreHeader
                Spacer()
                prompt
                Spacer()
            }
            .padding()
            .allowsHitTesting(false)
        }
    }

    private var scoreHeader: some View {
        HStack {
            Label("\(state.score)", systemImage: "circle.fill")
                .font(.title.bold().monospacedDigit())
                .contentTransition(.numericText())
            Spacer()
            Label("Best \(state.best)", systemImage: "trophy.fill")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var prompt: some View {
        switch state.phase {
        case .ready:
            message("Tap to Play", detail: "Pop the orbs before they float away.")
        case .over:
            message("Game Over", detail: "You popped \(state.score). Tap to play again.")
        case .playing:
            EmptyView()
        }
    }

    private func message(_ title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.largeTitle.bold())
            Text(detail).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}

#Preview { ContentView() }
"""#),
    ]
}
