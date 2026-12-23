enum PairingRefusal: Error {
    case notOpen
    case notThroughRelay
    case busy
    case full
    case mismatch

    var message: String {
        switch self {
        case .notOpen: "Pairing is not open on this device. Choose Pair a Device on it first."
        case .notThroughRelay: "This device does not accept pairing through the relay. Pair on the same network, or allow pairing through the relay where the code is shown."
        case .busy: "Another device is pairing with this one. Try again in a moment."
        case .full: "This device has as many paired devices as it can hold. Remove one first."
        case .mismatch: "The code is incorrect."
        }
    }
}
