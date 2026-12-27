import CoreGraphics
import Testing

@testable import RafikiKit

@Suite struct TranscriptScrollTests {
    private let bottom = TranscriptScroll(
        visibleBottom: 1000, viewportHeight: 600, contentHeight: 1000)

    @Test func scrollingUpStopsFollowing() {
        var up = bottom
        up.visibleBottom = 800
        #expect(!TranscriptScroll.follows(true, from: bottom, to: up))
    }

    @Test func theKeyboardKeepsFollowing() {
        var small = bottom
        small.viewportHeight = 300
        small.visibleBottom = 700
        #expect(TranscriptScroll.follows(true, from: bottom, to: small))
        #expect(!TranscriptScroll.follows(false, from: bottom, to: small))
    }

    @Test func aNewMessageKeepsFollowing() {
        var longer = bottom
        longer.contentHeight = 1400
        #expect(TranscriptScroll.follows(true, from: bottom, to: longer))
        #expect(!TranscriptScroll.follows(false, from: bottom, to: longer))
    }

    @Test func reachingTheBottomFollowsAgain() {
        var up = bottom
        up.visibleBottom = 800
        #expect(TranscriptScroll.follows(false, from: up, to: bottom))
    }

    @Test func theWayBackIsOfferedAwayFromTheBottom() {
        func at(_ bottom: CGFloat) -> TranscriptScroll {
            TranscriptScroll(visibleBottom: bottom, viewportHeight: 500, contentHeight: 3000)
        }
        #expect(!at(3000).isAway(following: false))
        #expect(at(2900).isAway(following: false))
        #expect(!at(2900).isAway(following: true))
        #expect(at(1000).isAway(following: true))
    }
}
