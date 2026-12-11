//
//  TabFontSize.swift
//  iGhostVT
//

import Combine
import Foundation
import GhosttyTerminal

/// Tracks a tab's font size as `TerminalFontSize.base + attributes.fontOffset`.
/// Resizes via `set_font_size` because mutating `TerminalSurfaceOptions.fontSize` rebuilds the surface.
@MainActor
final class TabFontSize {
    private let terminal: TerminalViewState
    private let attributes: TabAttributes
    private var requested: Float
    private weak var reportingSurface: TerminalSurface?
    /// In-flight requested sizes so delayed, coalesced surface reports aren't mistaken for user zooms.
    private var asked: Set<Float> = []
    private var observations: Set<AnyCancellable> = []

    init(terminal: TerminalViewState, attributes: TabAttributes) {
        self.terminal = terminal
        self.attributes = attributes
        requested = TerminalFontSize.size(offset: attributes.fontOffset)
        terminal.$fontSize
            .sink { [weak self] reported in
                self?.surfaceReported(reported)
            }
            .store(in: &observations)
        UserDefaults.observeChanges({ TerminalFontSize.base }) { [weak self] _ in
            self?.baseChanged()
        }
        .store(in: &observations)
    }

    var initialSize: Float {
        requested
    }

    func canStep(by delta: Int) -> Bool {
        let size = Int(currentSize.rounded()) + delta
        return TerminalFontSize.range.contains(size)
    }

    func step(by delta: Int) {
        guard canStep(by: delta) else { return }
        setOffset(Int(currentSize.rounded()) + delta - TerminalFontSize.base)
    }

    func reset() {
        setOffset(0)
    }

    private var currentSize: Float {
        terminal.attachedPlatformView?.fontSize ?? requested
    }

    func setOffset(_ offset: Int) {
        if attributes.fontOffset != offset {
            attributes.fontOffset = offset
        }
        apply(TerminalFontSize.size(offset: offset))
    }

    private func baseChanged() {
        apply(TerminalFontSize.size(offset: attributes.fontOffset))
        // Keep generated `font-size` in sync for Ghostty's own `reset_font_size`.
        terminal.controller.setTerminalConfiguration(GhosttyAppConfiguration.terminal)
    }

    private func apply(_ size: Float) {
        requested = size
        guard let current = terminal.attachedPlatformView?.fontSize, current != size else { return }
        ask(size)
    }

    private func ask(_ size: Float) {
        if terminal.performBindingAction("set_font_size:\(size)") {
            asked.insert(size)
        }
    }

    private func surfaceReported(_ reported: Float?) {
        guard let reported else { return }
        let surface = terminal.surface
        guard surface === reportingSurface else {
            reportingSurface = surface
            asked.removeAll()
            if reported != requested {
                ask(requested)
            }
            return
        }
        guard reported != requested else {
            asked.removeAll()
            return
        }
        guard !asked.contains(reported) else { return }
        asked.removeAll()
        requested = reported
        let offset = Int(reported.rounded()) - TerminalFontSize.base
        if attributes.fontOffset != offset {
            attributes.fontOffset = offset
        }
    }
}

extension UserDefaults {
    /// Emits on the main actor only when `read()` changes, deduplicating on the writer's thread.
    @MainActor
    static func observeChanges<Value: Equatable & Sendable>(
        _ read: @escaping @Sendable () -> Value,
        onChange: @escaping @MainActor (Value) -> Void,
    ) -> AnyCancellable {
        NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .map { _ in read() }
            .prepend(read())
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { value in
                MainActor.assumeIsolated { onChange(value) }
            }
    }
}
