import Foundation

/// A remote link's connection after the network changed under it, from the
/// moment the link asked the host whether it is still there.
///
/// The change alone decides nothing, and neither does a slow answer: as
/// before, the connection is given up when nothing at all came from the
/// host within `replyLimit` of asking. What is new is the connection's own
/// word that its route is gone (its interface went away), on which it is
/// given up as soon as a replacement connection to the same host is
/// through (make before break). A replacement is dialled at once when the
/// route is gone, and otherwise halfway to `replyLimit`, so that it is
/// through by the time the old connection is given up.
struct LinkDoubt: Equatable {
    /// When the link asked.
    let since: TimeInterval
    /// Nothing at all from the host this long after asking: the connection
    /// is gone, replacement or not.
    let replyLimit: TimeInterval

    enum Replacement: Equatable {
        /// None dialled yet; one may be.
        case none
        case dialling
        /// Through to the host: TLS is done.
        case ready
        /// None can be dialled: the link's owner takes none, or the last
        /// one failed on this network.
        case unavailable
    }

    struct Verdict: Equatable {
        var dialsReplacement = false
        var isLost = false
        /// When to look again if nothing else happens first.
        var nextLook: TimeInterval?
    }

    /// When a replacement is dialled for a connection whose route still
    /// looks up but that has not been heard from since the link asked.
    var dialsAt: TimeInterval {
        since + replyLimit / 2
    }

    /// - Parameters:
    ///   - heard: when the host last sent anything on this connection.
    ///   - routeLost: the connection itself says reads and writes cannot
    ///     succeed now (its interface went away).
    func verdict(
        now: TimeInterval,
        heard: TimeInterval,
        routeLost: Bool,
        replacement: Replacement,
    ) -> Verdict {
        let isUnanswered = heard < since
        if isUnanswered, now >= since + replyLimit {
            return Verdict(isLost: true)
        }
        var verdict = Verdict()
        if routeLost {
            switch replacement {
            case .ready:
                verdict.isLost = true
                return verdict
            case .none:
                verdict.dialsReplacement = true
            case .dialling, .unavailable:
                break
            }
        } else if isUnanswered, replacement == .none, now >= dialsAt {
            verdict.dialsReplacement = true
        }
        guard isUnanswered else { return verdict }
        let isWaitingToDial = !routeLost && replacement == .none && now < dialsAt
        verdict.nextLook = isWaitingToDial ? dialsAt : since + replyLimit
        return verdict
    }
}
