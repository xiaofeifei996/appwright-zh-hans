# Accessibility

## Principles
- Standard controls are accessible by default; mostly, don't break that.
- Every interactive element has a clear spoken name. Icon-only buttons need a text label.
- Text scales. Layouts must work from the smallest size to the largest accessibility size.
- Don't rely on colour, motion or position alone to carry meaning.
- Group related content so VoiceOver reads a row as one item, and hide pure decoration.

## SwiftUI idioms
Labels: give icon buttons a title; the icon-only style keeps it for VoiceOver.
```swift
Button("Add Habit", systemImage: "plus") { }.labelStyle(.iconOnly)

Image(systemName: "flame.fill")
    .accessibilityLabel("Streak")
Image("hero-art").accessibilityHidden(true)   // decorative
// or: Image(decorative: "hero-art")
```

Combine a row into one element and give it a summary:
```swift
HStack { icon; VStack { Text(title); Text(subtitle) }; Spacer(); Text(value) }
    .accessibilityElement(children: .combine)
```
Or write it yourself:
```swift
.accessibilityElement(children: .ignore)
.accessibilityLabel("\(habit.name), \(habit.streak) day streak")
.accessibilityValue(habit.doneToday ? "Done" : "Not done")
```

Traits and headings:
```swift
Text("This Week").font(.title3.bold()).accessibilityAddTraits(.isHeader)
// or .accessibilityHeading(.h2)
CustomCard().accessibilityAddTraits(.isButton)
```

Custom actions instead of hidden gestures:
```swift
.accessibilityAction(named: "Mark Done") { toggle(habit) }
```

Adjustable custom controls:
```swift
RatingView(rating: $rating)
    .accessibilityRepresentation {
        Stepper("Rating", value: $rating, in: 1...5)
    }
```

Dynamic Type:
```swift
@Environment(\.dynamicTypeSize) private var typeSize
@ScaledMetric private var avatarSize = 40.0
// switch HStack to VStack when typeSize.isAccessibilitySize
```
Don't cap text size unless a layout truly can't grow; if you must, `.dynamicTypeSize(...DynamicTypeSize.accessibility2)`.

System settings to honour:
```swift
@Environment(\.accessibilityReduceMotion) private var reduceMotion
@Environment(\.accessibilityReduceTransparency) private var reduceTransparency
@Environment(\.colorSchemeContrast) private var contrast        // .increased
@Environment(\.accessibilityDifferentiateWithoutColor) private var noColor
```

Voice Control: `.accessibilityInputLabels(["Add", "New Habit"])` for buttons with long or ambiguous names.

Announce important async changes:
```swift
AccessibilityNotification.Announcement("Upload complete").post()
```

Charts: give Swift Charts marks `.accessibilityLabel` and `.accessibilityValue`, or summarise the chart in a label.

Checklist before you finish:
- Every button speaks a meaningful name.
- Largest text size: nothing clipped or overlapping; rows wrap.
- Dark mode and increased contrast: text readable.
- Tap targets at least 44×44 pt.
- Status shown with an icon or word as well as colour.

## Avoid
- `onTapGesture` on views that act as buttons; use `Button`.
- Labels that repeat the type ("Add button") or the symbol name ("plus").
- Fixed heights on text containers.
- Information conveyed only by red/green.
- Hiding meaningful images from VoiceOver, or reading decorative ones.
