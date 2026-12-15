import Darwin
import Foundation
import os

/// Process memory readings from the kernel's footprint ledger (what jetsam uses).
enum Memory {
    struct Snapshot: Codable {
        let physFootprint: UInt64
        let ledgerPeak: UInt64
    }

    static func snapshot() -> Snapshot? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return Snapshot(physFootprint: info.phys_footprint,
                        ledgerPeak: UInt64(info.ledger_phys_footprint_peak))
    }

    /// Bytes the app may still allocate before hitting its jetsam limit (0 on macOS/sim).
    static func available() -> UInt64 { UInt64(os_proc_available_memory()) }
}

/// Samples phys_footprint on a background thread while a stage runs.
final class FootprintSampler: @unchecked Sendable {
    private let interval: TimeInterval
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var minAvailable: UInt64 = .max
    private var running = false
    private var thread: Thread?

    init(intervalMs: Double = 5) { interval = intervalMs / 1000 }

    func start() {
        lock.withLock { peak = 0; minAvailable = .max; running = true }
        let t = Thread { [weak self] in self?.loop() }
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
    }

    /// Stops sampling; returns (peak phys_footprint, min os_proc_available_memory).
    func stop() -> (peak: UInt64, minAvailable: UInt64) {
        sample()
        return lock.withLock {
            running = false
            return (peak, minAvailable == .max ? 0 : minAvailable)
        }
    }

    private func loop() {
        while lock.withLock({ running }) {
            sample()
            Thread.sleep(forTimeInterval: interval)
        }
    }

    private func sample() {
        let fp = Memory.snapshot()?.physFootprint ?? 0
        let avail = Memory.available()
        lock.withLock {
            peak = max(peak, fp)
            minAvailable = min(minAvailable, avail)
        }
    }
}
