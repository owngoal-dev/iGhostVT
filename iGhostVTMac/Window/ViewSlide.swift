//
//  ViewSlide.swift
//  iGhostVT
//

import AppKit

/// Slides pictures of views. The views themselves already are where they end up: a terminal's grid is resized once, not
/// at every step.
@MainActor
final class ViewSlide {
    struct Move {
        let view: NSView
        /// How far from its place the view starts, and ends.
        var from = CGSize.zero
        var to = CGSize.zero
    }

    private static let key = "slide"
    private var moves: [Move] = []
    private var completion: (() -> Void)?
    private var generation = 0

    func run(_ moves: [Move], completion: @escaping () -> Void = {}) {
        finish()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion()
            return
        }
        self.moves = moves
        self.completion = completion
        generation += 1
        let current = generation
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.finish()
            }
        }
        for move in moves {
            move.view.wantsLayer = true
            let spring = DS.Spring.smooth
            let animation = CASpringAnimation(keyPath: "transform.translation")
            animation.mass = spring.mass
            animation.stiffness = spring.stiffness
            animation.damping = spring.damping
            animation.duration = animation.settlingDuration
            animation.fromValue = NSValue(size: move.from)
            animation.toValue = NSValue(size: move.to)
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            move.view.layer?.add(animation, forKey: Self.key)
        }
        CATransaction.commit()
    }

    /// To the end at once.
    func finish() {
        guard let completion else { return }
        self.completion = nil
        // The view goes from the screen before the animation that keeps it away does.
        completion()
        for move in moves {
            move.view.layer?.removeAnimation(forKey: Self.key)
        }
        moves = []
    }
}
