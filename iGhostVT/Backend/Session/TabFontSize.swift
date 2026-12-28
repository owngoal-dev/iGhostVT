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
    private let customConfiguration: String
    /// What the terminal view shows now; nil until there is one.
    var currentFontSize: () -> Float? = { nil }
    /// In Ghostty's points, like everything asked of the surface and reported by it (`TerminalFontSize.drawn`).
    private var requested: Float
    private weak var reportingSurface: TerminalSurface?
    /// In-flight requested sizes so delayed, coalesced surface reports aren't mistaken for user zooms.
    private var asked: Set<Float> = []
    private var observations: Set<AnyCancellable> = []

    init(terminal: TerminalViewState, attributes: TabAttributes, customConfiguration: String) {
        self.terminal = terminal
        self.attributes = attributes
        self.customConfiguration = customConfiguration
        requested = TerminalFontSize.drawn(TerminalFontSize.size(offset: attributes.fontOffset))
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
        // Two kept sizes can be drawn alike at the lower limit; the offset still tells them apart.
        guard let drawn = currentFontSize(), drawn != requested else {
            return TerminalFontSize.size(offset: attributes.fontOffset)
        }
        return TerminalFontSize.kept(drawn)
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
        terminal.controller.setTerminalConfiguration(GhosttyAppConfiguration.terminal(custom: customConfiguration))
    }

    private func apply(_ size: Float) {
        requested = TerminalFontSize.drawn(size)
        guard let current = currentFontSize(), current != requested else { return }
        ask(requested)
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
        let offset = Int(TerminalFontSize.kept(reported).rounded()) - TerminalFontSize.base
        if attributes.fontOffset != offset {
            attributes.fontOffset = offset
        }
    }
}
