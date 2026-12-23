//
//  WindowDragRegion.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Background region that drags or double-clicks the Catalyst window from borderless chrome; inert on iOS.
struct WindowDragRegion: UIViewRepresentable {
    func makeUIView(context _: Context) -> UIView {
        #if targetEnvironment(macCatalyst)
            return DragView()
        #else
            let view = UIView()
            view.isUserInteractionEnabled = false
            return view
        #endif
    }

    func updateUIView(_: UIView, context _: Context) {}

    #if targetEnvironment(macCatalyst)
        private final class DragView: UIView {
            override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
                super.touchesMoved(touches, with: event)
                dispatchTouchAsWindowMovement()
            }

            override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
                super.touchesEnded(touches, with: event)
                endWindowMovement()
                if touches.first?.tapCount == 2 {
                    performTitlebarDoubleClick()
                }
            }

            override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
                super.touchesCancelled(touches, with: event)
                endWindowMovement()
            }
        }
    #endif
}
