//
//  ComposeKeyButton.swift
//  iGhostVT
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import GhosttyTerminal
    import UIKit

    /// The first of the keys over the keyboard: opens the message field, or closes it.
    ///
    /// The library's bar has no item that runs code of the app's, so this goes into its row from outside, looking as
    /// the keys next to it do.
    final class ComposeKeyButton: UIButton {
        private static let side: CGFloat = 36

        init(onCompose: @escaping () -> Void) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            layer.cornerRadius = Self.side / 2
            layer.cornerCurve = .continuous
            setImage(UIImage(systemName: "square.and.pencil"), for: .normal)
            accessibilityLabel = String(localized: "Compose Message")
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: Self.side),
                heightAnchor.constraint(equalToConstant: Self.side),
            ])
            addAction(UIAction { _ in onCompose() }, for: .touchUpInside)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        /// The bar empties its row whenever its keys change, so this is asked for each time it is about to be shown.
        func join(_ bar: UIView, style: TerminalInputAccessoryStyle) {
            tintColor = style.regularForeground
            backgroundColor = style.regularBackground
            guard let row = Self.row(in: bar), row.arrangedSubviews.first !== self else { return }
            row.insertArrangedSubview(self, at: 0)
        }

        private static func row(in view: UIView) -> UIStackView? {
            if let scroll = view as? UIScrollView {
                return scroll.subviews.lazy.compactMap { $0 as? UIStackView }.first
            }
            return view.subviews.lazy.compactMap(row(in:)).first
        }
    }
#endif
