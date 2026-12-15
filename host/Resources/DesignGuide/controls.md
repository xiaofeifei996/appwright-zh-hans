# Controls

## Principles
- Use the standard control for the job; people already know how it behaves.
- One prominent button per screen or section. Everything else is bordered, plain or in the toolbar.
- Label actions with verbs ("Add Habit", "Start"), in title case, short enough not to wrap.
- Destructive actions use `role: .destructive` and usually a confirmation.
- Controls react instantly and show state: disabled when unavailable, a progress view while working.

## Choosing a control
- Action → `Button`. Several related actions → `Menu`.
- On/off → `Toggle`.
- One of 2–4 options, visible at once → `Picker` with `.segmented`.
- One of many → `Picker` (menu style by default in forms; `.navigationLink` for long lists).
- Number in a small range → `Stepper`; continuous value → `Slider`.
- Date or time → `DatePicker` (`.compact` in forms, `.graphical` for a calendar).
- Colour → `ColorPicker`. Share → `ShareLink`. Link out → `Link`.

## SwiftUI idioms
Button hierarchy:
```swift
Button("Start Timer") { start() }
    .buttonStyle(.borderedProminent)
    .controlSize(.large)

Button("Reset") { reset() }
    .buttonStyle(.bordered)

Button("Delete", role: .destructive) { confirming = true }
```
iOS 26 only: `.buttonStyle(.glass)` and `.glassProminent` for buttons floating over content or media, and `.buttonSizing(.flexible)` to share width in a row.

Full-width primary button at the bottom of a screen:
```swift
Button { save() } label: {
    Text("Save").frame(maxWidth: .infinity)
}
.buttonStyle(.borderedProminent)
.controlSize(.large)
.disabled(name.isEmpty)
```

Icon + text labels; icon-only in toolbars:
```swift
Button("Share", systemImage: "square.and.arrow.up") { }
    .labelStyle(.iconOnly)    // VoiceOver still reads "Share"
```

Segmented picker:
```swift
Picker("Range", selection: $range) {
    Text("Week").tag(Range.week)
    Text("Month").tag(Range.month)
    Text("Year").tag(Range.year)
}
.pickerStyle(.segmented)
```

Menus:
```swift
Menu("Sort", systemImage: "arrow.up.arrow.down") {
    Picker("Sort", selection: $sort) {
        ForEach(SortOrder.allCases) { Text($0.title).tag($0) }
    }
}
```

Slider with labelled ends:
```swift
Slider(value: $volume, in: 0...1) {
    Text("Volume")
} minimumValueLabel: {
    Image(systemName: "speaker")
} maximumValueLabel: {
    Image(systemName: "speaker.wave.3")
}
```

Async work in a button:
```swift
Button {
    Task { isSaving = true; await save(); isSaving = false }
} label: {
    if isSaving { ProgressView() } else { Text("Upload") }
}
.disabled(isSaving)
```

Sizes: `.controlSize(.small … .extraLarge)`, not padding hacks.

## Avoid
- `onTapGesture` as a button; it loses highlighting and accessibility.
- Several prominent or tinted buttons side by side.
- Custom toggles, checkboxes or radio buttons; use `Toggle` and `Picker`.
- Tiny tap targets under 44×44 pt.
- Disabling a button without showing why; add a footer or inline hint.
- Hand-made glass or gradient pill buttons.
