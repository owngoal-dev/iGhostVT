//
//  LicensesController.swift
//  iGhostVT
//

import UIKit

final class LicensesController: SettingsPageController {
    private lazy var rows = LicenseCatalog.entries.map { entry in
        let cell = link(verbatim: entry.name) { LicenseTextController(entry: entry) }
        cell.detail = entry.licenseName
        cell.detailLabel.role = .body
        cell.texts.spacing = DS.Padding.xs
        return cell
    }

    init() {
        super.init(title: String(localized: "Licenses"))
    }

    override func makeSections() -> [Section] {
        guard rows.isEmpty else { return [Section(id: "licenses", cells: rows)] }
        let empty = SettingsCell("No license information is available.")
        empty.titleLabel.role = .detail
        empty.titleLabel.textColor = .secondaryLabel
        return [Section(id: "licenses", cells: [empty])]
    }

    /// The one section has no header or footer: as much room above and below it as at its sides.
    override func tableView(_: UITableView, heightForHeaderInSection _: Int) -> CGFloat {
        sideMargin
    }

    override func tableView(_: UITableView, heightForFooterInSection _: Int) -> CGFloat {
        sideMargin
    }

    /// The table's margins include the safe area, which a phone on its side has there too.
    private var sideMargin: CGFloat {
        tableView.layoutMargins.left - tableView.safeAreaInsets.left
    }
}

/// A license in full. One text view, so a long one is laid out as it is scrolled to.
private final class LicenseTextController: UIViewController {
    private let entry: LicenseEntry
    private let textView = UITextView()

    init(entry: LicenseEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        navigationItem.title = entry.name
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        textView.isEditable = false
        textView.backgroundColor = .systemGroupedBackground
        textView.alwaysBounceVertical = true
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = UIEdgeInsets(
            top: DS.Padding.l,
            left: DS.Padding.l,
            bottom: DS.Padding.l,
            right: DS.Padding.l
        )
        view = textView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        showText()
    }

    /// A text view only makes room above and below itself.
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        textView.textContainerInset.left = DS.Padding.l + view.safeAreaInsets.left
        textView.textContainerInset.right = DS.Padding.l + view.safeAreaInsets.right
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if let previous, previous.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            showText()
        }
    }

    private func showText() {
        let text = NSMutableAttributedString()
        func append(_ string: String, _ role: DS.TextRole, color: UIColor, gapAfter: CGFloat, link: URL? = nil) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = gapAfter
            var attributes: [NSAttributedString.Key: Any] = [
                .font: DS.font(role),
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]
            attributes[.link] = link
            text.append(NSAttributedString(string: string + "\n", attributes: attributes))
        }
        append(entry.name, .title, color: .label, gapAfter: DS.Padding.xs)
        append(
            entry.summary,
            .detail,
            color: .secondaryLabel,
            gapAfter: entry.homepage == nil ? DS.Padding.l : DS.Padding.xs
        )
        if let homepage = entry.homepage {
            append(homepage.absoluteString, .detail, color: .label, gapAfter: DS.Padding.l, link: homepage)
        }
        append(entry.text, .code, color: .label, gapAfter: 0)
        textView.attributedText = text
    }
}
