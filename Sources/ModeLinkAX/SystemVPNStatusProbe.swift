import Foundation
import ModeLinkCore

public enum VPNProbeOutcome: Equatable, Sendable {
    case state(VPNConnectionState)
    case launchFailed
    case timedOut
    case exitStatus(Int32)
    case invalidOutput
}

/// Read-only status through the system's own `scutil --nc list`.
/// The concrete bundle id is parsed from its explicit VPN service line; no
/// arbitrary UI switch, node name, interface name or remembered mode is used.
public enum SystemVPNStatusProbe {
    public static func read(timeout: TimeInterval = 2.0) -> VPNProbeOutcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
        process.arguments = ["--nc", "list"]

        let stdout = Pipe()
        process.standardOutput = stdout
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
        guard process.terminationStatus == 0 else {
            return .exitStatus(process.terminationStatus)
        }
        guard let text = String(data: stdout.fileHandleForReading.readDataToEndOfFile(),
                                encoding: .utf8) else {
            return .invalidOutput
        }
        return .state(SystemVPNStatusParser.parse(ncList: text))
    }
}
