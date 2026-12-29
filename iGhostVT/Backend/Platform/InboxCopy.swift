//
//  InboxCopy.swift
//  iGhostVT
//

import Foundation

extension FileManager {
    /// iOS hands over a file shared with the app as a copy in `Documents/Inbox`, which is the app's to delete. A file
    /// opened where it is stays there, and on a Mac a folder of that name is the user's own.
    func removeInboxCopy(_ url: URL) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
            guard url.path.contains("/Documents/Inbox/") else { return }
            try? removeItem(at: url)
        #endif
    }
}
