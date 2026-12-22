import Foundation
import Testing
@testable import LiveDictation

struct CaptureExclusionTests {
    @Test func selfTest() {
        Self.main()
    }

    static func main() {
        let excluded = [
            "com.1password.1password",
            "com.agilebits.onepassword7",
            "com.apple.Passwords",
            "com.bitwarden.desktop",
            "com.apple.SecurityAgent",
        ]
        let kept = [
            "com.microsoft.teams2",
            "com.google.Chrome",
            "com.tinyspeck.slackmacgap",
            "com.apple.finder",
            "",
        ]
        for id in excluded where !CaptureExclusion.isExcluded(bundleID: id) {
            print("FAILED: should exclude \(id)"); Issue.record("self-test failed")
        }
        for id in kept where CaptureExclusion.isExcluded(bundleID: id) {
            print("FAILED: should keep \(id)"); Issue.record("self-test failed")
        }
        print("CaptureExclusionSelfTest passed")
    }
}
