// Spike 2a sample: a SwiftUI app that leans on the macros app code commonly uses,
// so compiling it in-app exercises Apple's macro plugins:
//   SwiftUIMacros   @State, @Entry, @Animatable
//   PreviewsMacros  #Preview, @Previewable
//   ObservationMacros @Observable, @ObservationIgnored (→ @ObservationTracked)
//   SwiftDataMacros @Model, @Attribute, @Relationship, @Transient
//   FoundationMacros #Predicate
//   SwiftMacros     @TaskLocal, @DebugDescription
import Observation
import SwiftData
import SwiftUI

extension EnvironmentValues {
    @Entry var accentLabel: String = "entry-default"
}

@Observable
final class CounterStore {
    var count = 0
    @ObservationIgnored var history: [Int] = []

    func increment() {
        history.append(count)
        count += 1
    }
}

@Model
final class Folder {
    @Attribute(.unique) var name: String
    @Relationship(deleteRule: .cascade, inverse: \Note.folder) var notes: [Note] = []
    init(name: String) { self.name = name }
}

@Model
final class Note {
    var title: String
    var stars: Int
    var folder: Folder?
    @Transient var isSelected = false
    init(title: String, stars: Int) {
        self.title = title
        self.stars = stars
    }
}

@DebugDescription
struct Point {
    var x: Int
    var y: Int
    var debugDescription: String { "(\(x), \(y))" }
}

enum Request {
    @TaskLocal static var id = "none"
}

@Animatable
struct Pulse: Shape {
    var inset: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(ellipseIn: rect.insetBy(dx: inset, dy: inset))
    }
}

@MainActor
func seededContainer() -> ModelContainer? {
    guard let container = try? ModelContainer(
        for: Folder.self, Note.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)) else { return nil }
    let inbox = Folder(name: "Inbox")
    container.mainContext.insert(inbox)
    for (title, stars) in [("a", 1), ("b", 3), ("c", 5)] {
        let note = Note(title: title, stars: stars)
        note.folder = inbox
        container.mainContext.insert(note)
    }
    return container
}

@MainActor
func starredCount(in container: ModelContainer?) -> Int {
    let starred = #Predicate<Note> { $0.stars >= 3 }
    return (try? container?.mainContext.fetchCount(FetchDescriptor(predicate: starred))) ?? -1
}

struct MacroView: View {
    @State private var store = CounterStore()
    @State private var inset: CGFloat = 8
    @Environment(\.accentLabel) private var accentLabel
    let starred: Int

    var body: some View {
        VStack(spacing: 12) {
            Text("Macros on device").font(.title)
            Text("@Observable count: \(store.count)")
            Text("@Entry: \(accentLabel)")
            Text("#Predicate starred: \(starred)")
            Text("@TaskLocal: \(Request.$id.withValue("req-42") { Request.id })")
            Text("@DebugDescription: \(String(reflecting: Point(x: 3, y: 4)))")
            Pulse(inset: inset).stroke(.blue, lineWidth: 3).frame(width: 80, height: 80)
            Button("Tap") {
                store.increment()
                withAnimation { inset = inset == 8 ? 24 : 8 }
            }
        }
        .padding()
    }
}

@main
struct MacrosApp: App {
    let container = seededContainer()

    var body: some Scene {
        WindowGroup {
            MacroView(starred: starredCount(in: container))
                .environment(\.accentLabel, "from @Entry")
        }
    }
}

#Preview("Counter") {
    MacroView(starred: 2)
}

#Preview {
    @Previewable @State var label = "previewable"
    Text(label)
}
