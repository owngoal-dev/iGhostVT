//
//  TerminalSettings.swift
//  iGhostVT
//

import Foundation
import GhosttyTerminal

enum ZmodemSetting {
    static let key = "Transfer.zmodemEnabled"
    static let defaultValue = false

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }
}

/// Experimental pixel-level scroll setting; new surfaces read it and `TerminalTab` updates open ones.
enum SmoothScrolling {
    static let key = "Terminal.smoothScrolling"
    static let defaultValue = false

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }

    static var behavior: TerminalScrollBehavior {
        isEnabled ? .settlesOnRow : .rowAtATime
    }

    static var note: String {
        String(localized: """
        Smooth Scrolling moves the text pixel by pixel as you scroll, \
        and lines it up on a row when you stop. Off, it moves a row at a time.
        """)
    }
}

/// Keystroke-level log switch; read at launch and applied immediately when toggled in Settings.
enum DetailedTerminalLog {
    static let key = "Debug.verboseTerminalLog"

    /// Gates libghostty and journal verbose output so high-volume transfers don't flood the log file.
    static func apply(_ enabled: Bool) {
        TerminalDebugLog.enable(enabled ? .standard : [])
        AppLog.writesVerbose = enabled
    }
}
