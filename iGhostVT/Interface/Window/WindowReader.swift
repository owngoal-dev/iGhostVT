//
//  WindowReader.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Reports the attachment point's `UIWindow` for UIKit presentations (attach as `.background`).
struct WindowReader: UIViewRepresentable {
    @Binding var window: UIWindow?

    func makeUIView(context _: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.onWindow = { window = $0 }
        return probe
    }

    func updateUIView(_ probe: Probe, context _: Context) {
        probe.onWindow = { window = $0 }
    }

    final class Probe: UIView {
        var onWindow: (UIWindow?) -> Void = { _ in }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Keep the last real window: full-screen covers detach the presenter's view temporarily.
            guard let window else { return }
            // Defer outside didMoveToWindow so the binding write stays out of a SwiftUI update pass.
            DispatchQueue.main.async { [self] in
                onWindow(window)
            }
        }
    }
}

/// Reads a window-derived metric from an inert UIKit probe view, deduplicating
/// and deferring updates out of the layout pass to avoid SwiftUI layout loops.
struct WindowMetricReader<Value: Equatable & Sendable>: UIViewRepresentable {
    var observesVerticalBarEdge = false
    let measure: @MainActor (UIView) -> Value?
    let onChange: @MainActor (Value) -> Void

    func makeUIView(context: Context) -> WindowMetricProbeView {
        let view = WindowMetricProbeView(observesVerticalBarEdge: observesVerticalBarEdge)
        update(view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: WindowMetricProbeView, context: Context) {
        update(view, coordinator: context.coordinator)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    private func update(_ view: WindowMetricProbeView, coordinator: Coordinator) {
        coordinator.measure = measure
        coordinator.onChange = onChange
        view.onEvent = { [weak coordinator] probe in
            coordinator?.report(probe)
        }
    }

    @MainActor
    final class Coordinator {
        var measure: (UIView) -> Value? = { _ in nil }
        var onChange: (Value) -> Void = { _ in }
        private var reported: Value?

        func report(_ view: UIView) {
            guard let value = measure(view), value != reported else { return }
            reported = value
            DispatchQueue.main.async { [weak self] in
                self?.onChange(value)
            }
        }
    }
}

final class WindowMetricProbeView: UIView {
    var onEvent: ((UIView) -> Void)?

    init(observesVerticalBarEdge: Bool) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        #if !targetEnvironment(macCatalyst)
            if observesVerticalBarEdge, #available(iOS 27.1, *) {
                registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) {
                    (view: WindowMetricProbeView, _: UITraitCollection) in
                    view.onEvent?(view)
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
        onEvent?(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onEvent?(self)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onEvent?(self)
    }
}
