// Slice-coverage sample for modules that cross-import SwiftUI/CoreData overlays: importing both halves of a
// pair makes the compiler load an overlay (_SwiftData_CoreData, _CoreMotion_SwiftUI, ...), so tracing this pulls
// those overlay modules into the slice and the closure check proves the pairs still compile against it.
// Compiled and linked, never run. No macros and no `@State` (SDK 27.2 makes it a macro).
import CoreData
import CoreMotion
import DataDetection
import SwiftData
import SwiftUI

func makeStoreConfiguration() -> ModelConfiguration { ModelConfiguration(isStoredInMemoryOnly: true) }

func makeContainer() -> NSPersistentContainer { NSPersistentContainer(name: "Demo") }

func accelerometerIsAvailable() -> Bool { CMMotionManager().isAccelerometerAvailable }

@main
struct CrossImportsApp: App {
    var body: some Scene {
        WindowGroup { Text("Cross imports: \(accelerometerIsAvailable() ? "motion" : "no motion")") }
    }
}
