//
//  RenameDevicePopover.swift
//  iGhostVT
//

import AppKit

/// A paired device's name on this Mac; empty goes back to the name the device gives itself.
final class RenameDevicePopover: PopoverPage {
    private let host: PairedRemoteHost
    private var nickname: String
    private lazy var field = LiteralTextField(placeholder: host.name, width: 185)

    init(_ host: PairedRemoteHost) {
        self.host = host
        nickname = host.nickname ?? ""
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        field.stringValue = nickname
        field.onChange = { [weak self] in self?.nickname = $0 }
        field.onSubmit = { [weak self] in self?.close() }
        let note = SettingsNote("Leave this empty to use the name set on the device.")
        note.preferredMaxLayoutWidth = 185
        let done = SettingsButton.push("Done") { [weak self] in self?.close() }
        let bar = NSStackView()
        bar.setViews([done], in: .trailing)
        let page = NSStackView(views: [field, note, bar])
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = DS.Padding.s
        let margin = DS.Padding.m
        page.edgeInsets = NSEdgeInsets(top: margin, left: margin, bottom: margin, right: margin)
        for view in [note, bar] {
            view.widthAnchor.constraint(equalToConstant: 185).isActive = true
        }
        view = page
        preferredContentSize = page.fittingSize
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
    }

    /// Escape leaves the name as it was.
    override func cancelOperation(_ sender: Any?) {
        nickname = host.nickname ?? ""
        super.cancelOperation(sender)
    }

    /// However else it closes: Done, Return, or a click outside.
    override func popoverDidClose(_ notification: Notification) {
        super.popoverDidClose(notification)
        if nickname != (host.nickname ?? "") {
            PairedRemoteHostStore.setNickname(nickname, forHostID: host.id)
        }
    }
}
