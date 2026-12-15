# Colour & dark mode

## Principles
- Pick one accent colour for the app and set it once with `.tint` at the root. It colours buttons, toggles, links and selection.
- Everything else uses semantic colours that adapt to light, dark and increased contrast automatically.
- Colour is never the only signal. Pair it with an icon, a label or a shape.
- Keep contrast high: text needs at least 4.5:1 (3:1 for large or bold text); check both appearances.
- iOS 26 draws bars, tab bars, toolbars, sheets and menus in Liquid Glass automatically. Leave them alone; glass belongs to the navigation layer, not to your content.

## Semantic colours
- Text: `.primary`, `.secondary`, `.tertiary` via `foregroundStyle`.
- Backgrounds: `Color(.systemBackground)`, `Color(.secondarySystemBackground)`; for grouped screens `Color(.systemGroupedBackground)` and `Color(.secondarySystemGroupedBackground)`.
- Separators and fills: `Color(.separator)`, `Color(.systemFill)`, `.quaternary` as a shape style.
- Status: `.red` (destructive, errors), `.green` (success), `.orange` (warning). The system palette colours (`.blue`, `.teal`, `.indigo`...) already adapt to dark mode.

## SwiftUI idioms
```swift
ContentView()
    .tint(.indigo)          // one accent for the whole app
```

Hierarchical styles track the current tint and appearance:
```swift
Text(subtitle).foregroundStyle(.secondary)
Image(systemName: "flame.fill").foregroundStyle(.tint)
RoundedRectangle(cornerRadius: 12).fill(.quaternary)
```

Cards on a plain screen:
```swift
VStack { ... }
    .padding()
    .background(Color(.secondarySystemBackground),
                in: .rect(cornerRadius: 16))
```

Translucent overlays in the content layer use standard materials:
```swift
Text("Live").padding(8)
    .background(.regularMaterial, in: .capsule)
```

Custom glass for a floating custom control (iOS 26 only), used sparingly:
```swift
Button("Record", systemImage: "record.circle") { }
    .buttonStyle(.glass)     // or .glassProminent for the primary action
// or on any view: .glassEffect(.regular, in: .capsule)
```
Group several glass elements in `GlassEffectContainer` so they blend correctly. Only do this when no standard bar or toolbar fits.

Custom colours belong in the asset catalogue with light and dark variants, or derive from system colours with `.opacity`. A few categories (tags, charts) may each get a system colour.

Respect user settings:
```swift
@Environment(\.colorScheme) private var scheme            // rarely needed
@Environment(\.accessibilityReduceTransparency) private var reduceTransparency
```

## Avoid
- `Color.white` / `Color.black` for backgrounds or text; they break in the other appearance.
- Hex colours sprinkled in views.
- Forcing `.preferredColorScheme(.light)` to dodge dark-mode work.
- Faking glass with blur, white opacity and borders, or `.glassEffect` on list rows, cards and backgrounds.
- `.toolbarBackground(...)` colours on nav bars; it fights the system bar appearance.
- Full-screen gradients behind lists; they hurt legibility and look dated.
- Grey text on coloured backgrounds, or tinted text for body copy.
