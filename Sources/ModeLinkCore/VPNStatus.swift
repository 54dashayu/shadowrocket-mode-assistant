import Foundation

/// VPN state comes only from an explicit system source, never from an
/// arbitrary accessibility switch or from a node name.
public enum VPNConnectionState: Equatable, Sendable {
    case connected
    case disconnected
    case connecting
    case unknown
}

/// Parser for the read-only `scutil --nc list` output observed on this Mac:
///
///     * (Connected) 1482... VPN (com.liguangming.Shadowrocket) "Shadowrocket" [...]
///
/// Exactly one line for the bundle identifier must exist. Unknown formats or
/// multiple matching services become `.unknown`; scanning is never done via a
/// generic "any switch labelled VPN".
public enum SystemVPNStatusParser {
    public static func parse(ncList out: String) -> VPNConnectionState {
        let lines = out.split(whereSeparator: \.isNewline).map(String.init)
        let candidates = lines.filter {
            $0.contains("VPN (com.liguangming.Shadowrocket)")
        }
        guard candidates.count == 1 else { return .unknown }

        var line = candidates[0].trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("*") {
            line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        guard line.hasPrefix("("), let close = line.firstIndex(of: ")") else {
            return .unknown
        }
        let raw = String(line[line.index(after: line.startIndex)..<close])
            .trimmingCharacters(in: .whitespaces)
        switch raw.lowercased() {
        case "connected": return .connected
        case "disconnected": return .disconnected
        case "connecting", "reconnecting": return .connecting
        default: return .unknown
        }
    }

    public static func vpnBool(_ state: VPNConnectionState) -> Bool? {
        switch state {
        case .connected: return true
        case .disconnected: return false
        case .connecting, .unknown: return nil
        }
    }
}
