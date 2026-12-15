// Slice-coverage sample: touches the minimal API of each extra Apple framework
// guest apps may use, so tracing it pulls their interfaces, headers and .tbd
// files into the SDK slice. The code is compiled and linked, never run; the real
// calls sit inside functions so the object file references their symbols.
// Each framework has its own `#if !OMIT_<FW>` block so its marginal slice cost
// can be measured (`EXTRA_FE="-D OMIT_VISION" scripts/dryrun.sh ...`).
// SDK 27.2's `@State` is a macro, so views use the `State` type directly.
import SwiftUI

#if !OMIT_AVFOUNDATION
import AVFoundation

func makePlayer(url: URL) -> AVPlayer { AVPlayer(url: url) }

func makeRecorder(url: URL) throws -> AVAudioRecorder {
    try AVAudioRecorder(url: url, settings: [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: 44_100,
        AVNumberOfChannelsKey: 1,
    ])
}
#endif

#if !OMIT_AVKIT
import AVKit

struct PlayerScreen: View {
    let player: AVPlayer
    var body: some View { VideoPlayer(player: player) }
}
#endif

#if !OMIT_VISION
import Vision

func recognizeText(in cgImage: CGImage) throws -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    try VNImageRequestHandler(cgImage: cgImage).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}
#endif

#if !OMIT_COREML
import CoreML

func makeModelConfiguration() -> MLModelConfiguration {
    let config = MLModelConfiguration()
    config.computeUnits = .all
    return config
}
#endif

#if !OMIT_MAPKIT
import MapKit

struct MapScreen: View {
    var body: some View { Map(initialPosition: .automatic) }
}
#endif

#if !OMIT_PHOTOSUI
import PhotosUI

struct PickerScreen: View {
    var body: some View {
        PhotosPicker(selection: Binding<PhotosPickerItem?>.constant(nil), matching: .images) {
            Text("Choose a photo")
        }
    }
}
#endif

#if !OMIT_SPEECH
import Speech

func makeRecognizer() -> SFSpeechRecognizer? { SFSpeechRecognizer(locale: Locale(identifier: "en-US")) }
#endif

#if !OMIT_CHARTS
import Charts

struct ChartScreen: View {
    struct Point: Identifiable { let id: String; let value: Double }
    let points = [Point(id: "Mon", value: 3), Point(id: "Tue", value: 5)]
    var body: some View {
        Chart(points) { point in
            BarMark(x: .value("Day", point.id), y: .value("Count", point.value))
            LineMark(x: .value("Day", point.id), y: .value("Count", point.value))
        }
    }
}
#endif

#if !OMIT_CONTACTS
import Contacts

func fetchContactNames() throws -> [String] {
    let keys: [CNKeyDescriptor] = [CNContactGivenNameKey as CNKeyDescriptor, CNContactFamilyNameKey as CNKeyDescriptor]
    var names: [String] = []
    try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
        names.append(contact.givenName + " " + contact.familyName)
    }
    return names
}
#endif

#if !OMIT_EVENTKIT
import EventKit

func upcomingEventTitles(store: EKEventStore) async throws -> [String] {
    guard try await store.requestFullAccessToEvents() else { return [] }
    let predicate = store.predicateForEvents(withStart: Date(), end: Date().addingTimeInterval(86_400), calendars: nil)
    return store.events(matching: predicate).map(\.title)
}

func addReminder(store: EKEventStore, title: String) throws {
    let reminder = EKReminder(eventStore: store)
    reminder.title = title
    reminder.calendar = store.defaultCalendarForNewReminders()
    try store.save(reminder, commit: true)
}
#endif

#if !OMIT_WEBKIT
import WebKit

struct WebScreen: UIViewRepresentable {
    let html: String
    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.loadHTMLString(html, baseURL: nil)
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif

#if !OMIT_SPRITEKIT
import SpriteKit

func makeSpriteScene() -> SKScene {
    let scene = SKScene(size: CGSize(width: 200, height: 200))
    let node = SKShapeNode(circleOfRadius: 20)
    node.run(.repeatForever(.rotate(byAngle: .pi, duration: 1)))
    scene.addChild(node)
    return scene
}

struct SpriteScreen: View {
    var body: some View { SpriteView(scene: makeSpriteScene()) }
}
#endif

#if !OMIT_SCENEKIT
import SceneKit

func makeSolidScene() -> SCNScene {
    let scene = SCNScene()
    scene.rootNode.addChildNode(SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0.1)))
    return scene
}

struct SolidScreen: View {
    var body: some View { SceneView(scene: makeSolidScene(), options: [.allowsCameraControl]) }
}
#endif

#if !OMIT_NATURALLANGUAGE
import NaturalLanguage

func sentimentScore(of text: String) -> String? {
    let tagger = NLTagger(tagSchemes: [.sentimentScore])
    tagger.string = text
    return tagger.tag(at: text.startIndex, unit: .paragraph, scheme: .sentimentScore).0?.rawValue
}

func dominantLanguage(of text: String) -> NLLanguage? { NLLanguageRecognizer.dominantLanguage(for: text) }
#endif

#if !OMIT_COREHAPTICS
import CoreHaptics

func playTap() throws {
    let engine = try CHHapticEngine()
    try engine.start()
    let tap = CHHapticEvent(eventType: .hapticTransient, parameters: [], relativeTime: 0)
    try engine.makePlayer(with: CHHapticPattern(events: [tap], parameters: [])).start(atTime: 0)
}
#endif

@main
struct FrameworksApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("Frameworks").font(.largeTitle)
            #if !OMIT_AVKIT
            PlayerScreen(player: AVPlayer())
            #endif
            #if !OMIT_MAPKIT
            MapScreen()
            #endif
            #if !OMIT_PHOTOSUI
            PickerScreen()
            #endif
            #if !OMIT_CHARTS
            ChartScreen()
            #endif
            #if !OMIT_WEBKIT
            WebScreen(html: "<p>hello</p>")
            #endif
            #if !OMIT_SPRITEKIT
            SpriteScreen()
            #endif
            #if !OMIT_SCENEKIT
            SolidScreen()
            #endif
        }
    }
}
