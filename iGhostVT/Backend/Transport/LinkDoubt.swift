import Foundation

/// A remote link's connection after the network changed under it, from the
/// moment the link asked the host whether it is still there.
///
/// The change alone decides nothing: a connection the host still answers on
/// is kept. Gone is decided from what happened since — the connection's
/// route went away, or it stayed silent for longer than a live one would —
/// and only once a replacement connection to the same host is ready to take
/// over (make before break). With no replacement, the host gets
/// `replyLimit` to say anything at all.
struct LinkDoubt: Equatable {
    /// When the link asked.
    let since: TimeInterval
    /// How long a connection the host still answers on may stay silent
    /// (`patience(roundTrip:)`).
    let patience: TimeInterval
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

    /// A few of the link's round trips, never under half a second (a phone's
    /// Wi-Fi in power save answers late) nor past half of `replyLimit`.
    static func patience(roundTrip: TimeInterval?, replyLimit: TimeInterval) -> TimeInterval {
        min(max(4 * (roundTrip ?? 0.25), 0.5), replyLimit / 2)
    }

    /// - Parameters:
    ///   - heard: when the host last sent anything on this connection.
    ///   - listening: when an answer could last start reaching the link —
    ///     it resumed reading, or the question left behind the link's own
    ///     queued frames; silence before it says nothing about the host.
    ///   - routeLost: the connection itself says reads and writes cannot
    ///     succeed now (its interface went away).
    ///   - answerHeldUp: an answer cannot reach the link yet whatever the
    ///     connection: it is holding output back, or the question is still
    ///     queued behind its own frames (a large upload).
    func verdict(
        now: TimeInterval,
        heard: TimeInterval,
        listening: TimeInterval,
        routeLost: Bool,
        answerHeldUp: Bool,
        replacement: Replacement,
    ) -> Verdict {
        let isUnanswered = heard < since
        if isUnanswered, now - since >= replyLimit {
            return Verdict(isLost: true)
        }
        let quietSince = max(since, heard, listening)
        let silenceCounts = !answerHeldUp
        let isSilentTooLong = silenceCounts && now - quietSince >= patience
        let isSuspect = routeLost || isSilentTooLong
        var verdict = Verdict()
        switch replacement {
        case .ready where isSuspect:
            verdict.isLost = true
            return verdict
        case .none where isSuspect:
            verdict.dialsReplacement = true
        default:
            break
        }
        var looks: [TimeInterval] = []
        if isUnanswered {
            looks.append(since + replyLimit)
        }
        if silenceCounts, !isSilentTooLong {
            looks.append(quietSince + patience)
        }
        verdict.nextLook = looks.min()
        return verdict
    }
}
