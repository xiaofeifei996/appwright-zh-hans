import Darwin
import Foundation

/// Samples the process's physical footprint (what jetsam counts on iOS) and the bytes malloc
/// has in use, every 50 ms, keeping the peaks. The gap between them is freed memory malloc
/// still holds.
final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peakFootprint: UInt64 = 0
    private var peakInUse: Int = 0
    private var timer: DispatchSourceTimer?
    private let trace = ProcessInfo.processInfo.environment["SDK_E2E_TRACE"] != nil
    private let started = Date()
    private var ticks = 0

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "memory-sampler"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
        self.timer = timer
    }

    func stop() -> (footprint: UInt64, inUse: Int) {
        timer?.cancel()
        sample()
        lock.lock(); defer { lock.unlock() }
        return (peakFootprint, peakInUse)
    }

    private func sample() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        lock.lock()
        if result == KERN_SUCCESS { peakFootprint = max(peakFootprint, info.phys_footprint) }
        peakInUse = max(peakInUse, stats.size_in_use)
        ticks += 1
        let line = trace && ticks % 4 == 0
            ? String(format: "trace %.2f s footprint %.1f MB in use %.1f MB", Date().timeIntervalSince(started),
                     Double(info.phys_footprint) / 1e6, Double(stats.size_in_use) / 1e6) : nil
        lock.unlock()
        if let line { FileHandle.standardError.write(Data((line + "\n").utf8)) }
    }
}
