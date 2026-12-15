# Layout & spacing

## Principles
- Let containers lay out for you. `List`, `Form`, `NavigationStack` and toolbars already apply the system margins and safe areas.
- Keep a consistent rhythm: use default stack spacing or a small set of values (4, 8, 12, 16, 20). Don't invent a new number per view.
- Align to a shared leading edge. Text in a screen should start at the same x unless it is deliberately indented.
- Respect safe areas: content scrolls under bars; controls never sit under the home indicator or Dynamic Island.
- Layouts must survive the largest text size and both orientations; use flexible frames.

## SwiftUI idioms
Default padding is the system margin; use it instead of literals.
```swift
VStack(alignment: .leading, spacing: 8) {
    Text(title).font(.headline)
    Text(detail).font(.subheadline).foregroundStyle(.secondary)
}
.padding()
```

Scale custom dimensions with text size.
```swift
@ScaledMetric(relativeTo: .body) private var iconSize = 28
```

Fill width without hard-coding.
```swift
Button("Continue") { }
    .frame(maxWidth: .infinity)
```

Grids for tiles; adaptive columns cope with every width.
```swift
LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)],
          spacing: 12) { ... }
.padding(.horizontal)
```

Size relative to the container (iOS 17+), e.g. carousel cards.
```swift
ScrollView(.horizontal) {
    LazyHStack(spacing: 12) {
        ForEach(items) { CardView(item: $0)
            .containerRelativeFrame(.horizontal, count: 1, spacing: 12) }
    }
    .scrollTargetLayout()
}
.scrollTargetBehavior(.viewAligned)
.contentMargins(.horizontal, 16, for: .scrollContent)
```

Pin a bottom action above the safe area instead of overlapping content.
```swift
List { ... }
    .safeAreaInset(edge: .bottom) {
        Button("Start Workout") { }.buttonStyle(.borderedProminent)
            .controlSize(.large).padding()
    }
```
On iOS 26, `.safeAreaBar(edge:)` does the same and also gets the scroll edge effect under bars.

Switch layout when text gets huge.
```swift
@Environment(\.dynamicTypeSize) private var typeSize
var body: some View {
    let layout = typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading))
        : AnyLayout(HStackLayout())
    layout { icon; labels }
}
```
`ViewThatFits` is another option: it picks the first child that fits.

Hit targets: tappable areas are at least 44×44 pt. Widen small ones with padding and `.contentShape(Rectangle())`.

## Spacing cheatsheet
- Inside a row: 4–8 between title and subtitle, 12 between icon and text.
- Between groups in a scroll view: 20–32, or use `Section`s in a `List`.
- Screen edge: `.padding()` / `.padding(.horizontal)`, never 0 for text.

## Avoid
- `.frame(width: 375)` or any layout tied to one device size.
- `GeometryReader` for ordinary layout; it's a last resort.
- `Spacer()` chains to fake alignment; use `alignment:` and `frame(maxWidth:alignment:)`.
- `.ignoresSafeArea()` on content with text or controls; reserve it for backgrounds and full-bleed media.
- Nesting a `ScrollView` inside a `List`, or vertical scroll views inside each other.
- Rows with more than three lines; move detail to a detail screen.
