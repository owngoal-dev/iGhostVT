//
//  UnusedBottomSafeArea.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// The bottom safe area nothing is drawn in: all of it on iPhone Duo's
/// inner display held so the window is wider than tall, nothing anywhere
/// else.
///
/// There the status bar and the camera stand in a column down one side,
/// and there is no Home indicator, yet the window still keeps 34 pt at the
/// bottom. Laid out against them, the sidebar's settings gear stood 62 pt
/// above the bottom edge and the terminal's last row about 45 pt, while the
/// sidebar's title and the title capsule sit 28 and 8 pt below the top.
/// Without them the sidebar layout ends at the bottom edge, as it starts
/// at the top one.
///
/// The vertical bar is what tells this display apart (iOS 27.1
/// `verticalBarEdge`): a landscape iPhone, whose Home indicator does sit
/// in its bottom inset, has none, nor has an iPad. The Duo's outer display
/// and its inner display upright keep the safe area: their windows are
/// taller than wide.
enum UnusedBottomSafeArea {
    /// How far the terminal column ends above the bottom edge there. With
    /// the 2 pt of `window-padding-y` Ghostty keeps under the grid, its last
    /// row ends 8 pt above the edge at the least, as far as the title
    /// capsule stands below the top, and less than a row more at the most.
    static let terminalMargin: CGFloat = 6

    static func amount(bottomInset: CGFloat, windowSize: CGSize, hasVerticalBar: Bool) -> CGFloat {
        guard hasVerticalBar, windowSize.width > windowSize.height else { return 0 }
        return max(0, bottomInset)
    }
}

/// Reports `UnusedBottomSafeArea` for the window it spans, as it joins the
/// window and whenever the window's size, safe area or vertical bar
/// changes — a fold, a turn, Split View.
struct UnusedBottomSafeAreaReader: UIViewRepresentable {
    @Binding var amount: CGFloat

    func makeUIView(context _: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onChange = { value in
            // Out of the layout pass that measured it: SwiftUI state
            // written from inside one is a layout loop.
            DispatchQueue.main.async { amount = value }
        }
        return view
    }

    func updateUIView(_: ProbeView, context _: Context) {}

    final class ProbeView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var reported: CGFloat?

        override init(frame: CGRect) {
            super.init(frame: frame)
            #if !targetEnvironment(macCatalyst)
                if #available(iOS 27.1, *) {
                    registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) {
                        (view: ProbeView, _: UITraitCollection) in
                        view.report()
                    }
                }
            #endif
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            let value = unusedBottom
            guard value != reported else { return }
            reported = value
            onChange?(value)
        }

        /// The view spans the window, so its safe area is the window's.
        private var unusedBottom: CGFloat {
            #if targetEnvironment(macCatalyst)
                return 0
            #else
                guard let window, #available(iOS 27.1, *) else { return 0 }
                return UnusedBottomSafeArea.amount(
                    bottomInset: safeAreaInsets.bottom,
                    windowSize: window.bounds.size,
                    hasVerticalBar: traitCollection.verticalBarEdge != .unspecified,
                )
            #endif
        }
    }
}
