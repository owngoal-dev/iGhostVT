//
//  ScreenEdgeMargin.swift
//  iGhostVT
//

import SwiftUI
import UIKit

extension View {
    /// Pads the bottom by `padding` and, where the screen has no safe area
    /// to lift the content off its edge, by enough more that the content
    /// sits `minimum` above it: max(safe area + `padding`, `minimum`). A
    /// bar that clears a home indicator by `padding` is laid out exactly as
    /// before; on a screen with nothing below the bar — an iPhone with a
    /// Home button — `padding` alone left the glass all but touching the
    /// screen's edge, nearer to it than to the sides.
    ///
    /// With `aboveHomeIndicator`, on an iPhone whose window has a bottom
    /// safe area (the Home indicator's), the content ends that far above
    /// the indicator instead — down into the safe area, which reaches well
    /// above it (`HomeIndicator.zone`). Only for content with nothing
    /// under it: an accessory bar is measured against the safe area.
    func bottomScreenMargin(_ padding: CGFloat, minimum: CGFloat, aboveHomeIndicator: CGFloat? = nil) -> some View {
        modifier(BottomScreenMargin(padding: padding, minimum: minimum, aboveHomeIndicator: aboveHomeIndicator))
    }
}

/// The strip at an iPhone's bottom edge the Home indicator stands in.
/// UIKit says nothing public about the indicator and reports only the
/// safe area around it, 34 pt in portrait, which reaches 21 pt above the
/// indicator: on an iPhone Duo's outer display (466 × 678 pt, 34 pt of
/// safe area) the indicator's top was measured 13 pt above the screen's
/// bottom edge. The indicator hiding itself (a full-screen video, say)
/// keeps the safe area, and the content stays where it is.
enum HomeIndicator {
    /// The indicator's top above the screen's bottom edge, as measured.
    /// Nothing that takes a touch belongs below it.
    static let zone: CGFloat = 13

    /// Where content ending `gap` above the indicator ends, from the
    /// bottom of a window with `safeArea` at its bottom — a negative
    /// number, into the safe area, on every Face ID iPhone; nil where the
    /// window has no Home indicator: no bottom safe area (a Home button),
    /// or not an iPhone (an iPad's indicator was not measured).
    static func margin(gap: CGFloat, safeArea: CGFloat, isPhone: Bool) -> CGFloat? {
        guard isPhone, safeArea > 0 else { return nil }
        return zone + gap - safeArea
    }
}

private struct BottomScreenMargin: ViewModifier {
    let padding: CGFloat
    let minimum: CGFloat
    let aboveHomeIndicator: CGFloat?
    /// The window's bottom safe area — the home indicator's strip, or none.
    /// Read from UIKit's window rather than from this view's own geometry:
    /// the window's inset does not move when this padding does, so the
    /// read can never feed back into the layout it changes. (A geometry
    /// reader under the padded content did.)
    @State private var safeArea: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.bottom, bottom)
            .background(WindowSafeAreaReader { safeArea = $0 })
    }

    private var bottom: CGFloat {
        if let aboveHomeIndicator,
           let margin = HomeIndicator.margin(gap: aboveHomeIndicator, safeArea: safeArea, isPhone: isPhone)
        {
            return margin
        }
        return max(padding, minimum - safeArea)
    }

    private var isPhone: Bool {
        #if targetEnvironment(macCatalyst)
            false
        #else
            UIDevice.current.userInterfaceIdiom == .phone
        #endif
    }
}

/// Reports the bottom safe-area inset of the window it sits in, when it
/// joins the window and whenever UIKit changes it (rotation, a window
/// resized on iPad).
private struct WindowSafeAreaReader: UIViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeUIView(context _: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ReaderView, context _: Context) {
        view.onChange = onChange
    }

    final class ReaderView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var reported: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        /// A turn later, outside the layout pass that told it, and only on
        /// a change.
        private func report() {
            guard let inset = window?.safeAreaInsets.bottom, inset != reported else { return }
            reported = inset
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(inset)
            }
        }
    }
}
