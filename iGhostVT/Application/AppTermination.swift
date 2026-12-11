//
//  AppTermination.swift
//  iGhostVT
//

import UIKit

/// Terminates cleanly via AppKit on Catalyst (running `applicationWillTerminate`),
/// or suspends to the home screen before `exit` on iOS so it doesn't look like a crash.
enum AppTermination {
    private static let suspendAnimation: TimeInterval = 1

    @MainActor
    static func terminate() {
        #if targetEnvironment(macCatalyst)
            if let app = CatalystWindowChrome.nsApplication {
                _ = app.perform(NSSelectorFromString("terminate:"), with: nil)
                return
            }
        #endif
        let application = UIApplication.shared
        // Background task prevents iOS from freezing the process before exit runs.
        let task = application.beginBackgroundTask()
        // Private UIApplication `suspend` selector borrowed from NSXPCConnection.
        application.perform(#selector(NSXPCConnection.suspend))
        DispatchQueue.main.asyncAfter(deadline: .now() + suspendAnimation) {
            application.endBackgroundTask(task)
            exit(EXIT_SUCCESS)
        }
    }
}
