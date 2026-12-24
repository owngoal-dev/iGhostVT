//
//  FindDockView.swift
//  iGhostVT
//

import Combine
import UIKit

/// Find in the active tab: close, the search field with its recent searches and count, and the steps between matches.
/// One stays in the window for good; the root controller places it and shows it while the search is presented.
final class FindDockView: UIView {
    static let height: CGFloat = 44
    private static let stepSide: CGFloat = 40

    var search: TerminalSearch? {
        didSet {
            guard search !== oldValue else { return }
            field.search = search
            observe()
        }
    }

    private let field = FindTextField()
    private let count = FindCountLabel()
    private let history = FindHistoryButton()
    private let older = UIButton(type: .system)
    private let newer = UIButton(type: .system)
    private var observations: Set<AnyCancellable> = []

    init() {
        super.init(frame: .zero)
        let close = BarButton(symbol: "xmark", label: String(localized: "Close"), side: Self.height)
        close.addAction(UIAction { [weak self] _ in self?.search?.dismiss() }, for: .primaryActionTriggered)

        let input = GlassView(shape: .capsule)
        input.contentView.addSubview(
            UIStackView(arrangedSubviews: [history, field, count]),
            insets: NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: DS.Padding.s),
        )

        older.accessibilityLabel = String(localized: "Find Next")
        older.addAction(UIAction { [weak self] _ in self?.search?.navigate(.older) }, for: .primaryActionTriggered)
        newer.accessibilityLabel = String(localized: "Find Previous")
        newer.addAction(UIAction { [weak self] _ in self?.search?.navigate(.newer) }, for: .primaryActionTriggered)
        for step in [older, newer] {
            step.tintColor = .label
            step.widthAnchor.constraint(equalToConstant: Self.stepSide).isActive = true
        }
        let steps = GlassView(shape: .capsule)
        steps.contentView.addSubview(
            UIStackView(arrangedSubviews: [older, newer]),
            insets: NSDirectionalEdgeInsets(top: 0, leading: DS.Padding.xs, bottom: 0, trailing: DS.Padding.xs),
        )

        let row = UIStackView(arrangedSubviews: [close, input, steps])
        row.spacing = DS.Padding.s
        let group = GlassGroupView(spacing: DS.Padding.s)
        group.contentView.addSubview(row, insets: .zero)
        addSubview(group, insets: .zero)
        history.menu = recentSearches()
        history.showsMenuAsPrimaryAction = true
        scaleSymbols()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        takeFocusIfAsked()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            scaleSymbols()
        }
    }

    private func scaleSymbols() {
        let symbols = UIImage.SymbolConfiguration(font: DS.font(.label))
        older.setImage(UIImage(systemName: "chevron.up", withConfiguration: symbols), for: .normal)
        newer.setImage(UIImage(systemName: "chevron.down", withConfiguration: symbols), for: .normal)
        history.scaleSymbols()
    }

    // MARK: - What the search reports

    /// Each value arrives before the search holds it, so only what was sent is read.
    private func observe() {
        observations = []
        guard let search else {
            field.show("")
            field.releaseFocus()
            return
        }
        search.$query
            .sink { [weak self] query in
                self?.field.show(query)
                self?.older.isEnabled = !query.isEmpty
                self?.newer.isEnabled = !query.isEmpty
            }
            .store(in: &observations)
        Publishers.CombineLatest3(search.$showsNoResults, search.$total, search.$selected)
            .sink { [weak self] showsNoResults, total, selected in
                self?.count.text = Self.countText(showsNoResults: showsNoResults, total: total, selected: selected)
            }
            .store(in: &observations)
        // The keyboard belongs to a search only once it asks: another tab's dock was still using it.
        field.releaseFocus()
        search.$focusRequest
            .sink { [weak self] _ in self?.takeFocusIfAsked() }
            .store(in: &observations)
        search.$isPresented
            .filter { !$0 }
            .sink { [weak self] _ in
                self?.field.dropComposition()
                self?.field.releaseFocus()
            }
            .store(in: &observations)
    }

    private func takeFocusIfAsked() {
        guard window != nil, let search, search.takeFieldFocusRequest() else { return }
        field.takeFocus()
    }

    /// `selected` counts from the newest match.
    private static func countText(showsNoResults: Bool, total: Int?, selected: Int?) -> String? {
        if showsNoResults {
            return String(localized: "No Results")
        }
        guard let total, total > 0 else { return nil }
        return selected.map { "\($0 + 1)/\(total)" } ?? "\(total)"
    }

    // MARK: - Recent searches

    /// Read as the menu opens, and left alone while it is open.
    private func recentSearches() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            MainActor.assumeIsolated {
                completion(self?.recentSearchRows() ?? [])
            }
        }])
    }

    private func recentSearchRows() -> [UIMenuElement] {
        let queries = FindHistory.shared.queries
        guard !queries.isEmpty else {
            return [UIAction(title: String(localized: "No Recent Searches"), attributes: .disabled) { _ in }]
        }
        let rows = queries.map { query in
            UIAction(title: query) { [weak self] _ in self?.search?.search(for: query) }
        }
        let clear = UIAction(
            title: String(localized: "Clear Recent Searches"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive,
        ) { _ in FindHistory.shared.removeAll() }
        return [
            UIMenu(title: String(localized: "Recent Searches"), options: .displayInline, children: rows),
            clear,
        ]
    }
}

/// “3/12” in digits of one width, hidden while there is nothing to say.
private final class FindCountLabel: StyledLabel {
    init() {
        super.init(.caption, color: .secondaryLabel)
        textAlignment = .center
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        isHidden = true
    }

    override var text: String? {
        didSet { isHidden = text == nil }
    }

    override var font: UIFont! {
        get { super.font }
        set { super.font = .monospacedDigitSystemFont(ofSize: newValue.pointSize, weight: .regular) }
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + DS.Padding.xs * 2, height: size.height)
    }
}

/// The magnifier with a small chevron: the whole height of the dock opens the menu.
private final class FindHistoryButton: UIButton {
    private let magnifier = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.down"))
    private let glyphs: UIStackView

    init() {
        glyphs = UIStackView(arrangedSubviews: [magnifier, chevron])
        super.init(frame: .zero)
        magnifier.tintColor = .label
        chevron.tintColor = .secondaryLabel
        glyphs.alignment = .center
        glyphs.spacing = 2
        glyphs.isUserInteractionEnabled = false
        addSubview(
            glyphs,
            insets: NSDirectionalEdgeInsets(top: 0, leading: DS.Padding.m, bottom: 0, trailing: DS.Padding.s),
        )
        for view in [magnifier, chevron] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        accessibilityLabel = String(localized: "Recent Searches")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func scaleSymbols() {
        magnifier.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: DS.font(.label))
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: DS.font(.captionEmphasis), scale: .small)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }

    override var isHighlighted: Bool {
        didSet { glyphs.alpha = isHighlighted ? 0.3 : 1 }
    }
}
