import Darwin
import Foundation

// ReleaseVersion: the (marketing version, build) every update check orders
// releases by, and the `x.y.z-build` id tags and assets are named with.

var failures = 0
func check(_ ok: Bool, _ label: String) {
    if ok { print("  ok   \(label)") } else { failures += 1; print("  FAIL \(label)") }
}

func newer(_ candidate: String, _ installed: String) -> Bool {
    ReleaseVersion.isVersion(candidate, newerThan: installed)
}

// Parsing a tag or an id.
let tagged = ReleaseVersion("v1.6.43-456")
check(tagged?.components == [1, 6, 43] && tagged?.build == 456, "v1.6.43-456 is 1.6.43 build 456")
check(tagged?.id == "1.6.43-456", "its id is 1.6.43-456")
check(tagged?.marketing == "1.6.43", "its marketing version is 1.6.43")
check(ReleaseVersion("1.6.43-456") == tagged, "the id without v reads the same")
let legacy = ReleaseVersion("v1.6.43")
check(legacy?.build == 0 && legacy?.id == "1.6.43", "a tag from before the build is build 0, id 1.6.43")
check(ReleaseVersion("v1.6.44-1")?.id == "1.6.44-1", "any build reads, however low")
for bad in [
    "", "v", "1.6", "1.6.42.183", "1.6.42-", "1.6.42-rc1", "1.6.42-+3", "1.6.42-1-2",
    "1.6.x-3", "v1.6.42 -183", "1..42-3", "-183", "V1.6.43-456"
] {
    check(ReleaseVersion(bad) == nil, "'\(bad)' is not a release")
}

// What a bundle says.
let bundle = ReleaseVersion(info: ["CFBundleShortVersionString": "1.6.43", "CFBundleVersion": "456"])
check(bundle == tagged, "Info.plist 1.6.43 (456) is release 1.6.43-456")
check(ReleaseVersion(info: ["CFBundleShortVersionString": "1.6.42"])?.build == 0, "a bundle with no build is build 0")
check(
    ReleaseVersion(info: ["CFBundleShortVersionString": "1.6.42", "CFBundleVersion": "abc"])?.build == 0,
    "a build that is not a number is 0"
)
check(ReleaseVersion(info: ["CFBundleVersion": "183"]) == nil, "no marketing version, no release")
check(ReleaseVersion(info: nil) == nil, "no Info.plist, no release")

// Ordering: marketing version first, then the build.
check(newer("v1.6.43-456", "1.6.43-455"), "build 456 is newer than 455")
check(newer("v1.6.43-456", "1.6.43"), "1.6.43-456 is newer than a 1.6.43 from before the build joined the tag")
check(newer("v1.6.43-1000", "1.6.43-999"), "builds compare as numbers, not text")
check(newer("v1.6.44-1", "1.6.43-999"), "a newer marketing version wins over any build")
check(newer("v1.6.42-1", "1.6.41-500"), "1.6.42-1 is newer than 1.6.41-500")
check(newer("v1.6.100-1", "1.6.99-1"), "components compare as numbers, not text")
check(!newer("v1.6.43-456", "1.6.43-456"), "the same release is not newer")
check(!newer("v1.6.43-455", "1.6.43-456"), "an older build is not newer")
check(!newer("v1.6.43", "1.6.43-456"), "a tag without a build is older than every build of its version")
check(!newer("v1.6.42-999", "1.6.43-1"), "an older marketing version is not newer, whatever its build")
check(!newer("v1.6.43-rc1", "1.6.43-1"), "something that is not a release is never newer")
check(!newer("v1.6.43-456", "garbage"), "nor is anything newer than something that is not a release")
check(!newer("v1.6.43-456", "0"), "an unknown install ('0') is not compared")
check(newer("v1.6.43-456", "1.6.41"), "a legacy 1.6.41 install sees 1.6.43-456 as newer")

let sorted = ["1.6.43-456", "1.6.41", "1.6.44-1", "1.6.43", "1.6.43-1000", "1.6.43-99", "1.6.42"]
    .compactMap { ReleaseVersion($0) }
    .sorted()
    .map(\.id)
check(
    sorted == ["1.6.41", "1.6.42", "1.6.43", "1.6.43-99", "1.6.43-456", "1.6.43-1000", "1.6.44-1"],
    "sorts as dpkg orders the package versions: \(sorted)"
)

// The way across: 1.6.43, build 455, is tagged v1.6.43, the form every
// shipped checker reads; the releases after it are v1.6.43-456 and on. An
// installed copy states its id, the build and all (`ReleaseVersion.installed`).
check(newer("v1.6.43", "1.6.42-454"), "a copy of 1.6.42 (454) with this checker sees v1.6.43 as newer")
check(!newer("v1.6.43", "1.6.43-455"), "1.6.43 (455), installed from v1.6.43, is up to date with it")
check(newer("v1.6.43-456", "1.6.43-455"), "and sees v1.6.43-456 as newer")
check(!newer("v1.6.43-455", "1.6.43-455"), "a tag naming its own build is not newer")
check(!newer("v1.6.43-456", "1.6.43-456"), "nor is 1.6.43-456 once it is installed")
check(
    ReleaseVersion(info: ["CFBundleShortVersionString": "1.6.43", "CFBundleVersion": "455"])?.id == "1.6.43-455",
    "1.6.43 (455) states 1.6.43-455"
)

// What the checkers of 1.6.42 and earlier do with the new tags: their
// `isVersion` (UpdateCheck since 1.4.5, MacUpdater since 1.5.0), copied
// verbatim. They split on "." alone, "43-456" is no number, and so they
// call every new-form tag not newer — they say they are up to date.
func shippedIsVersion(_ candidate: String, newerThan installed: String) -> Bool {
    func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        return parts.compactMap(\.self)
    }
    guard let lhs = numbers(candidate), let rhs = numbers(installed) else { return false }
    for index in 0 ..< max(lhs.count, rhs.count) {
        let left = index < lhs.count ? lhs[index] : 0
        let right = index < rhs.count ? rhs[index] : 0
        if left != right {
            return left > right
        }
    }
    return false
}

// The shipped checkers compare CFBundleShortVersionString alone.
check(shippedIsVersion("1.6.43", newerThan: "1.6.42"), "a shipped 1.6.42 checker sees v1.6.43 as newer: the way across")
check(shippedIsVersion("1.6.43", newerThan: "1.6.41"), "and so does a shipped 1.6.41 one")
check(
    !shippedIsVersion("1.6.43-456", newerThan: "1.6.42"),
    "a shipped 1.6.42 checker does not see 1.6.43-456 (it reports up to date)"
)
check(!shippedIsVersion("1.6.43-456", newerThan: "1.6.41"), "a shipped 1.6.41 checker does not see it either")
check(!shippedIsVersion("1.6.44-1", newerThan: "1.6.42"), "nor a later marketing version tagged with its build")

exit(failures == 0 ? 0 : 1)
