// Framework probe guest: asks for each privacy permission in turn and records whether a
// prompt appeared, what the authorization became and whether the capture really worked.
// Results leave the process as tagged stdout lines, `OSWPROBE {json}` (the host reads the
// guest's output.log), and the run ends with `OSWPROBE {"done":true}`.
// No macros and no `@State` (SDK 27.2 makes it a macro); this file is also a slice-tracing sample.
@preconcurrency import AVFoundation
import CoreLocation
import Photos
import PhotosUI
import Speech
import SwiftUI
import UIKit

// MARK: - Wire format

enum ProbeWire {
    static let prefix = "OSWPROBE "

    /// One line per object, flushed so a killed guest still leaves the lines before it.
    static func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        print(prefix + String(decoding: data, as: UTF8.self))
        fflush(stdout)
    }

    static func emit(step: ProbeStep) {
        var object: [String: Any] = [
            "step": step.name, "statusBefore": step.statusBefore, "authorization": step.authorization,
            "detail": step.detail, "elapsedMs": step.elapsedMs,
        ]
        if let prompted = step.prompted { object["prompted"] = prompted }
        if let works = step.works { object["works"] = works }
        emit(object)
    }
}

struct ProbeStep: Identifiable {
    var name: String
    var statusBefore: String
    var prompted: Bool?
    var authorization: String
    var works: Bool?
    var detail: String
    var elapsedMs: Int
    var id: String { name }
}

// MARK: - Helpers

/// True when the app resigned active during `body`, which is what a system permission alert does.
@MainActor
final class PromptWatcher {
    private(set) var sawResign = false
    private var token: NSObjectProtocol?

    init() {
        token = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sawResign = true }
        }
    }

    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

final class Gate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    init(_ continuation: CheckedContinuation<T?, Never>) { self.continuation = continuation }
    func resume(_ value: T?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

/// First value `start` delivers, or nil after `timeout` seconds.
func awaitFirst<T: Sendable>(timeout: Double, _ start: (@escaping @Sendable (T) -> Void) -> Void) async -> T? {
    await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        let gate = Gate(continuation)
        start { gate.resume($0) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { gate.resume(nil) }
    }
}

func millis(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }

func name(of status: AVAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: "notDetermined"
    case .restricted: "restricted"
    case .denied: "denied"
    case .authorized: "authorized"
    @unknown default: "unknown"
    }
}

func name(of status: PHAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: "notDetermined"
    case .restricted: "restricted"
    case .denied: "denied"
    case .authorized: "authorized"
    case .limited: "limited"
    @unknown default: "unknown"
    }
}

func name(of status: CLAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: "notDetermined"
    case .restricted: "restricted"
    case .denied: "denied"
    case .authorizedAlways: "authorizedAlways"
    case .authorizedWhenInUse: "authorizedWhenInUse"
    @unknown default: "unknown"
    }
}

func name(of status: SFSpeechRecognizerAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: "notDetermined"
    case .restricted: "restricted"
    case .denied: "denied"
    case .authorized: "authorized"
    @unknown default: "unknown"
    }
}

func name(of permission: AVAudioApplication.recordPermission) -> String {
    switch permission {
    case .undetermined: "notDetermined"
    case .denied: "denied"
    case .granted: "authorized"
    @unknown default: "unknown"
    }
}

// MARK: - Camera

final class FrameGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let onFrame: @Sendable (String) -> Void
    init(onFrame: @escaping @Sendable (String) -> Void) { self.onFrame = onFrame }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame("\(CVPixelBufferGetWidth(pixels))x\(CVPixelBufferGetHeight(pixels))")
    }
}

@MainActor
func probeCamera() async -> ProbeStep {
    let started = Date()
    let before = AVCaptureDevice.authorizationStatus(for: .video)
    let watcher = PromptWatcher()
    let granted = await AVCaptureDevice.requestAccess(for: .video)
    let after = AVCaptureDevice.authorizationStatus(for: .video)
    var step = ProbeStep(
        name: "camera", statusBefore: name(of: before),
        prompted: before == .notDetermined ? watcher.sawResign : nil,
        authorization: name(of: after), works: false,
        detail: granted ? "" : "access not granted", elapsedMs: 0)
    guard granted else { step.elapsedMs = millis(since: started); return step }

    guard let device = AVCaptureDevice.default(for: .video),
          let input = try? AVCaptureDeviceInput(device: device) else {
        step.detail = "no capture device"
        step.elapsedMs = millis(since: started)
        return step
    }
    let session = AVCaptureSession()
    let output = AVCaptureVideoDataOutput()
    guard session.canAddInput(input), session.canAddOutput(output) else {
        step.detail = "cannot configure session"
        step.elapsedMs = millis(since: started)
        return step
    }
    session.addInput(input)
    session.addOutput(output)
    let frame: String? = await awaitFirst(timeout: 5) { deliver in
        let grabber = FrameGrabber(onFrame: deliver)
        output.setSampleBufferDelegate(grabber, queue: DispatchQueue(label: "fwprobe.camera"))
        objc_setAssociatedObject(output, "grabber", grabber, .OBJC_ASSOCIATION_RETAIN)
        DispatchQueue.global().async { session.startRunning() }
    }
    session.stopRunning()
    step.works = frame != nil
    step.detail = frame ?? "no frame within 5 s"
    step.elapsedMs = millis(since: started)
    return step
}

// MARK: - Microphone

@MainActor
func probeMicrophone() async -> ProbeStep {
    let started = Date()
    let before = AVAudioApplication.shared.recordPermission
    let watcher = PromptWatcher()
    let granted = await AVAudioApplication.requestRecordPermission()
    let after = AVAudioApplication.shared.recordPermission
    var step = ProbeStep(
        name: "microphone", statusBefore: name(of: before),
        prompted: before == .undetermined ? watcher.sawResign : nil,
        authorization: name(of: after), works: false,
        detail: granted ? "" : "access not granted", elapsedMs: 0)
    guard granted else { step.elapsedMs = millis(since: started); return step }

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("fwprobe-mic.m4a")
    do {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default)
        try session.setActive(true)
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ])
        guard recorder.record(forDuration: 1) else {
            step.detail = "record() returned false"
            step.elapsedMs = millis(since: started)
            return step
        }
        try await Task.sleep(nanoseconds: 1_300_000_000)
        recorder.stop()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        step.works = size > 0
        step.detail = "\(size) bytes of AAC"
    } catch {
        step.detail = "\(error.localizedDescription)"
    }
    step.elapsedMs = millis(since: started)
    return step
}

// MARK: - Location

@MainActor
final class LocationProbe: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var authContinuation: CheckedContinuation<Void, Never>?
    private var fixContinuation: CheckedContinuation<String?, Never>?

    override init() {
        super.init()
        manager.delegate = self
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.authContinuation?.resume()
            self.authContinuation = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last else { return }
        let text = String(format: "fix ±%.0f m", fix.horizontalAccuracy)
        Task { @MainActor in
            self.fixContinuation?.resume(returning: text)
            self.fixContinuation = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let text = "error: \(error.localizedDescription)"
        Task { @MainActor in
            self.fixContinuation?.resume(returning: text)
            self.fixContinuation = nil
        }
    }

    func run() async -> ProbeStep {
        let started = Date()
        let before = manager.authorizationStatus
        let watcher = PromptWatcher()
        if before == .notDetermined {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    await withCheckedContinuation { self.authContinuation = $0; self.manager.requestWhenInUseAuthorization() }
                }
                group.addTask { try? await Task.sleep(nanoseconds: 60_000_000_000); await MainActor.run { self.authContinuation?.resume(); self.authContinuation = nil } }
                await group.next()
                group.cancelAll()
            }
        }
        let after = manager.authorizationStatus
        var step = ProbeStep(
            name: "location", statusBefore: name(of: before),
            prompted: before == .notDetermined ? watcher.sawResign : nil,
            authorization: name(of: after), works: false, detail: "", elapsedMs: 0)
        guard after == .authorizedWhenInUse || after == .authorizedAlways else {
            step.detail = "services enabled: \(CLLocationManager.locationServicesEnabled())"
            step.elapsedMs = millis(since: started)
            return step
        }
        let result: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask { @MainActor in
                await withCheckedContinuation { self.fixContinuation = $0; self.manager.requestLocation() }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return await MainActor.run { () -> String? in
                    self.fixContinuation?.resume(returning: nil)
                    self.fixContinuation = nil
                    return nil
                }
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        step.works = result?.hasPrefix("fix") == true
        step.detail = result ?? "no fix within 10 s"
        step.elapsedMs = millis(since: started)
        return step
    }
}

// MARK: - Speech

@MainActor
final class SpeechProbe {
    private let synthesizer = AVSpeechSynthesizer()
    private var task: SFSpeechRecognitionTask?

    func run() async -> ProbeStep {
        let started = Date()
        let before = SFSpeechRecognizer.authorizationStatus()
        let watcher = PromptWatcher()
        let after: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        var step = ProbeStep(
            name: "speech", statusBefore: name(of: before),
            prompted: before == .notDetermined ? watcher.sawResign : nil,
            authorization: name(of: after), works: false, detail: "", elapsedMs: 0)
        guard after == .authorized, let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) else {
            step.detail = after == .authorized ? "no en-US recognizer" : "not authorized"
            step.elapsedMs = millis(since: started)
            return step
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        let onDevice = request.requiresOnDeviceRecognition
        let utterance = AVSpeechUtterance(string: "the quick brown fox")
        synthesizer.write(utterance) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 { request.endAudio() } else { request.append(pcm) }
        }
        let transcript: String? = await awaitFirst(timeout: 20) { deliver in
            self.task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal { deliver(result.bestTranscription.formattedString) }
                else if let error { deliver("error: \(error.localizedDescription)") }
            }
        }
        task?.cancel()
        step.works = transcript?.lowercased().contains("fox") == true
        step.detail = "\(onDevice ? "on-device" : "server"): \(transcript ?? "no transcript within 20 s")"
        step.elapsedMs = millis(since: started)
        return step
    }
}

// MARK: - Photos

/// The picker needs no authorization; the library read/add statuses are recorded separately.
@MainActor
func probePhotos(pickedItem: @MainActor () async -> String?) async -> ProbeStep {
    let started = Date()
    let before = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    let watcher = PromptWatcher()
    let readWrite = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    let addOnly = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    let prompted = before == .notDetermined ? watcher.sawResign : nil
    let picked = await pickedItem()
    return ProbeStep(
        name: "photos", statusBefore: name(of: before), prompted: prompted,
        authorization: name(of: readWrite), works: picked != nil,
        detail: "readWrite=\(name(of: readWrite)) addOnly=\(name(of: addOnly)) picker=\(picked ?? "skipped")",
        elapsedMs: millis(since: started))
}

// MARK: - Model and UI

@MainActor
final class ProbeModel: ObservableObject {
    @Published var steps: [ProbeStep] = []
    @Published var running = false
    @Published var finished = false
    @Published var current = ""
    @Published var awaitingPhoto = false
    @Published var pickerItem: PhotosPickerItem?
    private var photoContinuation: CheckedContinuation<String?, Never>?
    private let location = LocationProbe()
    private let speech = SpeechProbe()

    func start() {
        guard !running else { return }
        running = true
        Task {
            await record(await probeCamera())
            await record(await probeMicrophone())
            current = "location"
            await record(await location.run())
            current = "speech"
            await record(await speech.run())
            current = "photos"
            await record(await probePhotos { await self.waitForPhoto() })
            ProbeWire.emit(["done": true])
            current = ""
            finished = true
            running = false
        }
    }

    private func record(_ step: ProbeStep) async {
        steps.append(step)
        ProbeWire.emit(step: step)
    }

    private func waitForPhoto() async -> String? {
        awaitingPhoto = true
        let result = await withCheckedContinuation { photoContinuation = $0 }
        awaitingPhoto = false
        return result
    }

    func skipPhoto() { photoContinuation?.resume(returning: nil); photoContinuation = nil }

    func loaded(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            let data = try? await item.loadTransferable(type: Data.self)
            photoContinuation?.resume(returning: data.map { "\($0.count) bytes" })
            photoContinuation = nil
        }
    }
}

@main
struct FrameworkProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeView() }
    }
}

struct ProbeView: View {
    @StateObject private var model = ProbeModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Framework probe").font(.largeTitle.bold())
            Text("Tap Start, then answer each permission prompt. Pick a photo or skip when asked.")
                .font(.callout).foregroundStyle(.secondary)
            Button(model.running ? "Running \(model.current)…" : (model.finished ? "Done" : "Start")) { model.start() }
                .buttonStyle(.borderedProminent)
                .disabled(model.running || model.finished)
            if model.awaitingPhoto {
                HStack {
                    PhotosPicker(selection: $model.pickerItem, matching: .images) { Label("Pick a photo", systemImage: "photo") }
                    Button("Skip") { model.skipPhoto() }
                }
            }
            List(model.steps) { step in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(step.name).bold()
                        Spacer()
                        Image(systemName: step.works == true ? "checkmark.circle.fill" : "xmark.circle")
                            .foregroundStyle(step.works == true ? .green : .red)
                    }
                    Text("\(step.statusBefore) → \(step.authorization), prompted: \(step.prompted.map { "\($0)" } ?? "n/a")")
                        .font(.caption)
                    Text(step.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .onChange(of: model.pickerItem) { _, item in model.loaded(item) }
    }
}
