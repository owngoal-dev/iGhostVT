//
//  LogViewerController.swift
//  iGhostVT
//

import Combine
import UIKit

/// The app's journal or the helper's log, the newest entry at the bottom.
final class LogViewerController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let model = LogViewerModel()
    private var subscription: AnyCancellable?
    private var entries: [LogEntry] = []
    /// The read whose end the list was last scrolled to.
    private var shownRead: Date?

    private let header = UIStackView()
    private let fileLabel = StyledLabel(.caption, color: .secondaryLabel)
    private let countLabel = StyledLabel(.caption, color: .secondaryLabel.withAlphaComponent(0.7))
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyView = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let emptyIcon = UIImageView()
    private let emptyLabel = StyledLabel(.body, color: .secondaryLabel)
    private let locationLabel = StyledLabel(.codeCaption, color: .secondaryLabel.withAlphaComponent(0.7))
    private let optionsItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: nil)

    init() {
        super.init(nibName: nil, bundle: nil)
        navigationItem.title = String(localized: "Logs")
        navigationItem.largeTitleDisplayMode = .never
        optionsItem.accessibilityLabel = String(localized: "Log Options")
        navigationItem.rightBarButtonItem = optionsItem
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(LogEntryCell.self, forCellReuseIdentifier: LogEntryCell.identifier)
        tableView.estimatedRowHeight = 60
        tableView.allowsSelection = false
        tableView.alpha = 0
        addHeader()
        addEmptyView()
        // Published values change after this is sent, and a read changes several of them.
        subscription = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
        model.loadOnce()
        refresh()
    }

    /// Above the list, not in it: the list is as long as its entries and jumps to its end.
    private func addHeader() {
        let icon = UIImageView(image: UIImage(systemName: "doc.text"))
        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        fileLabel.lineBreakMode = .byTruncatingMiddle
        let texts = UIStackView(arrangedSubviews: [fileLabel, countLabel])
        texts.axis = .vertical
        texts.spacing = DS.Padding.xs
        header.addArrangedSubview(icon)
        header.addArrangedSubview(texts)
        header.alignment = .firstBaseline
        header.spacing = DS.Padding.s
        header.backgroundColor = .secondarySystemGroupedBackground
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: DS.Padding.s,
            leading: DS.Padding.l,
            bottom: DS.Padding.s,
            trailing: DS.Padding.l
        )
        header.isAccessibilityElement = true
        header.accessibilityTraits = .staticText
        let line = UIView()
        line.backgroundColor = .separator
        for view in [header, tableView, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: safeArea.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1 / traitCollection.displayScale),
            tableView.topAnchor.constraint(equalTo: header.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func addEmptyView() {
        emptyIcon.tintColor = .secondaryLabel
        emptyIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: DS.font(.heroSymbol))
        for label in [emptyLabel, locationLabel] {
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        for view in [spinner, emptyIcon, emptyLabel, locationLabel] {
            emptyView.addArrangedSubview(view)
        }
        emptyView.axis = .vertical
        emptyView.alignment = .center
        emptyView.spacing = DS.Padding.m
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyView)
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            emptyView.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor),
            emptyView.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: DS.Padding.xl),
            emptyView.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor, constant: -DS.Padding.xl),
        ])
    }

    private func refresh() {
        optionsItem.menu = menu()
        let visible = model.visibleEntries
        let wasEmpty = entries.isEmpty
        if visible != entries {
            entries = visible
            tableView.reloadData()
        }
        header.isHidden = visible.isEmpty
        tableView.isHidden = visible.isEmpty
        emptyView.isHidden = !visible.isEmpty
        guard !visible.isEmpty else {
            showEmptyState()
            return
        }
        fileLabel.text = model.fileName
        countLabel.text = String.localizedStringWithFormat(
            NSLocalizedString("%lld entries", comment: "A log entry count"),
            visible.count
        )
        header.accessibilityLabel = [model.fileName, countLabel.text ?? ""].joined(separator: ", ")
        // A filter leaves the list where it is; a new read, or a list that was not on screen, starts at its end.
        if wasEmpty || shownRead != model.document.readAt {
            shownRead = model.document.readAt
            showEnd()
        }
    }

    private func showEmptyState() {
        tableView.alpha = 0
        let isLoading = model.isLoading
        if isLoading {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        emptyIcon.isHidden = isLoading
        emptyLabel.isHidden = isLoading
        locationLabel.isHidden = isLoading
        emptyIcon.image = UIImage(systemName: model.document.unreadable ? "doc.text.magnifyingglass" : "doc.text")
        emptyLabel.text = model.document.unreadable
            ? String(localized: "Unable to read the log file. Refresh to try again.")
            : String(localized: "No log entries. Refresh to check again.")
        locationLabel.text = model.document.location
    }

    /// Rows are measured as they come on screen, so the end is only right once the rows there have been laid out.
    /// The first time, the list is shown after that.
    private func showEnd() {
        let last = IndexPath(row: entries.count - 1, section: 0)
        for _ in 0 ..< 2 {
            view.layoutIfNeeded()
            tableView.scrollToRow(at: last, at: .bottom, animated: false)
        }
        if tableView.alpha == 0 {
            DS.animate(.smooth) { self.tableView.alpha = 1 }
        }
    }

    // MARK: - Options

    private func menu() -> UIMenu {
        var filters: [UIMenuElement] = []
        if model.source == .app {
            let older = model.olderLaunches
            if !older.isEmpty {
                filters.append(UIMenu(
                    title: String(localized: "Launch"),
                    image: UIImage(systemName: "clock"),
                    children: [launchChoice(String(localized: "Current Launch"), url: nil)]
                        + older.map { launchChoice(model.title(of: $0), url: $0.url) }
                ))
            }
            // The helper's lines carry no level.
            filters.append(UIMenu(
                title: String(localized: "Level"),
                image: UIImage(systemName: "slider.horizontal.3"),
                children: LogEntry.Level.allCases.map { level in
                    UIAction(title: level.title, state: model.levels.contains(level) ? .on : .off) { [model] _ in
                        model.toggle(level)
                    }
                }
            ))
        }
        if !model.document.categories.isEmpty {
            filters.append(categoryMenu())
        }
        var groups: [[UIMenuElement]] = [filters, [
            UIAction(
                title: String(localized: "Refresh"),
                image: UIImage(systemName: "arrow.clockwise")
            ) { [model] _ in model.reload() },
            UIAction(
                title: String(localized: "Share"),
                image: UIImage(systemName: "square.and.arrow.up")
            ) { [weak self] _ in self?.share() },
        ]]
        // Ghost Remote has no helper, and no log of one to read.
        if !AppEdition.isRemoteOnly {
            groups.insert([
                sourceChoice(String(localized: "App"), symbol: "app", source: .app),
                sourceChoice(String(localized: "Terminal Helper"), symbol: "terminal", source: .daemon),
            ], at: 0)
        }
        if model.source == .app, !model.olderLaunches.isEmpty {
            groups.append([UIAction(
                title: String(localized: "Delete Older Logs"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [model] _ in model.deleteOlderLaunches() }])
        }
        return UIMenu(children: groups.filter { !$0.isEmpty }.map { UIMenu(options: .displayInline, children: $0) })
    }

    private func sourceChoice(_ title: String, symbol: String, source: LogSource) -> UIAction {
        UIAction(
            title: title,
            image: UIImage(systemName: symbol),
            state: model.source == source ? .on : .off
        ) { [model] _ in model.source = source }
    }

    private func launchChoice(_ title: String, url: URL?) -> UIAction {
        UIAction(title: title, state: model.launch == url ? .on : .off) { [model] _ in model.launch = url }
    }

    private func categoryMenu() -> UIMenu {
        let all = UIAction(
            title: String(localized: "All Categories"),
            state: model.categories.isEmpty ? .on : .off
        ) { [model] _ in model.categories = [] }
        let each = model.document.categories.map { category in
            UIAction(title: category, state: model.categories.contains(category) ? .on : .off) { [model] _ in
                model.toggle(category)
            }
        }
        return UIMenu(
            title: String(localized: "Category"),
            image: UIImage(systemName: "tag"),
            children: [all, UIMenu(options: .displayInline, children: each)]
        )
    }

    private func share() {
        guard let url = LogReader.exportFile(model.source, launch: model.launch) else { return }
        ShareSheet.present(url, in: view.window)
    }

    // MARK: - Rows

    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        entries.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: LogEntryCell.identifier, for: indexPath)
        (cell as? LogEntryCell)?.show(entries[indexPath.row])
        return cell
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        let entry = entries[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = entry.text
                },
                UIAction(title: String(localized: "Copy Message"), image: UIImage(systemName: "text.quote")) { _ in
                    UIPasteboard.general.string = entry.message
                },
            ])
        }
    }
}

private final class LogEntryCell: UITableViewCell {
    static let identifier = "entry"

    private let messageLabel = StyledLabel(.code)
    private let detailsLabel = StyledLabel(.codeCaption)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        messageLabel.numberOfLines = 0
        detailsLabel.numberOfLines = 0
        let texts = UIStackView(arrangedSubviews: [messageLabel, detailsLabel])
        texts.axis = .vertical
        texts.spacing = DS.Padding.xs
        texts.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(texts)
        let margins = contentView.layoutMarginsGuide
        let bottom = texts.bottomAnchor.constraint(
            equalTo: contentView.bottomAnchor,
            constant: -(DS.Padding.xs + SettingsCell.verticalMargin)
        )
        bottom.priority = .required - 1
        NSLayoutConstraint.activate([
            texts.topAnchor.constraint(
                equalTo: contentView.topAnchor,
                constant: DS.Padding.xs + SettingsCell.verticalMargin
            ),
            texts.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            texts.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ entry: LogEntry) {
        let tint: UIColor? = switch entry.level {
        case .verbose, .info: nil
        case .warning: .systemOrange
        case .error, .critical: .systemRed
        }
        let details = [entry.timestamp, entry.category, entry.level == .info ? "" : entry.level.title]
            .filter { !$0.isEmpty }
        messageLabel.text = entry.message
        messageLabel.textColor = tint ?? (entry.level == .verbose ? .secondaryLabel : .label)
        detailsLabel.text = details.joined(separator: " · ")
        detailsLabel.textColor = tint?.withAlphaComponent(0.8) ?? .secondaryLabel.withAlphaComponent(0.7)
        backgroundColor = tint?.withAlphaComponent(0.06) ?? .clear
        accessibilityLabel = ([entry.message] + details).joined(separator: ", ")
    }
}
