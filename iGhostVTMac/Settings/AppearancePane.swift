//
//  AppearancePane.swift
//  iGhostVT
//

import AppKit
import Combine

final class AppearancePane: NSViewController {
    private var changes: Set<AnyCancellable> = []
    private var sizeValues: [StyledLabel] = []
    private var sizeValueWidths: [NSLayoutConstraint] = []

    override func loadView() {
        view = SettingsForm([
            SettingsRow("Appearance", control: appearanceMenu()),
            SettingsRow("Light Theme", control: ThemeMenu(slot: .light)),
            SettingsRow("Dark Theme", control: ThemeMenu(slot: .dark), details: [
                SettingsNote("Themes come from the Ghostty theme catalog and apply to every tab in every window."),
            ]),
            SettingsForm.separator(),
            fontRow(),
            sizeRow("Terminal", key: TerminalFontSize.key, in: TerminalFontSize.range, read: {
                TerminalFontSize.base
            }, format: TerminalFontSize.formatted),
            sizeRow("Interface", key: InterfaceTextSize.key, in: InterfaceTextSize.steps, read: {
                UserDefaults.standard.integer(forKey: InterfaceTextSize.key)
            }, format: Self.percent, details: [
                SettingsNote("""
                Every tab follows the terminal size. A tab you make bigger or \
                smaller keeps the difference until you choose Actual Size. The \
                interface size scales every label and control.
                """),
            ]),
        ])
        alignSizeValues()
        DS.textSizeDidChange.sink { [weak self] in self?.alignSizeValues() }.store(in: &changes)
    }

    private func appearanceMenu() -> NSView {
        let menu = SettingsPopUpButton(width: 154, label: String(localized: "Appearance")) {
            AppearancePreference.allCases.map { choice in
                ActionMenuItem(choice.title, isOn: choice == .current) {
                    UserDefaults.standard.set(choice.rawValue, forKey: AppearancePreference.key)
                }
            }
        }
        menu.value = AppearancePreference.current.title
        UserDefaults.observeChanges({ AppearancePreference.current }) { menu.value = $0.title }.store(in: &changes)
        return menu
    }

    /// The row is there while there is a font to choose.
    private func fontRow() -> NSView {
        let fonts = TerminalFonts.shared
        let menu = SettingsPopUpButton(width: 262, label: String(localized: "Font")) {
            let standard = ActionMenuItem(String(localized: "Default"), isOn: fonts.family == nil) { fonts.choose(nil) }
            return [standard] + fonts.fonts.map { font in
                ActionMenuItem(font.family, isOn: font.family == fonts.family) { fonts.choose(font.family) }
            }
        }
        let remove = SettingsButton.icon("trash", "Remove") { [weak self] in
            guard let font = fonts.chosen else { return }
            FontRemoval.confirm(font, in: self?.view.window)
        }
        let control = NSStackView(views: [menu, remove])
        control.spacing = DS.Padding.m
        let row = SettingsRow("Font", control: control, baseline: menu)
        let update = {
            menu.value = fonts.family ?? String(localized: "Default")
            remove.isHidden = !(fonts.chosen.map(fonts.isRemovable) ?? false)
            row.isHidden = fonts.fonts.isEmpty
        }
        update()
        fonts.didChange.sink(receiveValue: update).store(in: &changes)
        return row
    }

    private func sizeRow(
        _ title: String.LocalizationValue,
        key: String,
        in range: ClosedRange<Int>,
        read: @escaping @Sendable () -> Int,
        format: @escaping (Int) -> String,
        details: [NSView] = [],
    ) -> NSView {
        let value = StyledLabel(.body)
        value.alignment = .trailing
        let stepper = ClosureStepper { UserDefaults.standard.set($0, forKey: key) }
        stepper.minValue = Double(range.lowerBound)
        stepper.maxValue = Double(range.upperBound)
        stepper.increment = 1
        stepper.valueWraps = false
        stepper.setAccessibilityLabel(String(localized: title))
        let show: @MainActor (Int) -> Void = { size in
            value.stringValue = format(size)
            stepper.integerValue = size
            stepper.setAccessibilityValueDescription(format(size))
        }
        show(read())
        UserDefaults.observeChanges(read, onChange: show).store(in: &changes)
        let width = value.widthAnchor.constraint(equalToConstant: 0)
        width.isActive = true
        sizeValues.append(value)
        sizeValueWidths.append(width)
        let control = NSStackView(views: [value, stepper])
        control.spacing = DS.Padding.m
        return SettingsRow(title, control: control, baseline: value, details: details)
    }

    /// Both rows are as wide as the widest value either can show, so their steppers line up and stay put.
    private func alignSizeValues() {
        let body = DS.font(.body)
        let font = NSFont.monospacedDigitSystemFont(ofSize: body.pointSize, weight: .regular)
        let widest = [
            TerminalFontSize.formatted(TerminalFontSize.range.upperBound),
            TerminalFontSize.formatted(TerminalFontSize.range.lowerBound),
            Self.percent(InterfaceTextSize.steps.upperBound),
            Self.percent(InterfaceTextSize.steps.lowerBound),
        ].map { NSAttributedString(string: $0, attributes: [.font: font]).size().width }.max() ?? 0
        sizeValues.forEach { $0.font = font }
        // A label keeps 2 points free at either side of its text.
        sizeValueWidths.forEach { $0.constant = widest.rounded(.up) + 4 }
    }

    private static func percent(_ step: Int) -> String {
        "\(Int((InterfaceTextSize.scale(step: step) * 100).rounded()))%"
    }
}

private final class ClosureStepper: NSStepper {
    private let handler: (Int) -> Void

    init(_ handler: @escaping (Int) -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        target = self
        action = #selector(step)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func step() {
        handler(integerValue)
    }
}
