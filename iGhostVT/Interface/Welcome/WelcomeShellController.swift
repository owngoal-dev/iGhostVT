//
//  WelcomeShellController.swift
//  iGhostVT
//

import UIKit

/// The second page, on a device with shells of its own: which one new terminals start with.
final class WelcomeShellController: WelcomePageController {
    private let shells: WelcomeShells
    private let message = StyledLabel(.body, color: .secondaryLabel)
    /// Holds its place while the helper has yet to answer. Nothing is below it.
    private let slot = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var rows: [String: WelcomeCardRow] = [:]

    init(shells: WelcomeShells, onProceed: @escaping () -> Void) {
        self.shells = shells
        super.init(button: String(localized: "Next"), onProceed: onProceed)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        message.text = String(localized: """
        New terminals on this device start with it. You can change it later in Settings, under Advanced.
        """)
        addHeading(String(localized: "Choose a Shell"), message: message)
        column.addArrangedSubview(slot)
        slot.addSubview(spinner)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            slot.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            spinner.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            spinner.topAnchor.constraint(equalTo: slot.topAnchor, constant: 50),
        ])
        show(shells.answer)
        shells.onAnswer = { [weak self] in
            guard let self else { return }
            show(shells.answer)
        }
    }

    private func show(_ answer: WelcomeShells.Answer?) {
        switch answer {
        case nil: spinner.startAnimating()
        case let .shells(choices): fill(with: list(choices))
        case .unknown: showUnknown()
        }
    }

    /// In place of the message, which is about the choice that is missing here.
    private func showUnknown() {
        message.text = String(localized: """
        The shells on this device could not be read. You can choose one later in Settings, under Advanced.
        """)
        guard spinner.isAnimating else { return }
        spinner.stopAnimating()
        message.alpha = 0
        DS.animate(.smooth) { self.message.alpha = 1 }
    }

    private func fill(with content: UIView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: slot.topAnchor),
            content.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            content.bottomAnchor.constraint(lessThanOrEqualTo: slot.bottomAnchor),
        ])
        guard spinner.isAnimating else { return }
        view.layoutIfNeeded()
        content.alpha = 0
        DS.animate(.smooth) {
            self.spinner.alpha = 0
            content.alpha = 1
        } completion: { [spinner] in
            spinner.stopAnimating()
        }
    }

    private func list(_ choices: ShellChoices) -> UIView {
        for path in choices.paths {
            var details = [path]
            if ShellChoices.isBasic(path) {
                details.append(String(localized: "A basic shell. Its prompt may show codes such as \\h:\\w."))
            }
            rows[path] = WelcomeCardRow(title: ShellChoices.name(of: path), details: details, mark: "checkmark") { [weak self] in
                self?.choose(path)
            }
        }
        choose(shells.selection ?? choices.suggested)
        let list = UIStackView(arrangedSubviews: [WelcomeCardView(choices.paths.compactMap { rows[$0] })])
        list.axis = .vertical
        list.spacing = DS.Padding.m
        if choices.hasOnlyBasicShells {
            let note = StyledLabel(.detail, color: .secondaryLabel)
            note.text = String(localized: "zsh and bash are easier to work in. You can install either with your package manager.")
            note.numberOfLines = 0
            list.addArrangedSubview(note)
        }
        return list
    }

    private func choose(_ path: String) {
        shells.selection = path
        for (other, row) in rows {
            row.isSelected = other == path
        }
    }
}
