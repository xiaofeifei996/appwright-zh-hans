import SwiftUI
import Observation

extension EnvironmentValues {
    @Entry var sampleFlag: Bool = false
}

@Observable
final class Counter {
    var count = 0
    @ObservationIgnored var cache: [Int] = []
}

struct CounterView: View {
    @State private var n = 0
    @State var label: String = "x"
    var body: some View {
        Text("\(n) \(label)")
    }
}

#Preview {
    CounterView()
}
