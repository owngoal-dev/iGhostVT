//
//  SidebarResizeHandle.swift
//  iGhostVT
//

import SwiftUI

struct SidebarResizeHandle: View {
    @Binding var width: Double
    /// Anchors the drag start so dragging past a clamp edge and back stays aligned with the pointer.
    @State private var dragBaseWidth: Double?
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        Color.clear
            .frame(width: 20)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                // Global space prevents oscillation as the handle moves with every width change.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        #if targetEnvironment(macCatalyst)
                            MacCursor.columnResize.set()
                        #endif
                        let base = dragBaseWidth ?? width
                        dragBaseWidth = base
                        width = SidebarState.clampWidth(base + layoutDirection.leadingToTrailing(value.translation.width))
                    }
                    .onEnded { _ in
                        dragBaseWidth = nil
                    },
            )
            .modifier(ColumnResizePointer(isDragging: dragBaseWidth != nil))
            .accessibilityLabel("Resize Sidebar")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: width = SidebarState.clampWidth(width + 20)
                case .decrement: width = SidebarState.clampWidth(width - 20)
                @unknown default: break
                }
            }
    }
}

private struct ColumnResizePointer: ViewModifier {
    let isDragging: Bool
    @State private var isInside = false

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
            if #available(iOS 16.0, *) {
                content
                    .onContinuousHover { phase in
                        switch phase {
                        case .active:
                            isInside = true
                            MacCursor.columnResize.set()
                        case .ended:
                            isInside = false
                            if !isDragging {
                                MacCursor.arrow.set()
                            }
                        }
                    }
                    .onChange(of: isDragging) { dragging in
                        if !dragging, !isInside {
                            MacCursor.arrow.set()
                        }
                    }
            } else {
                content
            }
        #else
            content
        #endif
    }
}
