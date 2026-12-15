// Starter template sources, kept as data: each file is written into a new project verbatim.

extension ProjectTemplate {
    static let timerFiles: [(name: String, contents: String)] = [
        ("App.swift", #"""
import SwiftUI

@main
struct GuestApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
"""#),
        ("CountdownModel.swift", #"""
import Foundation
import Observation

/// A countdown that survives the screen going to sleep: it stores when it ends, not a number it decrements.
@Observable
final class CountdownModel {
    enum Phase: Equatable {
        case idle
        case running(endsAt: Date)
        case paused(remaining: TimeInterval)
        case finished
    }

    static let presets: [TimeInterval] = [60, 300, 600, 1500]

    var duration: TimeInterval = 300
    private(set) var phase: Phase = .idle

    var isRunning: Bool { if case .running = phase { true } else { false } }
    var isFinished: Bool { phase == .finished }
    var canReset: Bool { phase != .idle }

    /// Seconds left at `date`. A running countdown that has passed its end reads zero.
    func remaining(at date: Date) -> TimeInterval {
        switch phase {
        case .idle: duration
        case .running(let endsAt): max(0, endsAt.timeIntervalSince(date))
        case .paused(let remaining): remaining
        case .finished: 0
        }
    }

    func start(now: Date = .now) {
        switch phase {
        case .idle: phase = .running(endsAt: now.addingTimeInterval(duration))
        case .paused(let remaining): phase = .running(endsAt: now.addingTimeInterval(remaining))
        case .running, .finished: break
        }
    }

    func pause(now: Date = .now) {
        guard case .running = phase else { return }
        phase = .paused(remaining: remaining(at: now))
    }

    func reset() { phase = .idle }

    /// Called as time passes: moves a countdown that reached zero to `.finished`.
    func tick(now: Date = .now) {
        if case .running(let endsAt) = phase, now >= endsAt { phase = .finished }
    }

    static func readout(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
"""#),
        ("ContentView.swift", #"""
import SwiftUI

struct ContentView: View {
    @State private var model = CountdownModel()
    @ScaledMetric(relativeTo: .largeTitle) private var readoutSize = 84

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Spacer()
                readout
                durationPicker
                controls
                Spacer()
            }
            .padding()
            .navigationTitle("Timer")
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.success, trigger: model.isFinished) { _, finished in finished }
        }
    }

    private var readout: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            Text(CountdownModel.readout(model.remaining(at: context.date)))
                .font(.system(size: readoutSize, weight: .semibold, design: .rounded).monospacedDigit())
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(model.isFinished ? Color.red : Color.primary)
                .contentTransition(.numericText())
                .onChange(of: context.date) { _, now in model.tick(now: now) }
                .accessibilityLabel("Time remaining")
                .accessibilityValue(CountdownModel.readout(model.remaining(at: context.date)))
        }
    }

    private var durationPicker: some View {
        Picker("Duration", selection: $model.duration) {
            ForEach(CountdownModel.presets, id: \.self) { seconds in
                Text("\(Int(seconds / 60)) min").tag(seconds)
            }
        }
        .pickerStyle(.segmented)
        .disabled(model.phase != .idle)
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Button("Reset", role: .cancel) { model.reset() }
                .buttonStyle(.bordered)
                .disabled(!model.canReset)
            if model.isRunning {
                Button("Pause", systemImage: "pause.fill") { model.pause() }
                    .buttonStyle(.borderedProminent)
            } else {
                Button(model.phase == .idle ? "Start" : "Resume", systemImage: "play.fill") { model.start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isFinished)
            }
        }
        .controlSize(.large)
    }
}

#Preview { ContentView() }
"""#),
    ]
}
