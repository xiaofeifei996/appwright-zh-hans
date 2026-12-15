# SF Symbols

## Principles
- Use SF Symbols for all interface icons. They match the system font, scale with Dynamic Type and have filled, outlined and multicolour variants.
- Pick the symbol whose meaning people already know: `plus` to add, `trash` to delete, `square.and.arrow.up` to share, `gear` for settings, `magnifyingglass` for search.
- Size icons with fonts, not frames, so they align with neighbouring text.
- Keep one style per context: outline in toolbars and content, filled for selected or emphasised states. Tab bars choose the variant for you.
- Only use symbol names that exist; if unsure, use a common one or check the docs.

## SwiftUI idioms
Prefer APIs that take a `systemImage`; they produce a proper label for VoiceOver.
```swift
Label("Favorites", systemImage: "star")
Button("Add", systemImage: "plus") { }
Tab("Library", systemImage: "books.vertical") { ... }
ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle")
```

Size and weight follow the font:
```swift
Image(systemName: "bolt.fill")
    .font(.title2)
    .imageScale(.large)        // .small / .medium / .large relative to the font
Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
```

Rendering modes:
```swift
Image(systemName: "cloud.sun.rain.fill")
    .symbolRenderingMode(.multicolor)     // the symbol's own colours
Image(systemName: "wifi")
    .symbolRenderingMode(.hierarchical)   // one colour, layered opacity
    .foregroundStyle(.tint)
Image(systemName: "person.crop.circle.badge.checkmark")
    .symbolRenderingMode(.palette)
    .foregroundStyle(.white, .green)      // one colour per layer
```

Variants by state:
```swift
Image(systemName: "heart")
    .symbolVariant(isFavorite ? .fill : .none)
```

Variable values for levels:
```swift
Image(systemName: "speaker.wave.3", variableValue: volume)   // 0...1
```

Symbol effects (iOS 17+):
```swift
Image(systemName: "bell")
    .symbolEffect(.bounce, value: notificationCount)
Image(systemName: "wifi")
    .symbolEffect(.variableColor.iterative, isActive: isSearching)
Image(systemName: isPlaying ? "pause.fill" : "play.fill")
    .contentTransition(.symbolEffect(.replace))
```
iOS 26 only: `.symbolEffect(.drawOn, isActive:)` draws a symbol in stroke by stroke.

Icon in a coloured tile (settings style):
```swift
Image(systemName: "bell.fill")
    .font(.body).foregroundStyle(.white)
    .frame(width: 30, height: 30)
    .background(.red, in: .rect(cornerRadius: 7))
```

Common picks: `checkmark.circle.fill` (done), `circle` (todo), `calendar`, `clock`, `flame.fill` (streak), `chart.bar` (stats), `list.bullet`, `square.and.pencil` (compose), `ellipsis.circle` (more), `xmark` (close), `exclamationmark.triangle` (warning), `arrow.clockwise` (retry).

## Avoid
- Emoji or text characters as icons in controls.
- `.resizable().frame(...)` on symbols in text or toolbars; it breaks alignment and Dynamic Type.
- Mixing filled and outline symbols randomly in one toolbar or list.
- Inventing symbol names or using private ones; a missing name renders nothing.
- Symbols for actions with no clear metaphor; use a text button instead.
- Constant looping effects; animate on change, not forever.
