import Foundation

enum TmuxPaneInput {
    static func command(for data: Data, pane: UInt64) -> String {
        // Both cursor modes encode the same unmodified arrow. Give tmux the
        // key name so it can encode it using the remote pane's current mode.
        if data.count == 3, data.first == 0x1b {
            let prefix = data[data.index(after: data.startIndex)]
            if prefix == 0x5b || prefix == 0x4f, let name = arrowName(data.last) {
                return "send-keys -t %\(pane) \(name)"
            }
        }
        let hex = data.map { String($0, radix: 16) }.joined(separator: " ")
        return "send-keys -H -t %\(pane) \(hex)"
    }

    private static func arrowName(_ finalByte: UInt8?) -> String? {
        switch finalByte {
        case 0x41: "Up"
        case 0x42: "Down"
        case 0x43: "Right"
        case 0x44: "Left"
        default: nil
        }
    }
}
