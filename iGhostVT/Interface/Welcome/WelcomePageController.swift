//
//  WelcomePageController.swift
//  iGhostVT
//

import UIKit

/// A page of the welcome: a column that scrolls when it has to, and under it a bar with the page's one button, which
/// Return on a keyboard presses too.
class WelcomePageController: UIViewController {
    private static let columnWidth: CGFloat = 480

    let column = UIStackView()
    private let scrollView = UIScrollView()
    private let bar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let buttonTitle: String
    private let onProceed: () -> Void

    init(button title: String, onProceed: @escaping () -> Void) {
        buttonTitle = title
        self.onProceed = onProceed
        super.init(nibName: nil, bundle: nil)
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.backButtonDisplayMode = .minimal
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        column.axis = .vertical
        column.spacing = DS.Padding.l
        scrollView.addSubview(column)
        view.addSubview(scrollView)
        view.addSubview(bar)
        let content = scrollView.contentLayoutGuide
        NSLayoutConstraint.activate(
            center(column) + [
                content.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
                column.topAnchor.constraint(equalTo: content.topAnchor, constant: DS.Padding.s),
                column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -DS.Padding.xl),
            ]
        )
        pin(scrollView, to: view, [.top, .leading, .bottom, .trailing])
        pin(bar, to: view, [.leading, .bottom, .trailing])
        makeBar()
    }

    private func makeBar() {
        let rule = UIView()
        rule.backgroundColor = .separator
        let button = TextSizedButton.proceed(buttonTitle) { [weak self] in self?.onProceed() }
        bar.contentView.addSubview(rule)
        bar.contentView.addSubview(button)
        pin(rule, to: bar.contentView, [.top, .leading, .trailing])
        NSLayoutConstraint.activate(
            center(button) + [
                rule.heightAnchor.constraint(equalToConstant: 0.5),
                button.topAnchor.constraint(equalTo: bar.contentView.topAnchor, constant: DS.Padding.m),
                button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -DS.Padding.l),
            ]
        )
    }

    /// As wide as the page less its margins, up to the width of a column.
    private func center(_ view: UIView) -> [NSLayoutConstraint] {
        view.translatesAutoresizingMaskIntoConstraints = false
        let safeArea = self.view.safeAreaLayoutGuide
        // Text would rather be on one line than give way to this, so what it may not exceed is set apart.
        let fill = view.widthAnchor.constraint(equalToConstant: Self.columnWidth)
        fill.priority = .defaultHigh
        return [
            fill,
            view.widthAnchor.constraint(lessThanOrEqualToConstant: Self.columnWidth),
            view.widthAnchor.constraint(lessThanOrEqualTo: safeArea.widthAnchor, constant: -2 * DS.Padding.xl),
            view.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
        ]
    }

    private func pin(_ view: UIView, to other: UIView, _ edges: [NSLayoutConstraint.Attribute]) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate(edges.map {
            NSLayoutConstraint(item: view, attribute: $0, relatedBy: .equal, toItem: other, attribute: $0, multiplier: 1, constant: 0)
        })
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let covered = bar.frame.height - view.safeAreaInsets.bottom
        guard scrollView.contentInset.bottom != covered else { return }
        scrollView.contentInset.bottom = covered
        scrollView.verticalScrollIndicatorInsets.bottom = covered
    }

    // MARK: - Heading

    func addHeading(_ title: String, message: String? = nil) {
        let heading = StyledLabel(.heroTitle)
        heading.text = title
        heading.numberOfLines = 0
        heading.accessibilityTraits.insert(.header)
        column.addArrangedSubview(heading)
        guard let message else {
            return column.setCustomSpacing(DS.Padding.xl, after: heading)
        }
        column.setCustomSpacing(DS.Padding.s, after: heading)
        let text = StyledLabel(.body, color: .secondaryLabel)
        text.text = message
        text.numberOfLines = 0
        column.addArrangedSubview(text)
        column.setCustomSpacing(DS.Padding.xl, after: text)
    }

    // MARK: - Keyboard

    override var canBecomeFirstResponder: Bool {
        true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    /// Not a key command: one that is held repeats, and would go through every page.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let isReturn = presses.contains {
            guard let key = $0.key, key.modifierFlags.isDisjoint(with: [.command, .control, .alternate, .shift]) else { return false }
            return key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter
        }
        guard isReturn else { return UIApplication.shared.pressesBegan(presses, with: event) }
        onProceed()
    }
}
