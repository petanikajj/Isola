import Foundation
import os

/// Restarts Isola when its main thread stops answering. A frozen island just sits there, and opening
/// Isola again does nothing, so without this a hang looks like an app that won't open.
enum Watchdog {
    /// Long enough that a slow moment (waking from sleep, a busy Mac) never counts as a freeze.
    nonisolated static let limit: Double = 30
    nonisolated private static let lastRestartKey = "isola.watchdogRestart"

    nonisolated static func start() {
        // Uptime stops while the Mac sleeps, so sleep never looks like a freeze.
        let lastBeat = OSAllocatedUnfairLock(initialState: DispatchTime.now().uptimeNanoseconds)
        Thread.detachNewThread {
            while true {
                DispatchQueue.main.async { lastBeat.withLock { $0 = DispatchTime.now().uptimeNanoseconds } }
                Thread.sleep(forTimeInterval: 2)
                let silent = Double(DispatchTime.now().uptimeNanoseconds - lastBeat.withLock { $0 }) / 1e9
                if silent > limit, !debuggerAttached() {
                    restart(silentFor: silent)
                    return
                }
            }
        }
    }

    /// A helper saves where the main thread is stuck to ~/Library/Logs/Isola, ends this copy and opens a new one.
    /// If the last restart was under two minutes ago, Isola stays closed rather than freezing and restarting in a loop.
    nonisolated private static func restart(silentFor silent: Double) {
        Logger(subsystem: "app.isola", category: "watchdog").fault("Main thread silent for \(Int(silent)) s, restarting")
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        let reopen = now - defaults.double(forKey: lastRestartKey) > 120
        defaults.set(now, forKey: lastRestartKey)
        defaults.synchronize()   // this process is about to be killed

        let logs = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Isola")
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        helper.arguments = ["-c", """
            /usr/bin/sample "$1" 2 -file "$2" >/dev/null 2>&1
            kill -9 "$1"
            [ "$3" = 1 ] && sleep 1 && /usr/bin/open "$4"
            """, "watchdog", String(getpid()), logs.appending(path: "freeze-\(stamp).txt").path, reopen ? "1" : "0", Bundle.main.bundlePath]
        do { try helper.run() } catch { exit(1) }
    }

    nonisolated private static func debuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        return sysctl(&mib, 4, &info, &size, nil, 0) == 0 && info.kp_proc.p_flag & P_TRACED != 0
    }
}
