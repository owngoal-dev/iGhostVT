//
//  KeyBarEditorContractStubs.swift
//  iGhostVT
//

import UIKit

// The least that lets everything calling these compile. ios-lists replaces this file with the real ones.

final class KeyBarEditorController: UITableViewController {
    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
