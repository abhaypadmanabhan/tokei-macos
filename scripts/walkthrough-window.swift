import AppKit
import CoreGraphics

// Inspect only the recorder-owned process. No Accessibility permission or input events.
guard CommandLine.arguments.count == 3, let pid = Int32(CommandLine.arguments[1]) else {
    fputs("usage: walkthrough-window <pid> <window-title>\n", stderr)
    exit(64)
}
NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateIgnoringOtherApps])
let title = CommandLine.arguments[2]
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
guard let window = windows.first(where: {
    ($0[kCGWindowOwnerPID as String] as? Int32) == pid &&
    ($0[kCGWindowName as String] as? String) == title &&
    ($0[kCGWindowLayer as String] as? Int) == 0
}), let id = window[kCGWindowNumber as String] as? UInt32 else {
    fputs("Waiting for recorder-owned window\n", stderr)
    exit(1)
}
print(id)
