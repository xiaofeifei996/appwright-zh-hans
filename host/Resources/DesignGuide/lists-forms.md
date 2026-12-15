# Lists & forms

## Principles
- `List` is the default for any collection of rows: separators, selection, swipe, editing and accessibility come free.
- `Form` is the default for settings and data entry. Group related fields into `Section`s with short headers; explain in footers.
- Rows are scannable: a leading icon or image, a title, at most one line of secondary text, and trailing detail or a control.
- Tapping a row opens it. Secondary actions go in swipe actions or a context menu.
- Keep inputs native: `TextField`, `Toggle`, `Picker`, `DatePicker`, `Stepper`.

## List styles
- `.insetGrouped` – sectioned content (the `Form` default).
- `.plain` – feeds and long uniform lists.

## SwiftUI idioms
```swift
List {
    Section("Today") {
        ForEach(tasks) { task in
            Label {
                VStack(alignment: .leading) {
                    Text(task.title)
                    Text(task.due, style: .time)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.done ? .green : .secondary)
            }
            .swipeActions {
                Button("Delete", systemImage: "trash", role: .destructive) { delete(task) }
            }
            .swipeActions(edge: .leading) {
                Button("Done", systemImage: "checkmark") { toggle(task) }.tint(.green)
            }
        }
        .onDelete { tasks.remove(atOffsets: $0) }  // Edit mode; .swipeActions replaces its swipe
        .onMove { tasks.move(fromOffsets: $0, toOffset: $1) }
    }
}
.listStyle(.insetGrouped)
.toolbar { EditButton() }
```

Key–value rows use `LabeledContent`:
```swift
LabeledContent("Distance", value: distance, format: .number)
```

Forms:
```swift
Form {
    Section("Details") {
        TextField("Name", text: $name)
        DatePicker("Start", selection: $start, displayedComponents: .date)
        Picker("Repeat", selection: $repeatRule) {
            ForEach(RepeatRule.allCases) { Text($0.title).tag($0) }
        }
    }
    Section {
        Toggle("Remind Me", isOn: $remind)
        Stepper("Goal: \(goal)", value: $goal, in: 1...20)
    } footer: {
        Text("Reminders arrive at 9 AM.")
    }
    Section {
        Button("Delete Habit", role: .destructive) { confirmDelete = true }
    }
}
```

Text input: `.textContentType`, `.keyboardType(.decimalPad)`, `.submitLabel(.done)`; focus with `@FocusState`.

Long-press actions: `.contextMenu { Button("Duplicate", systemImage: "plus.square.on.square") { } }`.

Pull to refresh: `.refreshable { await reload() }`.

Density, sparingly: `.listSectionSpacing(.compact)` (iOS 17+), `.listRowSeparator(.hidden)` where rows are visually distinct.

## Avoid
- `ScrollView` + `VStack` to rebuild a list; you lose swipe, editing and VoiceOver row semantics.
- A "Save" button floating in a form; put it in the toolbar's confirmation slot.
- Free text for constrained values; use a picker, stepper or date picker.
- Placeholder as the only label for an unclear field.
