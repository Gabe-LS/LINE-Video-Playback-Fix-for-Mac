// Test helper: launch Video Player for LINE and report when its window becomes visible.
//   winprobe <player-exe> <seconds-to-run> <player args...>
// Prints: ms from launch until a fully opaque on-screen window owned by the
// player exists, that window's size, and the player's own debug output.
import Foundation
import CoreGraphics

let args = CommandLine.arguments
let exe = args[1], runFor = Double(args[2])!
let p = Process()
p.executableURL = URL(fileURLWithPath: exe)
p.arguments = Array(args.dropFirst(3))
let t0 = Date()
try! p.run()
let pid = p.processIdentifier
var seen = false
while Date().timeIntervalSince(t0) < runFor {
    if !seen, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
        for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
            let alpha = w[kCGWindowAlpha as String] as? Double ?? 0
            let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
            if alpha >= 1 {
                print(String(format: "window visible after %.0f ms, size %.0fx%.0f",
                             Date().timeIntervalSince(t0) * 1000, b["Width"] ?? 0, b["Height"] ?? 0))
                seen = true
            }
        }
    }
    usleep(5_000)
}
if !seen { print("window never became visible") }
print("player still running at end:", p.isRunning)
p.terminate()
