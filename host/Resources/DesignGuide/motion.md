# Motion

## Principles
- Motion explains change: where something came from, where it went, what's connected. If it explains nothing, drop it.
- Prefer the system's built-in transitions (push, sheet, list insert/delete, symbol replace); they're already tuned.
- Keep it quick and physical. Default springs feel right; avoid long or bouncy custom curves.
- Animate state changes, not decoration. No idle loops competing with content.
- Honour Reduce Motion: replace movement with fades or instant changes.

## SwiftUI idioms
Animate a state change; the default is a smooth spring.
```swift
withAnimation { isExpanded.toggle() }
withAnimation(.snappy) { selection = item }
withAnimation(.bouncy) { isFavorite.toggle() }     // playful, use rarely
```

Scope an animation to a value:
```swift
DetailView()
    .opacity(isVisible ? 1 : 0)
    .animation(.default, value: isVisible)
```

Insert and remove views with a transition:
```swift
if showBanner {
    BannerView()
        .transition(.move(edge: .top).combined(with: .opacity))
}
```

Lists animate inserts and deletes automatically when you mutate the data inside `withAnimation`.

Numbers and symbols that change:
```swift
Text(count, format: .number)
    .contentTransition(.numericText(value: Double(count)))
Image(systemName: isOn ? "bell.fill" : "bell.slash")
    .contentTransition(.symbolEffect(.replace))
```

Shared element zoom into detail (iOS 18+):
```swift
@Namespace private var zoom
NavigationLink(value: photo) {
    Thumbnail(photo).matchedTransitionSource(id: photo.id, in: zoom)
}
// destination:
PhotoDetail(photo).navigationTransition(.zoom(sourceID: photo.id, in: zoom))
```

Scroll-driven effects (iOS 17+), subtle only:
```swift
CardView(card)
    .scrollTransition { content, phase in
        content.opacity(phase.isIdentity ? 1 : 0.6)
               .scaleEffect(phase.isIdentity ? 1 : 0.95)
    }
```

Multi-step feedback: `.phaseAnimator` or `.keyframeAnimator`, triggered by a value, never looping.

Reduce Motion:
```swift
@Environment(\.accessibilityReduceMotion) private var reduceMotion

withAnimation(reduceMotion ? nil : .spring) { offset = target }

.transition(reduceMotion ? .opacity : .move(edge: .bottom))
```
Symbol effects and system transitions already adapt; your custom ones must check.

Glass morphing (iOS 26 only): standard bars and `.buttonStyle(.glass)` morph by themselves. For custom glass, `GlassEffectContainer` plus `.glassEffectID(_:in:)` animates shapes merging and splitting; use it for at most one floating control cluster.

Timing guide: taps and toggles 0.15–0.25 s; panels and cards 0.3–0.4 s; nothing routine over 0.5 s.

## Avoid
- `.repeatForever` pulses, shimmer or floating effects on static content.
- Animating layout on every keystroke or scroll tick.
- Long staggered entrance animations each time a screen appears.
- Custom push or modal transitions that replace system navigation.
- Parallax and large movement that ignores Reduce Motion.
- `Timer`-driven animation; use SwiftUI animations or `TimelineView`.
