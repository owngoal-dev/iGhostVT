//
//  BlankFrame.swift
//  iGhostVT
//

import Foundation
import IOSurface

extension IOSurface {
    /// Whether it is a frame from before the terminal had any text: one color, with at most a cursor on it. A cursor is
    /// of one color too and within one cell, which the smooth edges of a letter are not. In doubt it is not blank.
    func isBlank(cellWidth: Int, cellHeight: Int) -> Bool {
        guard bytesPerElement == 4, width > 0, height > 0 else { return false }
        lock(options: .readOnly, seed: nil)
        defer { unlock(options: .readOnly, seed: nil) }
        func row(_ index: Int) -> UnsafeBufferPointer<UInt32> {
            let start = (baseAddress + index * bytesPerRow).assumingMemoryBound(to: UInt32.self)
            return UnsafeBufferPointer(start: start, count: width)
        }
        let empty = row(height - 1), background = empty[0]
        guard empty.allSatisfy({ $0 == background }) else { return false }

        // Whole rows at a time: this runs on the main thread as a tab goes behind.
        let isDrawnOn = { memcmp(row($0).baseAddress, empty.baseAddress, self.width * 4) != 0 }
        guard let top = (0 ..< height).first(where: isDrawnOn) else { return true }
        guard let bottom = (top ..< height).last(where: isDrawnOn), bottom - top < cellHeight else { return false }
        var cursor: UInt32?, left = width, right = 0
        for pixels in (top ... bottom).map(row) {
            for (x, pixel) in pixels.enumerated() where pixel != background {
                guard pixel == cursor ?? pixel else { return false }
                cursor = pixel
                left = min(left, x)
                right = max(right, x)
            }
        }
        return right - left < cellWidth
    }
}
