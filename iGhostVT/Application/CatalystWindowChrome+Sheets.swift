//
//  CatalystWindowChrome+Sheets.swift
//  iGhostVT
//

import Foundation

#if targetEnvironment(macCatalyst)
    extension CatalystWindowChrome {
        /// A small page over a window, such as the lists of devices in Settings, is a sheet, and AppKit lets no app quit
        /// under one, nor the Mac shut down. `SystemAlert` sees to its own.
        @MainActor
        static func letAppQuitUnderPages() {
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSWindowWillBeginSheetNotification"),
                object: nil,
                queue: nil,
            ) { notification in
                nonisolated(unsafe) let below = notification.object as? NSObject
                MainActor.assumeIsolated {
                    let windows = nsApplication?.value(forKey: "windows") as? [NSObject] ?? []
                    // Panels are AppKit's own, to open or save a file.
                    guard let below, let panel = NSClassFromString("NSPanel") else { return }
                    for sheet in windows where sheet.value(forKey: "sheetParent") as? NSObject === below {
                        if !sheet.isKind(of: panel) {
                            sheet.setValue(false, forKey: "preventsApplicationTerminationWhenModal")
                        }
                    }
                }
            }
        }
    }
#endif
