//
//  KeyGlyphView.swift
//  iGhostVT
//

import UIKit

#if !targetEnvironment(macCatalyst)

    /// A key the way the accessory bar draws it: a glyph or a label on a round plate, or a divider's dot.
    final class KeyGlyphView: UIView {
        enum Place {
            /// At the bar's own size, with all of its label.
            case preview
            /// Smaller, and short enough to leave room for the key's name.
            case row

            var side: CGFloat {
                self == .preview ? 36 : 28
            }
        }

        private static let longestRowLabel = 8

        private let place: Place
        private let plate = UIView()
        private let label = UILabel()
        private let picture = UIImageView()
        private var width: CGFloat
        private var isDivider = false

        init(_ place: Place) {
            self.place = place
            width = place.side
            super.init(frame: .zero)
            clipsToBounds = true
            accessibilityElementsHidden = true
            isUserInteractionEnabled = false
            label.textAlignment = .center
            for view in [plate, picture, label] {
                addSubview(view)
            }
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func show(_ key: KeyboardBarKey) {
            let side = place.side
            width = side
            isDivider = key == .divider
            plate.backgroundColor = isDivider ? .secondaryLabel : .systemGray5
            plate.alpha = isDivider ? 0.28 : 0.92
            plate.isHidden = false
            label.text = nil
            picture.image = nil
            picture.tintColor = .label
            picture.contentMode = .center

            if case let .custom(_, .picture(name)) = key, let image = KeyboardBarPictures.image(named: name) {
                // The bar fills the circle with it, cropped to the edge.
                picture.contentMode = .scaleAspectFill
                picture.image = image
                plate.isHidden = true
            } else if place == .row, case let .symbol(text) = key {
                // The row's name spells the rest.
                label.text = text.first.map(String.init)
                label.font = .monospacedSystemFont(ofSize: side * 0.42, weight: .semibold)
            } else if let symbol = key.systemImage {
                picture.image = UIImage(
                    systemName: symbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.42, weight: .medium),
                )
            } else if !isDivider, let text = key.accessoryItem.buttonTitle {
                label.text = place == .row && text.count > Self.longestRowLabel
                    ? text.prefix(Self.longestRowLabel - 1) + "…"
                    : text
                label.font = .monospacedSystemFont(ofSize: side * 0.36, weight: .semibold)
                width = max(side, label.intrinsicContentSize.width + 2 * side * 0.22)
            }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: width, height: place.side)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            plate.frame = isDivider
                ? CGRect(x: bounds.midX - 3, y: bounds.midY - 3, width: 6, height: 6)
                : bounds
            plate.layer.cornerRadius = plate.bounds.height / 2
            layer.cornerRadius = bounds.height / 2
            label.frame = bounds
            picture.frame = bounds
        }
    }

#endif
