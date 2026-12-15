import EditRunKit
import SwiftUI

/// The agent-check banner at the top of the guest cover: "The agent is checking your app" with a countdown ring and
/// Stop Check while the agent watches the app, then "Done: your app is ready" when a healthy final check hands the
/// app over. Replaces the Back / Stop / Rebuild capsule while it is up.
struct AgentCheckBanner: View {
    static let checkingAnnouncement = "The agent is checking your app. Please wait."
    static let doneTitle = "Done: your app is ready"

    let check: AgentCheckPresentation
    let onStop: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDone: Bool { check.phase == .done }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize { stacked } else { inline }
        }
        .padding(.leading, 14)
        .padding(.trailing, isDone ? 18 : 8)
        .padding(.vertical, 10)
        .frame(maxWidth: 520)
        .agentCheckGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .sensoryFeedback(.success, trigger: isDone) { wasDone, nowDone in !wasDone && nowDone }
        .onChange(of: check.id, initial: true) { announceChecking() }
        .onChange(of: isDone) { _, nowDone in
            if nowDone { AccessibilityNotification.Announcement(Self.doneTitle).post() }
        }
    }

    /// One row: symbol, title and subline, ring, Stop Check.
    private var inline: some View {
        HStack(spacing: 12) {
            symbol
            titles.frame(maxWidth: .infinity, alignment: .leading)
            if !isDone {
                progress
                stopButton
            }
        }
    }

    /// Accessibility text sizes: the titles get the full width, the ring and Stop Check go underneath.
    private var stacked: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                symbol
                titles
            }
            if !isDone {
                HStack(spacing: 12) {
                    progress
                    Spacer(minLength: 0)
                    stopButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The countdown ring during the window; nothing while the agent drives the app (the subline names the step).
    @ViewBuilder private var progress: some View {
        if check.showsCountdown { AgentCheckCountdownRing(check: check) }
    }

    private var symbol: some View {
        Image(systemName: isDone ? "checkmark.circle.fill" : "sparkles")
            .font(.title3.weight(.semibold))
            .foregroundStyle(isDone ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
            .symbolEffect(.pulse, options: .repeating, isActive: !isDone && !reduceMotion)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(isDone ? Self.doneTitle : "The agent is checking your app")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            if !isDone {
                Text(check.drivingText.map { "\($0) · Don't touch" } ?? "Don't touch")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .snappy, value: check.drivingText)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var stopButton: some View {
        Button("Stop Check", action: onStop)
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .accessibilityHint("Closes your app and tells the agent you stopped the check.")
    }

    private func announceChecking() {
        guard !isDone else { return }
        AccessibilityNotification.Announcement(Self.checkingAnnouncement).post()
    }
}

/// The seconds left in the check's window: a ring that drains smoothly with the count in the middle. With Reduce
/// Motion it steps once a second instead of sweeping. Before the window starts it shows the full window.
struct AgentCheckCountdownRing: View {
    let check: AgentCheckPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Grows with the count's text size, so the number always fits inside the ring.
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 34
    @ScaledMetric(relativeTo: .caption) private var lineWidth: CGFloat = 3.5

    private var isCounting: Bool {
        if case .checking = check.phase { true } else { false }
    }

    var body: some View {
        Group {
            if reduceMotion {
                TimelineView(.periodic(from: .now, by: 1)) { ring(at: $0.date) }
            } else {
                TimelineView(.animation(paused: !isCounting)) { ring(at: $0.date) }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func ring(at date: Date) -> some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: check.remainingFraction(at: date))
                .stroke(.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(check.secondsLeft(at: date), format: .number)
                .font(.caption.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : .snappy, value: check.secondsLeft(at: date))
        }
    }
}

/// The dimming over the guest while the agent checks it: a light scrim that takes every touch, so the user can't
/// knock the check off course. Hidden from VoiceOver along with the guest under it.
struct AgentCheckScrim: View {
    static let dimming = 0.15

    var body: some View {
        Color.black.opacity(Self.dimming)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {}
            .accessibilityHidden(true)
    }
}

/// The one-line note at the top of the agent chat after a check that closed the app.
struct AgentCheckToastView: View {
    let toast: AgentCheckToast
    let onDismiss: () -> Void

    var body: some View {
        Label(toast.text, systemImage: toast.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(.subheadline.weight(.semibold))
            .symbolRenderingMode(.multicolor)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .agentCheckGlass(in: Capsule())
            .padding(.top, 8)
            .onTapGesture(perform: onDismiss)
            .accessibilityAddTraits(.isStaticText)
            .onAppear { AccessibilityNotification.Announcement(toast.text).post() }
    }
}

extension View {
    /// Liquid Glass on iOS 26 and later; a material with a hairline edge and a soft shadow before that.
    @ViewBuilder func agentCheckGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.separator, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        }
    }
}
