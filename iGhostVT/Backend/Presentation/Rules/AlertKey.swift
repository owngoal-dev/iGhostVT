//
//  AlertKey.swift
//  iGhostVT
//

#if os(macOS) || targetEnvironment(macCatalyst)
    /// What becomes of a key that goes down on the Mac while an alert is up. AppKit would take a Return held since before
    /// the alert for its answer, and gives a red button no Return at all.
    enum AlertKey: Equatable {
        enum Target {
            case alert
            /// The window of the alert, by someone who had yet to see that.
            case windowBefore
            /// The window of the alert, which is on its way out.
            case windowAfter
            case otherWindow
        }

        case passes
        case isDropped
        /// For whoever has the keyboard once the alert is gone, and no answer to it.
        case isHeld
        case pressesDefault

        init(keyCode: Int, modifiers: KeyChord.Modifiers, isRepeat: Bool, target: Target) {
            let isReturn = [36, 76].contains(keyCode)
            self = switch target {
            case .otherWindow: .passes
            case _ where isRepeat: .isDropped
            // Quit is not to wait for an answer.
            case .windowBefore: modifiers.contains(.command) ? .passes : .isHeld
            case .windowAfter: .isHeld
            case .alert: isReturn && modifiers.isEmpty ? .pressesDefault : .passes
            }
        }
    }
#endif
