//
//  MacThemeMenu.swift
//  iGhostVT
//

import GhosttyTheme
import SwiftUI
import UIKit

#if targetEnvironment(macCatalyst)

    /// UIKit popup menu for Mac theme selection using `UIDeferredMenuElement` so hundreds of themes build lazily with checkmarks.
    /// Preview swatch sits beside the button since Catalyst menus don't render item images.
    struct MacThemeMenuButton: View {
        let slot: ThemeSlot
        @ObservedObject private var theme = AppTheme.shared

        var body: some View {
            let label = slot.label(in: theme.selection)
            HStack(spacing: DS.Padding.m) {
                MacPopupLabel(title: label)
                    .accessibilityHidden(true)
                    .overlay {
                        MenuTrigger(slot: slot, title: label)
                    }
                if let definition = GhosttyThemeCatalog.theme(named: slot.effectiveName(in: theme.selection)) {
                    Image(uiImage: ThemePreviewImage.image(for: definition))
                        .accessibilityHidden(true)
                }
            }
        }
    }

    /// Clear UIButton overlay whose primary action opens the deferred UIMenu.
    private struct MenuTrigger: UIViewRepresentable {
        let slot: ThemeSlot
        let title: String

        func makeUIView(context _: Context) -> UIButton {
            let button = UIButton(type: .custom)
            button.showsMenuAsPrimaryAction = true
            button.menu = Self.menu(for: slot)
            return button
        }

        func updateUIView(_ button: UIButton, context _: Context) {
            button.accessibilityLabel = slot.localizedTitle
            button.accessibilityValue = title
        }

        private static func menu(for slot: ThemeSlot) -> UIMenu {
            UIMenu(children: [
                UIDeferredMenuElement.uncached { completion in
                    completion(items(for: slot))
                },
            ])
        }

        private static func items(for slot: ThemeSlot) -> [UIMenuElement] {
            let theme = AppTheme.shared
            let selected = slot.effectiveName(in: theme.selection)
            return GhosttyThemeCatalog.allThemes
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                .map { definition in
                    UIAction(
                        title: definition.name,
                        state: definition.name == selected ? .on : .off,
                    ) { _ in
                        slot.select(definition.name, in: theme)
                    }
                }
        }
    }

    /// Cached preview image combining a theme's `$_` swatch and 8 base ANSI colors.
    @MainActor
    private enum ThemePreviewImage {
        private static var cache: [String: UIImage] = [:]

        private static let swatch = CGSize(width: 34, height: 24)
        private static let segment: CGFloat = 7
        private static let stripHeight: CGFloat = 14
        private static let gap: CGFloat = 8

        static func image(for definition: GhosttyThemeDefinition) -> UIImage {
            if let image = cache[definition.name] {
                return image
            }
            let image = draw(definition)
            cache[definition.name] = image
            return image
        }

        private static func draw(_ definition: GhosttyThemeDefinition) -> UIImage {
            let stripWidth = segment * 8
            let size = CGSize(width: swatch.width + gap + stripWidth, height: swatch.height)
            let edge = UIColor.gray.withAlphaComponent(0.45)
            return UIGraphicsImageRenderer(size: size).image { _ in
                let swatchRect = CGRect(origin: .zero, size: swatch).insetBy(dx: 0.5, dy: 0.5)
                let swatchPath = UIBezierPath(roundedRect: swatchRect, cornerRadius: DS.Radius.s)
                color(definition.background).setFill()
                swatchPath.fill()
                edge.setStroke()
                swatchPath.lineWidth = 1
                swatchPath.stroke()

                let prompt = NSAttributedString(string: "$_", attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                    .foregroundColor: color(definition.foreground),
                ])
                let promptSize = prompt.size()
                prompt.draw(at: CGPoint(
                    x: (swatch.width - promptSize.width) / 2,
                    y: (swatch.height - promptSize.height) / 2,
                ))

                let stripRect = CGRect(
                    x: swatch.width + gap,
                    y: (swatch.height - stripHeight) / 2,
                    width: stripWidth,
                    height: stripHeight,
                )
                let stripPath = UIBezierPath(roundedRect: stripRect, cornerRadius: DS.Radius.s)
                stripPath.addClip()
                for index in 0 ..< 8 {
                    color(definition.palette[index] ?? definition.foreground).setFill()
                    UIRectFill(CGRect(
                        x: stripRect.minX + CGFloat(index) * segment,
                        y: stripRect.minY,
                        width: segment,
                        height: stripHeight,
                    ))
                }
                edge.setStroke()
                stripPath.lineWidth = 1
                stripPath.stroke()
            }
        }

        private static func color(_ hex: String) -> UIColor {
            UIColor(Color(hex: hex))
        }
    }

#endif
