# Overview: designing a new app's UI

Read this first, then open the topics your app needs.

## Principles
- Content first. Chrome (bars, buttons, decoration) exists to serve the user's data; keep it quiet.
- Use system components before custom ones. They come with Dynamic Type, dark mode, accessibility and the iOS 26 Liquid Glass look for free.
- One accent colour, applied with `.tint`. Everything else uses semantic colours.
- Every screen has four states: content, empty, loading and error. Design all four before polishing any.

## Approach, in order
1. **Pick a structure.** One main list or dashboard → a single `NavigationStack`. Two to five peer areas → `TabView`. A quick task or editor → a sheet. See `navigation`.
2. **Pick components.** Collections of rows → `List`. Settings or data entry → `Form`. Actions → `Button` with a system style. See `lists-forms` and `controls`.
3. **Set type and colour.** Text styles only (`.headline`, `.body`, `.caption`); semantic colours (`.primary`, `.secondary`, grouped backgrounds). See `typography` and `color-dark-mode`.
4. **Add icons.** SF Symbols in labels and toolbars. See `sf-symbols`.
5. **Handle states.** `ContentUnavailableView` for empty and error, `ProgressView` for loading, haptics for success. See `feedback-empty-states`.
6. **Check access and motion.** Labels for icon-only buttons, large text, reduced motion. See `accessibility` and `motion`.

## Skeleton
```swift
@main struct HabitApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                HabitList()
                    .navigationTitle("Habits")
            }
            .tint(.teal)
        }
    }
}

struct HabitList: View {
    @State private var habits: [Habit] = []
    @State private var showingAdd = false
    var body: some View {
        List(habits) { HabitRow(habit: $0) }
            .overlay {
                if habits.isEmpty {
                    ContentUnavailableView("No Habits",
                        systemImage: "checklist",
                        description: Text("Tap + to add your first habit."))
                }
            }
            .toolbar {
                Button("Add", systemImage: "plus") { showingAdd = true }
            }
            .sheet(isPresented: $showingAdd) { AddHabitView() }
    }
}
```

## Topic map
- `layout-spacing`: margins, stacks, safe areas, size classes
- `typography`: text styles, Dynamic Type, weights
- `color-dark-mode`: semantic colours, accent, materials, Liquid Glass
- `navigation`: stacks, tabs, sheets, toolbars, search
- `lists-forms`: list styles, rows, swipe actions, forms
- `controls`: buttons, toggles, pickers, menus
- `sf-symbols`: choosing and styling icons
- `feedback-empty-states`: empty, loading, error, haptics, alerts
- `accessibility`: VoiceOver, large text, contrast
- `motion`: animation, transitions, reduced motion

## Avoid
- Custom tab bars, nav bars or back buttons.
- Several competing accent colours or gradients behind everything.
- Hard-coded font sizes, hex colours and fixed frames.
- A blank screen when there's no data, or a spinner with no way out.
- Big tiles where a list would do.
