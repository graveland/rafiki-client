import RafikiSDK
import Testing

@testable import RafikiKit

@Suite struct BuildStampTests {
    @Test func readsTheStampedKeys() {
        let stamp = BuildStamp(info: [
            "CFBundleShortVersionString": "0.1", "CFBundleVersion": "7",
            "RafikiClientCommit": "abc1234", "RafikiCommit": "def5678",
        ])
        #expect(stamp.version == "0.1")
        #expect(stamp.release == "0.1")
        #expect(BuildStamp(info: ["RafikiClientRelease": "0.1-2"]).release == "0.1-2")
        #expect(stamp.build == "7")
        #expect(stamp.appCommit == "abc1234")
        #expect(stamp.rafikiCommit == "def5678")
        #expect(stamp.epoch == RafikiProtocol.epoch)
    }

    @Test func aMissingKeyIsUnknown() {
        #expect(BuildStamp(info: ["RafikiCommit": ""]).rafikiCommit == "unknown")
    }
}
