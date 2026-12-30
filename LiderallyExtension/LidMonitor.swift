import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt

/// Reports the physical opening and closing of the Mac's lid, which nothing else signals:
/// a display wake or an unlock also happens with the lid open the whole time.
@MainActor
enum LidMonitor {
    private static var port: IONotificationPortRef?
    private static var notification: io_object_t = 0

    /// `kIOPMMessageClamshellStateChange`, a C macro Swift does not import.
    private static let clamshellStateChange: UInt32 = 0xE003_4100
    /// `kClamshellStateBit` of that message's argument: set while the lid is closed.
    private static let closedBit = 1

    /// Call once at extension startup.
    static func start() {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return extensionLog("[Lid] No power root domain") }
        defer { IOObjectRelease(root) }
        guard let closed = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool else { return extensionLog("[Lid] No lid on this Mac, or its state is unreadable") }
        extensionLog("[Lid] Initially \(closed ? "closed" : "open")")
        post(closed: closed)

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, .main)
        let status = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { _, _, message, argument in
            guard message == LidMonitor.clamshellStateChange else { return }
            // The state travels in the message, so a close and an open that arrive
            // together after sleep are both seen, in order.
            let closed = Int(bitPattern: argument) & LidMonitor.closedBit != 0
            MainActor.assumeIsolated {
                extensionLog("[Lid] \(closed ? "Closed" : "Opened")")
                LidMonitor.post(closed: closed)
            }
        }, nil, &notification)
        extensionLog("[Lid] Watching (status \(status))")
        self.port = port
    }

    private static func post(closed: Bool) {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &displays, &count)
        let builtIn = displays.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
        PlaybackStore.post(.lidChanged(closed: closed, builtInDisplay: builtIn))
    }
}
