//
//  WindowTranslucency.swift
//  iGhostVT
//

import Foundation

enum WindowTranslucency {
    static let opacityKey = "Window.backgroundOpacity"

    static let opacity: Double = {
        #if os(macOS) || targetEnvironment(macCatalyst)
            let stored = UserDefaults.standard.object(forKey: opacityKey) as? Double ?? 1
            return min(max(stored, opacityRange.lowerBound), opacityRange.upperBound)
        #else
            return 1
        #endif
    }()

    static var isEnabled: Bool {
        opacity < 1
    }

    #if os(macOS) || targetEnvironment(macCatalyst)
        static let blurRadiusKey = "Window.blurRadius"

        private static let opacityRange: ClosedRange<Double> = 0.1 ... 1
        private static let blurRadiusRange: ClosedRange<Int> = 0 ... 64
        private static let defaultBlurRadius = 20

        static let blurRadius: Int = {
            let stored = UserDefaults.standard.object(forKey: blurRadiusKey) as? Int ?? defaultBlurRadius
            return min(max(stored, blurRadiusRange.lowerBound), blurRadiusRange.upperBound)
        }()
    #endif
}
