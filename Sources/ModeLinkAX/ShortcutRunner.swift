import Foundation
import ModeLinkCore

public enum ShortcutRunOutcome: Equatable, Sendable {
    case success
    case launchFailed
    case timedOut
    case exitStatus(Int32)
}

/// Invokes one of the existing, user-visible route sub-shortcuts by exact name.
/// Never creates a shortcut, never edits one, never supplies user text.
public enum ShortcutRunner {
    public static func runExistingRouteShortcut(
        _ target: ModeTarget,
        timeout: TimeInterval = 10.0
    ) -> ShortcutRunOutcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", target.routeShortcutName]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .launchFailed
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            return .timedOut
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? .success : .exitStatus(process.terminationStatus)
    }
}
