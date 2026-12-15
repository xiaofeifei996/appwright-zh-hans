import SwiftUI

@main
struct HelloApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    // SDK 27.2's `@State` is a macro (SwiftUIMacros plugin, macOS-only), so
    // use the State property-wrapper type explicitly: no macro expansion.
    private let count = State(initialValue: 0)

    var body: some View {
        VStack(spacing: 16) {
            Text("Hello")
                .font(.largeTitle)
            Button("Tapped \(count.wrappedValue)") {
                count.wrappedValue += 1
            }
        }
    }
}
