//
//  MiddleClickGesture.swift
//  iGhostVT
//

import UIKit

/// A click of the mouse's middle button, beside whatever else the view does with a touch.
final class MiddleClickGesture: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(clicked))
        buttonMaskRequired = .button(3)
        // The button mask alone lets a finger's tap through.
        allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
        cancelsTouchesInView = false
        delegate = self
    }

    func gestureRecognizer(
        _: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer,
    ) -> Bool {
        true
    }

    @objc private func clicked() {
        action()
    }
}
