# Feedback & empty states

## Principles
- Never show a blank screen. An empty state says what belongs here and how to get it.
- Loading is visible but quiet: a centred `ProgressView` on first load, placeholders or inline spinners after that.
- Errors say what happened in plain words and offer a next step (retry, edit, go back). No codes or stack traces.
- Confirm success lightly: a haptic, a checkmark, the item appearing. Save alerts for things that need a decision.
- Destructive or irreversible actions ask first; reversible ones just happen (ideally with undo).

## SwiftUI idioms
Empty state with an action:
```swift
ContentUnavailableView {
    Label("No Workouts", systemImage: "figure.run")
} description: {
    Text("Your logged workouts will appear here.")
} actions: {
    Button("Log Workout") { showingAdd = true }
        .buttonStyle(.borderedProminent)
}
```

Search with no results:
```swift
.overlay {
    if !query.isEmpty && results.isEmpty {
        ContentUnavailableView.search(text: query)
    }
}
```

Model the state explicitly:
```swift
enum LoadState<T> { case loading, loaded(T), failed(String) }

switch state {
case .loading:
    ProgressView("Loading…")
case .loaded(let items) where items.isEmpty:
    ContentUnavailableView("Nothing Yet", systemImage: "tray")
case .loaded(let items):
    ItemList(items: items)
case .failed(let message):
    ContentUnavailableView {
        Label("Couldn't Load", systemImage: "exclamationmark.triangle")
    } description: { Text(message) } actions: {
        Button("Try Again") { Task { await load() } }
    }
}
```

Placeholders while content arrives:
```swift
ItemRow(item: .placeholder).redacted(reason: .placeholder)
```

Determinate progress: `ProgressView(value: done, total: total)`.

Haptics (iOS 17+), triggered by a value change:
```swift
.sensoryFeedback(.success, trigger: completedCount)
.sensoryFeedback(.selection, trigger: selectedTab)
.sensoryFeedback(.impact(weight: .light), trigger: tapCount)
.sensoryFeedback(.error, trigger: errorCount)
```
Use haptics for meaningful moments (completing, toggling, snapping), not every tap.

Alerts for decisions or blocking errors only:
```swift
.alert("Delete All Entries?", isPresented: $confirmingReset) {
    Button("Delete All", role: .destructive) { reset() }
    Button("Cancel", role: .cancel) { }
} message: {
    Text("This can't be undone.")
}
```

Inline validation beats alerts: show a footer under the field and disable Save until valid.

Badges for counts: `.badge(unread)` on list rows and tabs.

Copy tone: short, friendly and specific. "No habits yet. Tap + to add one." Not "Error: array is empty".

## Avoid
- A spinner that never resolves; add a timeout state and retry.
- Alerts for success ("Saved!"); prefer a haptic or visible change.
- Raw error descriptions or codes in the UI.
- Empty states with a big illustration and no action.
- Haptics on scroll, on appear, or in loops.
- Blocking the whole screen with a loading overlay for a small update.
