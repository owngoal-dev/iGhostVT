//
//  iGhostVTWidgetsBundle.swift
//  iGhostVTWidgets
//

import SwiftUI
import WidgetKit

/// Deploys to iOS 15.0 with `-weak_framework ActivityKit` so jailbreak installs on iOS 15 do not die in dyld.
@main
struct iGhostVTWidgetsBundle: WidgetBundle {
    var body: some Widget {
        if #available(iOS 16.2, *) {
            TerminalSessionActivityWidget()
        }
    }
}
