import Combine
import Foundation

// Observing a setting (iGhostVT/Backend/Session/UserDefaults+ObserveChanges.swift).
// UserDefaults posts its change notification on the thread that wrote, and a
// system framework may write from any queue: on iPadOS 26.4, PencilKit
// registers its defaults on a background queue moments after a terminal's
// text input appears. Built in the app's language mode, where a main-actor
// closure that runs off the main thread traps instead of racing — so a trap
// in this harness is that launch crash.

setvbuf(stdout, nil, _IOLBF, 0)

var failures: [String] = []

@MainActor
func check<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

let key = "DefaultsObserver.size"

/// Only the registration domain is written: nothing is left on disk.
func write(_ size: Int) {
    UserDefaults.standard.register(defaults: [key: size])
}

var drained = false

/// Runs what the main queue holds, the observer's deliveries among it.
@MainActor
func drainMainQueue() {
    drained = false
    DispatchQueue.main.async { drained = true }
    while !drained {
        RunLoop.main.run(until: Date().addingTimeInterval(0.001))
    }
}

/// Runs `work` on a background queue, as a system framework does, then what it left on the main queue.
@MainActor
func offMain(_ work: @escaping @Sendable () -> Void) {
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
        work()
        done.signal()
    }
    done.wait()
    drainMainQueue()
}

write(13)
var seen: [Int] = []
/// Set on the writer's thread, read once `offMain` has waited for it.
nonisolated(unsafe) var readOffMain = false
var observation: AnyCancellable? = UserDefaults.observeChanges({
    if !Thread.isMainThread {
        readOffMain = true
    }
    return UserDefaults.standard.integer(forKey: key)
}) { size in
    seen.append(size)
}

print("defaults-observer: written off the main thread")
offMain { UserDefaults.standard.register(defaults: ["DefaultsObserver.unrelated": true]) }
check(seen, [], "another setting written there is no change, and no trap")
check(readOffMain, true, "the setting is read there, on the writer's thread")
offMain { write(14) }
check(seen, [14], "the setting written there is one change")
offMain { write(14) }
check(seen, [14], "written again with the same value: no change")

print("defaults-observer: written on the main thread")
write(15)
check(seen, [14], "not delivered inside the write")
drainMainQueue()
check(seen, [14, 15], "delivered once the main queue runs")
write(15)
drainMainQueue()
check(seen, [14, 15], "written again with the same value: no change")

print("defaults-observer: no longer observed")
observation = nil
offMain { write(16) }
write(17)
drainMainQueue()
check(seen, [14, 15], "nothing more is delivered")

if failures.isEmpty {
    print("defaults-observer: all checks passed")
} else {
    print("defaults-observer: \(failures.count) check(s) failed")
    exit(1)
}
