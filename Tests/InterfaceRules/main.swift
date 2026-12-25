import Foundation

/// The arithmetic behind the interface (iGhostVT/Backend/Presentation/Rules), without a view.
var failures: [String] = []

func check<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

paneLayoutTests()
sidebarDividerTests()
tabDragRulesTests()
overviewGridTests()
windowLayoutTests()
alertKeyTests()
heldCommandTests()
alertReadingTests()
windowOrderTests()
shellChoicesTests()

if failures.isEmpty {
    print("interface-rules: all passed")
} else {
    print("interface-rules: \(failures.count) failed")
    exit(1)
}
