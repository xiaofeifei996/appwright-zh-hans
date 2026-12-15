# Typography

## Principles
- Use the system font (San Francisco) through text styles. They scale with Dynamic Type and track optical sizes automatically.
- Build hierarchy with style and weight, plus `.secondary` colour, not with many sizes. Two or three levels per screen is plenty.
- Every text style must still work at accessibility sizes: let text wrap, don't truncate essential content.
- Numbers that change or line up (timers, prices, scores) use monospaced digits.
- Navigation titles are the screen's headline; don't repeat them with a big `Text` at the top.

## Text styles, largest to smallest
`.largeTitle`, `.title`, `.title2`, `.title3`, `.headline` (semibold body), `.body` (default), `.callout`, `.subheadline`, `.footnote`, `.caption`, `.caption2`.

Typical mapping:
- Row title → `.body` or `.headline`; row subtitle → `.subheadline` + `.secondary`.
- Section header → let `Section("Title")` style it.
- Hero number on a dashboard → `.largeTitle` or `.system(.largeTitle, design: .rounded)` bold.
- Metadata, timestamps → `.caption` / `.footnote` + `.secondary`.

## SwiftUI idioms
```swift
VStack(alignment: .leading, spacing: 4) {
    Text(item.name).font(.headline)
    Text(item.note).font(.subheadline).foregroundStyle(.secondary)
        .lineLimit(2)
}
```

Adjust weight or design but keep the style, so it still scales:
```swift
Text("42").font(.largeTitle.weight(.bold))
Text("Streak").font(.system(.title2, design: .rounded))
Text(elapsed, format: .number).monospacedDigit()
```

`.font(.system(size: 64))` does NOT scale with Dynamic Type. If a hero number truly needs a custom size, scale it with `@ScaledMetric`:
```swift
@ScaledMetric(relativeTo: .largeTitle) private var heroSize = 64
Text(score, format: .number).font(.system(size: heroSize, weight: .bold))
```

Formatting belongs in `Text`, not string building:
```swift
Text(date, style: .relative)
Text(price, format: .currency(code: "USD"))
Text(count, format: .number)
```

Emphasis inside a sentence: Markdown in string literals works.
```swift
Text("Saved to **Favorites**")
```

Long text: `.multilineTextAlignment(.leading)` (default) and let it wrap. Use `.lineLimit(n)` only for previews in rows, and keep the full text available on the detail screen.

Title display:
```swift
.navigationTitle("Habits")                     // large title on root screens
.navigationBarTitleDisplayMode(.inline)        // detail and modal screens
```
On iOS 26, `.navigationSubtitle("3 due today")` adds a subtitle under the title.

## Avoid
- `.font(.system(size: 17))` and other fixed sizes for body text.
- Custom bundled fonts; the system font is right for almost every small app.
- Ultra-light or thin weights for small text; they vanish on device.
- ALL CAPS paragraphs, or `.tracking` on body text.
- Centre-aligned multi-line paragraphs.
- More than one bold element competing per row.
- `.minimumScaleFactor` to squash essential text; rethink the layout instead.
