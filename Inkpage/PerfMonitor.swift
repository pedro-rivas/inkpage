#if DEBUG
import UIKit
import os

/// Logs a line that stays readable in the device log (plain NSLog text is hidden on a real device).
func debugLog(_ format: String, _ arguments: CVarArg...) {
    let line = String(format: format, arguments: arguments)
    os_log("%{public}@", line)
}

/// Debug-only measurement of how the editor behaves while it is used.
/// Once a second it logs: frames delivered, the worst gap between frames,
/// late frames, process CPU, memory, and the time spent drawing and editing.
final class PerfMonitor: NSObject {
    static let shared = PerfMonitor()

    /// Tells the monitor whether the document is being scrolled right now.
    var isScrolling: (() -> Bool)?
    /// Set while a scripted scroll is running (the scroll view does not report it as dragging).
    var scriptedScroll = false

    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var windowStart: CFTimeInterval = 0
    private var frames = 0
    private var lateFrames = 0
    private var worstFrame: Double = 0
    private var scrollFrames = 0
    private var draws = 0
    private var drawTotal: Double = 0
    private var drawMax: Double = 0
    private var edits = 0
    private var editTotal: Double = 0
    private var editMax: Double = 0

    func start() {
        guard link == nil else { return }
        lastTimestamp = 0
        windowStart = 0
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    func recordDraw(milliseconds: Double) {
        draws += 1
        drawTotal += milliseconds
        drawMax = max(drawMax, milliseconds)
    }

    /// One edit: model change plus layout (keystroke, delete, formatting, undo, redo).
    func recordEdit(milliseconds: Double) {
        edits += 1
        editTotal += milliseconds
        editMax = max(editMax, milliseconds)
    }

    @objc private func tick(_ link: CADisplayLink) {
        if lastTimestamp == 0 {
            lastTimestamp = link.timestamp
            windowStart = link.timestamp
            return
        }
        let gap = link.timestamp - lastTimestamp
        let expected = link.targetTimestamp - link.timestamp
        lastTimestamp = link.timestamp
        frames += 1
        worstFrame = max(worstFrame, gap * 1000)
        // A frame that arrives more than half a refresh late means the main thread was busy.
        if expected > 0, gap > expected * 1.5 { lateFrames += 1 }
        if scriptedScroll || isScrolling?() == true { scrollFrames += 1 }

        guard link.timestamp - windowStart >= 1 else { return }
        debugLog("Inkpage perf: frames=%d worst=%.1fms late=%d scrollFrames=%d cpu=%.0f%% mem=%.0fMB draws=%d drawAvg=%.2fms drawMax=%.2fms edits=%d editAvg=%.2fms editMax=%.2fms",
              frames, worstFrame, lateFrames, scrollFrames, Self.cpuPercent(), Self.memoryMegabytes(),
              draws, draws > 0 ? drawTotal / Double(draws) : 0, drawMax,
              edits, edits > 0 ? editTotal / Double(edits) : 0, editMax)
        windowStart = link.timestamp
        frames = 0
        lateFrames = 0
        worstFrame = 0
        scrollFrames = 0
        draws = 0
        drawTotal = 0
        drawMax = 0
        edits = 0
        editTotal = 0
        editMax = 0
    }

    /// CPU use of this process across all its threads; 100 means one full core.
    static func cpuPercent() -> Double {
        var threads: thread_act_array_t?
        var count = mach_msg_type_number_t(0)
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return 0 }
        var total = 0.0
        for index in 0..<Int(count) {
            var info = thread_basic_info()
            var size = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                    thread_info(threads[index], thread_flavor_t(THREAD_BASIC_INFO), $0, &size)
                }
            }
            if result == KERN_SUCCESS, info.flags & TH_FLAGS_IDLE == 0 {
                total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100
            }
        }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)),
                      vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        return total
    }

    /// The memory figure iOS uses when deciding whether an app uses too much.
    static func memoryMegabytes() -> Double {
        var info = task_vm_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}

/// Counts calls and time per named operation between two `report` calls.
enum Prof {
    private static var entries: [String: (count: Int, total: Double)] = [:]

    static func add(_ name: String, since start: CFAbsoluteTime) {
        var entry = entries[name] ?? (0, 0)
        entry.count += 1
        entry.total += (CFAbsoluteTimeGetCurrent() - start) * 1000
        entries[name] = entry
    }

    static func report(_ label: String) {
        let text = entries.sorted { $0.value.total > $1.value.total }.prefix(10)
            .map { String(format: "%@ x%d %.1fms", $0.key, $0.value.count, $0.value.total) }.joined(separator: ", ")
        debugLog("Inkpage prof %@: %@", label, text)
        entries.removeAll()
    }
}
#endif
