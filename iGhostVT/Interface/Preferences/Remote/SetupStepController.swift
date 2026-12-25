//
//  SetupStepController.swift
//  iGhostVT
//

import UIKit

/// One page in the way of the system's setup steps: a symbol, a title and an explanation centered in the height that
/// is left, what the step needs under them, and the main button at the bottom.
///
/// The page is the header of an empty table, because a table view controller makes room for the keyboard itself.
class SetupStepController: UITableViewController {
    struct Step {
        let symbol: String
        /// The accent color when nil.
        var tint: UIColor?
        let title: String
        let message: String
        var content: UIView?
        var button: (title: String, action: () -> Void)?
    }

    private var page: SetupStepView?

    init() {
        super.init(style: .plain)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.separatorStyle = .none
        tableView.alwaysBounceVertical = false
        tableView.keyboardDismissMode = .none
    }

    /// Puts `step` in the place of the one on screen. Cancel is there until the step has come to its end.
    func show(_ step: Step, canCancel: Bool) {
        let cancel = UIAction(title: String(localized: "Cancel")) { [weak self] _ in self?.close() }
        navigationItem.leftBarButtonItem = canCancel ? AccentBarButtonItem(primaryAction: cancel) : nil
        page = SetupStepView(step: step)
        guard view.window != nil else { return view.setNeedsLayout() }
        UIView.transition(with: tableView, duration: 0.25, options: .transitionCrossDissolve) {
            self.fitPage()
        }
    }

    func showPaired(deviceName: String, message: String) {
        show(
            Step(
                symbol: "checkmark.circle.fill",
                tint: .systemGreen,
                title: String.localizedStringWithFormat(
                    NSLocalizedString("Paired with “%@”", comment: "%@ is the device that just paired"),
                    deviceName
                ),
                message: message,
                button: (String(localized: "Done"), { [weak self] in self?.close() })
            ),
            canCancel: false
        )
    }

    func close() {
        presentingViewController?.dismiss(animated: true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        fitPage()
    }

    override func scrollViewDidChangeAdjustedContentInset(_: UIScrollView) {
        fitPage()
    }

    /// As tall as what the bars and the keyboard leave, or taller when the step does not fit in that.
    private func fitPage() {
        guard let page, tableView.bounds.width > 0 else { return }
        let inset = tableView.adjustedContentInset
        let width = tableView.bounds.width
        let needed = page.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let size = CGSize(width: width, height: max(needed, tableView.bounds.height - inset.top - inset.bottom))
        guard page.frame.size != size || tableView.tableHeaderView !== page else { return }
        page.frame = CGRect(origin: .zero, size: size)
        page.layoutIfNeeded()
        // The table reads a header's height only as it is set.
        tableView.tableHeaderView = page
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        0
    }
}

private final class SetupStepView: UIView {
    /// A setup step stays a column on a wide sheet, as the system's does.
    private static let columnWidth: CGFloat = 480

    init(step: SetupStepController.Step) {
        super.init(frame: .zero)
        let icon = UIImageView(image: UIImage(
            systemName: step.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 64)
        ))
        icon.tintColor = step.tint
        icon.contentMode = .center
        icon.heightAnchor.constraint(equalToConstant: 76).isActive = true
        let title = StyledLabel(.heroTitle)
        title.text = step.title
        title.accessibilityTraits = .header
        let message = StyledLabel(.body, color: .secondaryLabel)
        message.text = step.message
        for label in [title, message] {
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        let column = UIStackView(arrangedSubviews: [icon, title, message])
        column.axis = .vertical
        column.spacing = DS.Padding.l
        if let content = step.content {
            column.addArrangedSubview(content)
            column.setCustomSpacing(2 * DS.Padding.l, after: message)
        }

        let center = UILayoutGuide()
        addLayoutGuide(center)
        let top = column.topAnchor.constraint(greaterThanOrEqualTo: center.topAnchor, constant: DS.Padding.xl)
        top.priority = .required - 1
        var constraints = place(column) + [
            top,
            column.centerYAnchor.constraint(equalTo: center.centerYAnchor),
            center.topAnchor.constraint(equalTo: topAnchor),
        ]
        if let (title, action) = step.button {
            let button = makeButton(title, action: action)
            constraints += place(button) + [
                center.bottomAnchor.constraint(equalTo: button.topAnchor, constant: -DS.Padding.s),
                button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DS.Padding.l),
            ]
        } else {
            constraints.append(center.bottomAnchor.constraint(equalTo: bottomAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Centered, as wide as the page less its margins, up to the width of a column.
    private func place(_ view: UIView) -> [NSLayoutConstraint] {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let area = safeAreaLayoutGuide
        let fill = view.widthAnchor.constraint(equalTo: area.widthAnchor, constant: -2 * DS.Padding.xl)
        fill.priority = .defaultHigh
        return [
            fill,
            view.widthAnchor.constraint(lessThanOrEqualToConstant: Self.columnWidth - 2 * DS.Padding.xl),
            view.centerXAnchor.constraint(equalTo: area.centerXAnchor),
        ]
    }

    private func makeButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        configuration.buttonSize = .large
        configuration.cornerStyle = .capsule
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = DS.font(.controlEmphasis)
            return attributes
        }
        return TextSizedButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    }
}
