//
//  ThemeMenu.swift
//  iGhostVT
//

import AppKit
import Combine
import GhosttyTheme

/// Every theme of the catalog in a menu, and what the chosen one looks like beside it.
final class ThemeMenu: NSStackView {
    private var changes: AnyCancellable?

    init(slot: ThemeSlot) {
        super.init(frame: .zero)
        let menu = SettingsPopUpButton(width: 262, label: slot.title) { Self.items(for: slot) }
        let preview = NSImageView()
        preview.setAccessibilityElement(false)
        setViews([menu, preview], in: .leading)
        spacing = DS.Padding.m
        let update = {
            let selection = AppTheme.shared.selection
            menu.value = slot.label(in: selection)
            preview.image = GhosttyThemeCatalog.theme(named: slot.effectiveName(in: selection))
                .map(ThemePreviewImage.image(for:))
        }
        update()
        changes = AppTheme.shared.didChange.sink(receiveValue: update)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func items(for slot: ThemeSlot) -> [NSMenuItem] {
        let theme = AppTheme.shared
        let selected = slot.effectiveName(in: theme.selection)
        return GhosttyThemeCatalog.allThemes
            .map(\.name)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { name in
                ActionMenuItem(name, isOn: name == selected) { slot.select(name, in: theme) }
            }
    }
}

/// A theme's `$_` on its background, and its eight base colours.
@MainActor
private enum ThemePreviewImage {
    private static var cache: [String: NSImage] = [:]

    private static let swatch = CGSize(width: 26, height: 18)
    private static let segment: CGFloat = 5.5
    private static let stripHeight: CGFloat = 11
    private static let gap: CGFloat = 6

    static func image(for definition: GhosttyThemeDefinition) -> NSImage {
        if let image = cache[definition.name] {
            return image
        }
        let image = draw(definition)
        cache[definition.name] = image
        return image
    }

    private static func draw(_ definition: GhosttyThemeDefinition) -> NSImage {
        let stripWidth = segment * 8
        let size = CGSize(width: swatch.width + gap + stripWidth, height: swatch.height)
        let background = NSColor(hex: definition.background)
        let foreground = NSColor(hex: definition.foreground)
        let palette = (0 ..< 8).map { definition.palette[$0].map(NSColor.init(hex:)) ?? foreground }
        let edge = NSColor.gray.withAlphaComponent(0.45)
        return NSImage(size: size, flipped: true) { _ in
            let swatchPath = NSBezierPath(
                roundedRect: CGRect(origin: .zero, size: swatch).insetBy(dx: 0.5, dy: 0.5),
                xRadius: DS.Radius.s,
                yRadius: DS.Radius.s,
            )
            background.setFill()
            swatchPath.fill()
            edge.setStroke()
            swatchPath.stroke()

            let prompt = NSAttributedString(string: "$_", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 7.5, weight: .bold),
                .foregroundColor: foreground,
                .writingDirection: [NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.override.rawValue],
            ])
            let promptSize = prompt.size()
            prompt.draw(at: CGPoint(
                x: (swatch.width - promptSize.width) / 2,
                y: (swatch.height - promptSize.height) / 2,
            ))

            let strip = CGRect(
                x: swatch.width + gap,
                y: (swatch.height - stripHeight) / 2,
                width: stripWidth,
                height: stripHeight,
            )
            let stripPath = NSBezierPath(
                roundedRect: strip.insetBy(dx: 0.5, dy: 0.5),
                xRadius: DS.Radius.s,
                yRadius: DS.Radius.s,
            )
            NSGraphicsContext.saveGraphicsState()
            stripPath.addClip()
            for (index, color) in palette.enumerated() {
                color.setFill()
                CGRect(
                    x: strip.minX + CGFloat(index) * segment,
                    y: strip.minY,
                    width: segment,
                    height: stripHeight,
                ).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            edge.setStroke()
            stripPath.stroke()
            return true
        }
    }
}
