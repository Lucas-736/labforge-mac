import Foundation
import IOKit

/// Reads the system-wide keyboard / mouse idle time from `IOHIDSystem`.
/// Needs no Accessibility, Input Monitoring or Screen Recording permission.
enum IdleMonitorService: Sendable {
    /// Seconds since the last HID event, or `0` when unavailable.
    static func systemIdleSeconds() -> TimeInterval {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        guard let property = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString,
                                                             kCFAllocatorDefault, 0)?.takeRetainedValue() else { return 0 }
        let nanos: UInt64
        if let number = property as? NSNumber {
            nanos = number.uint64Value
        } else if let data = property as? Data, data.count >= MemoryLayout<UInt64>.size {
            nanos = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        } else {
            return 0
        }
        let seconds = TimeInterval(nanos) / 1_000_000_000.0
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }
}
