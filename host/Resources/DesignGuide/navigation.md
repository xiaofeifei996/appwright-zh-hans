# Navigation

## Principles
- Choose one primary structure: a single `NavigationStack` for hierarchical apps, a `TabView` for 2–5 peer areas. Each tab owns its own stack.
- Push (drill down) for exploring content; present a sheet for a self-contained task such as adding or editing.
- Every screen has a clear title and a standard way back. Never trap the user.
- Put actions in the toolbar, close to the content they affect. One primary action per screen.
- Use standard bars. On iOS 26 they render as Liquid Glass, float over content and get scroll edge effects for free.

## SwiftUI idioms
Value-based navigation:
```swift
NavigationStack {
    List(trips) { trip in
        NavigationLink(value: trip) { TripRow(trip: trip) }
    }
    .navigationTitle("Trips")
    .navigationDestination(for: Trip.self) { TripDetail(trip: $0) }
}
```

Tabs (the `Tab` type is iOS 18+):
```swift
TabView {
    Tab("Today", systemImage: "sun.max") { NavigationStack { TodayView() } }
    Tab("History", systemImage: "clock") { NavigationStack { HistoryView() } }
    Tab(role: .search) { NavigationStack { SearchView() } }
}
```
iOS 26 only: `.tabBarMinimizeBehavior(.onScrollDown)` lets the bar shrink while reading; `.tabViewBottomAccessory { NowPlayingBar() }` adds a persistent accessory above it.

Toolbars:
```swift
.toolbar {
    ToolbarItem(placement: .topBarTrailing) {
        Button("Add", systemImage: "plus") { showingAdd = true }
    }
    ToolbarItem(placement: .bottomBar) {
        Button("Filter", systemImage: "line.3.horizontal.decrease") { }
    }
}
```
On iOS 26, `ToolbarSpacer(.fixed)` separates groups of toolbar buttons.

Sheets for tasks; detents for lightweight panels:
```swift
.sheet(isPresented: $showingAdd) {
    NavigationStack { AddTripForm() }
        .presentationDetents([.medium, .large])
}

struct AddTripForm: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form { ... }
            .navigationTitle("New Trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(); dismiss() } }
            }
    }
}
```
Use `.sheet(item:)` when editing a specific item. Reserve `.fullScreenCover` for immersive flows (camera, onboarding).

Search:
```swift
.searchable(text: $query, prompt: "Search trips")
```

Read `dismiss` inside the sheet's view; in the presenter it dismisses the presenter.

Confirm destructive actions next to the trigger:
```swift
.confirmationDialog("Delete trip?", isPresented: $confirming) {
    Button("Delete", role: .destructive) { delete() }
}
```

## Avoid
- `NavigationView` (deprecated) or nesting a `NavigationStack` inside another.
- Custom back buttons, hamburger menus and side drawers.
- More than 5 tabs, or tabs used as actions ("Add" tab).
- Stacking sheets on sheets; finish or dismiss first.
- Hiding the nav bar to draw a custom header.
- Custom backgrounds on sheets or bars; on iOS 26 they can interfere with the glass and scroll edge effect.
