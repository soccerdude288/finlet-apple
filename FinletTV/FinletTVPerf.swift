import Foundation
import os

/// DEBUG cold-launch timing breadcrumbs for the tvOS fork perf pass.
/// Marks are absolute seconds from process start (`CFAbsoluteTimeGetCurrent`
/// delta vs `t0`). `NSLog` so `log show --predicate` can collect them under
/// `simctl` without Logger subsystem quirks.
enum FinletTVPerf {
    static let t0 = CFAbsoluteTimeGetCurrent()

    #if DEBUG
    private static let log = Logger(subsystem: "app.finlet.next.tv", category: "Perf")
    private static var once = Set<String>()

    /// Emit once per mark name per process (cold-launch medians).
    static func mark(_ name: String) {
        guard once.insert(name).inserted else { return }
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let line = String(format: "[FinletTVPerf] %@ t=%.3f", name, elapsed)
        NSLog("%@", line)
        log.info("\(line, privacy: .public)")
    }
    #else
    static func mark(_ name: String) {}
    #endif
}
