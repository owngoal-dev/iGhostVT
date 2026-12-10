import Foundation

enum TypingPointerSuppression {
    static let key = "Keyboard.suppressPointerWhileTyping"
    static let gracePeriod: TimeInterval = 0.020

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: key) }
}
