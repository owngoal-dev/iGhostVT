//
//  MCPServerSheet.swift
//  iGhostVT
//

import AppKit
import Combine

/// Where the MCP server is reached, and the apps let in.
final class MCPServerSheet: NSViewController {
    /// The pane's column is half the sheet; the address needs the room.
    private static let labelWidth: CGFloat = 85
    private static let widths: ClosedRange<CGFloat> = 323 ... 431

    private let model: MCPServerModel
    private let addresses = NSStackView()
    private var changes: Set<AnyCancellable> = []

    init(_ model: MCPServerModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let title = StyledLabel(.labelEmphasis)
        title.stringValue = String(localized: "MCP Server")
        title.alignment = .natural
        let clients = StyledLabel(.body)
        let forget = SettingsButton.push("Forget All") { [model] in model.forgetClients() }
        let done = SettingsButton.push("Done") { [weak self] in self?.dismiss(nil) }
        let bar = NSStackView()
        bar.setViews([forget], in: .leading)
        bar.setViews([done], in: .trailing)

        addresses.orientation = .vertical
        addresses.alignment = .leading
        addresses.spacing = DS.Padding.xs
        addresses.setHuggingPriority(.required, for: .vertical)
        show(model.addresses)
        // As wide as the address wants, within what a sheet on the settings window can be.
        let addressWidth = addresses.fittingSize.width + Self.labelWidth + DS.Padding.m + 2 * SettingsForm.margin
        let width = min(max(addressWidth, Self.widths.lowerBound), Self.widths.upperBound) - 2 * SettingsForm.margin
        view = SettingsForm([
            title,
            SettingsRow(
                "Address",
                labelWidth: Self.labelWidth,
                width: width,
                control: addresses,
                baseline: addresses.arrangedSubviews.first,
            ),
            SettingsRow("Authorized Apps", labelWidth: Self.labelWidth, width: width, control: clients, details: [
                SettingsNote("Forgotten apps must be approved again."),
            ]),
            bar,
        ], width: width)

        model.$status.sink { status in
            clients.stringValue = status.authorizedClients.formatted()
            forget.isEnabled = status.authorizedClients > 0
        }.store(in: &changes)
        model.$addresses.removeDuplicates().dropFirst().sink { [weak self] in self?.show($0) }.store(in: &changes)
    }

    override func cancelOperation(_: Any?) {
        dismiss(nil)
    }

    private func show(_ list: [String]) {
        // Reused in place: the row's label hangs on the first one's baseline.
        while addresses.arrangedSubviews.count > max(list.count, 1), let last = addresses.arrangedSubviews.last {
            last.removeFromSuperview()
        }
        while addresses.arrangedSubviews.count < max(list.count, 1) {
            addresses.addArrangedSubview(CopyableAddressLabel { [model] in model.copy($0) })
        }
        for (index, view) in addresses.arrangedSubviews.enumerated() {
            (view as? CopyableAddressLabel)?.stringValue = list.indices.contains(index) ? list[index] : ""
        }
    }
}

/// An address that copies itself when clicked, and can still be selected by hand.
private final class CopyableAddressLabel: StyledLabel {
    private let onCopy: (String) -> Void

    init(_ onCopy: @escaping (String) -> Void) {
        self.onCopy = onCopy
        super.init(.body)
        isSelectable = true
        lineBreakMode = .byTruncatingMiddle
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toolTip = String(localized: "Click to Copy")
        setAccessibilityRole(.button)
        setAccessibilityHelp(String(localized: "Copy Address"))
    }

    override func mouseDown(with event: NSEvent) {
        // Returns once the button is up again, whatever was selected on the way.
        super.mouseDown(with: event)
        if event.clickCount == 1, currentEditor()?.selectedRange.length ?? 0 == 0 {
            onCopy(stringValue)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onCopy(stringValue)
        return true
    }
}
