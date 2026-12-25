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
            /// The alert has yet to get the keyboard, or is on its way out.
            case windowBelow
            case otherWindow
        }

        case passes
        case isDropped
        case pressesDefault

        init(keyCode: Int, modifiers: KeyChord.Modifiers, isRepeat: Bool, target: Target) {
            let isReturn = [36, 76].contains(keyCode)
            self = switch target {
            case .otherWindow: .passes
            case .windowBelow: .isDropped
            case .alert where isRepeat: .isDropped
            case .alert: isReturn && modifiers.isEmpty ? .pressesDefault : .passes
            }
        }
    }
#endif
