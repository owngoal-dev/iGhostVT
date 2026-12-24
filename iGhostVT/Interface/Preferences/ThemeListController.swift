//
//  ThemeListController.swift
//  iGhostVT
//

import Combine
import GhosttyTheme
import UIKit

/// The themes one slot can take: a shortlist and the current pick, everything after Show All or in a search.
final class ThemeListController: UITableViewController, UISearchResultsUpdating {
    private static let all = GhosttyThemeCatalog.allThemes
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    private let slot: ThemeSlot
    private var showsAll = false
    private var subscription: AnyCancellable?
    private lazy var rows = UITableViewDiffableDataSource<Int, GhosttyThemeDefinition>(
        tableView: tableView
    ) { [weak self] tableView, indexPath, theme in
        let cell = tableView.dequeueReusableCell(withIdentifier: ThemeCell.identifier, for: indexPath)
        (cell as? ThemeCell)?.show(theme, isChosen: theme.name == self?.chosenName)
        return cell
    }

    init(slot: ThemeSlot) {
        self.slot = slot
        super.init(style: .insetGrouped)
        navigationItem.title = slot.title
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var chosenName: String? {
        slot.selectedName(in: AppTheme.shared.selection)
    }

    private var searchText: String {
        navigationItem.searchController?.searchBar.text ?? ""
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(ThemeCell.self, forCellReuseIdentifier: ThemeCell.identifier)
        tableView.keyboardDismissMode = .onDrag
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        navigationItem.searchController = search
        // On screen as the page opens, scrolled away with the list after that.
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            showsAll.toggle()
            showButtonTitle()
            refresh(animated: true)
        })
        showButtonTitle()
        rows.defaultRowAnimation = .fade
        refresh(animated: false)
        subscription = AppTheme.shared.didChange.sink { [weak self] in self?.refresh(animated: true) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationItem.hidesSearchBarWhenScrolling = true
    }

    func updateSearchResults(for _: UISearchController) {
        refresh(animated: false)
    }

    private func showButtonTitle() {
        navigationItem.rightBarButtonItem?.title = showsAll
            ? String(localized: "Show Fewer")
            : String(localized: "Show All")
    }

    private var themes: [GhosttyThemeDefinition] {
        let searchText = searchText
        guard searchText.isEmpty else {
            return Self.all.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
        guard !showsAll else { return Self.all }
        return Self.all.filter { ThemeShortlist.names.contains($0.name) || $0.name == chosenName }
    }

    private func refresh(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, GhosttyThemeDefinition>()
        snapshot.appendSections([0])
        snapshot.appendItems(themes)
        rows.apply(snapshot, animatingDifferences: animated && view.window != nil)
        for case let cell as ThemeCell in tableView.visibleCells {
            cell.isChosen = cell.themeName == chosenName
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let theme = rows.itemIdentifier(for: indexPath) else { return }
        slot.select(theme.name, in: .shared)
    }
}

/// A theme's background with a prompt on it, its name, and its eight base colors.
private final class ThemeCell: UITableViewCell {
    static let identifier = "theme"

    private(set) var themeName = ""
    var isChosen = false {
        didSet {
            if isChosen != oldValue {
                setNeedsUpdateConfiguration()
            }
        }
    }

    private let swatch = UIView()
    private let prompt = UILabel()
    private let check = UIImageView(image: UIImage(
        systemName: "checkmark.circle.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
    ))
    private let nameLabel = StyledLabel(.body)
    private let strip = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        // The swatch and the strip say nothing the name does not.
        isAccessibilityElement = true

        for view in [swatch, strip] {
            view.layer.cornerRadius = DS.Radius.s
            view.layer.cornerCurve = .continuous
            view.clipsToBounds = true
        }
        // Drawn, not measured with the text around it: the sample stays at its size.
        prompt.text = "$_"
        prompt.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        swatch.addSubview(prompt)
        strip.distribution = .fillEqually
        for _ in 0 ..< 8 {
            strip.addArrangedSubview(UIView())
        }
        strip.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [swatch, nameLabel, strip])
        row.alignment = .center
        row.spacing = DS.Padding.m
        contentView.addSubview(row)
        contentView.addSubview(check)
        for view in [row, prompt, check] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        let margins = contentView.layoutMarginsGuide
        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -SettingsCell.verticalMargin)
        bottom.priority = .required - 1
        NSLayoutConstraint.activate([
            swatch.widthAnchor.constraint(equalToConstant: 34),
            swatch.heightAnchor.constraint(equalToConstant: 24),
            prompt.centerXAnchor.constraint(equalTo: swatch.centerXAnchor),
            prompt.centerYAnchor.constraint(equalTo: swatch.centerYAnchor),
            check.trailingAnchor.constraint(equalTo: swatch.trailingAnchor, constant: 5),
            check.topAnchor.constraint(equalTo: swatch.topAnchor, constant: -5),
            strip.widthAnchor.constraint(equalToConstant: 56),
            strip.heightAnchor.constraint(equalToConstant: 14),
            row.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: SettingsCell.verticalMargin),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ theme: GhosttyThemeDefinition, isChosen: Bool) {
        themeName = theme.name
        nameLabel.text = theme.name
        swatch.backgroundColor = UIColor(hex: theme.background)
        prompt.textColor = UIColor(hex: theme.foreground)
        // A missing color takes the text color, so every strip is as wide as the next.
        for (index, view) in strip.arrangedSubviews.enumerated() {
            view.backgroundColor = UIColor(hex: theme.palette[index] ?? theme.foreground)
        }
        self.isChosen = isChosen
        accessibilityLabel = theme.name
        setNeedsUpdateConfiguration()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsUpdateConfiguration()
    }

    /// Runs again whenever light and dark switch, which a layer's border color does not follow by itself.
    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        let outline = UIColor.label.withAlphaComponent(0.15).resolvedColor(with: state.traitCollection).cgColor
        strip.layer.borderWidth = 1
        strip.layer.borderColor = outline
        swatch.layer.borderWidth = isChosen ? 2 : 1
        swatch.layer.borderColor = isChosen ? tintColor.cgColor : outline
        check.isHidden = !isChosen
        check.preferredSymbolConfiguration = UIImage.SymbolConfiguration(paletteColors: [.white, tintColor])
        accessibilityTraits = isChosen ? [.button, .selected] : .button
    }
}
