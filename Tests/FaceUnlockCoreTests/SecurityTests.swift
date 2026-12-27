import XCTest
@testable import FaceUnlockCore

final class MatchTrackerTests: XCTestCase {
    private let open: Float = 0.3, closed: Float = 0.1

    /// Feeds (score, eye openness) frames; nil is a frame without a usable face.
    private func passes(_ frames: [(Float, Float)?], blink: Bool, required: Int = 2) -> Bool {
        var t = MatchTracker(threshold: 0.65, requiredFrames: required, requireBlink: blink)
        for f in frames {
            guard let f else { t.lostFace(); continue }
            if t.feed(score: f.0, eyeOpenness: f.1) { return true }
        }
        return false
    }

    func testOwnerBlinks() {
        XCTAssertTrue(passes([(0.8, open), (0.8, open), (0.7, closed), (0.8, open), (0.8, open)], blink: true))
    }

    func testOwnerBlinksWithScoreDipWhileEyesAreClosed() {
        XCTAssertTrue(passes([(0.7, open), (0.5, closed), (0.7, open), (0.7, open)], blink: true))
    }

    func testStillPhotoFailsWhenBlinkIsRequired() {
        XCTAssertFalse(passes(Array(repeating: (0.8, open), count: 100), blink: true))
    }

    func testStrangersBlinkDoesNotCountForAPhoto() {
        let stranger: [(Float, Float)?] = [(0.1, open), (0.1, closed), (0.1, open)]
        let photo: [(Float, Float)?] = Array(repeating: (0.8, open), count: 50)
        XCTAssertFalse(passes(stranger + photo, blink: true))
        XCTAssertFalse(passes(stranger + [nil] + photo, blink: true))
        XCTAssertFalse(passes(photo + stranger + photo, blink: true))
    }

    func testBlinkIsForgottenWhenTheFaceDisappears() {
        let blink: [(Float, Float)?] = [(0.8, open), (0.8, closed), (0.8, open)]
        XCTAssertFalse(passes(blink + [nil] + Array(repeating: (0.8, open), count: 50), blink: true, required: 4))
    }

    func testWithoutBlinkOnlyConsecutiveMatchesCount() {
        XCTAssertTrue(passes([(0.7, open), (0.7, open), (0.7, open)], blink: false, required: 3))
        XCTAssertFalse(passes([(0.7, open), (0.7, open), (0.6, open), (0.7, open), nil, (0.7, open)], blink: false, required: 3))
    }

    func testSawFace() {
        var t = MatchTracker(threshold: 0.65, requiredFrames: 2, requireBlink: false)
        t.lostFace()
        XCTAssertFalse(t.sawFace)
        _ = t.feed(score: 0.1, eyeOpenness: nil)
        XCTAssertTrue(t.sawFace)
    }
}

final class HelperInputTests: XCTestCase {
    func testUserNames() {
        for good in ["louis", "louis-charlesgendron", "a.b_c", "_www"] { XCTAssertTrue(TemplateStore.isValidUser(good), good) }
        for bad in ["", "..", "../x", "a/b", "-rf", "a b", "a\n"] { XCTAssertFalse(TemplateStore.isValidUser(bad), bad) }
    }

    func testUnsafeFolderIsFound() {
        XCTAssertNil(SudoIntegration.unsafeFolder(above: "/usr/bin/true"))
        XCTAssertNotNil(SudoIntegration.unsafeFolder(above: NSTemporaryDirectory() + "x"))
    }

    func testApprovalTextIsOneShortLine() {
        XCTAssertEqual(SudoApproval.clean("rm\n\u{202E}x", 300), "rm  x")
        XCTAssertTrue(SudoApproval.clean(String(repeating: "a", count: 999), 300).hasSuffix("(shortened)"))
    }

    func testReadsAnotherProcessArguments() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["5"]
        try p.run()
        defer { p.terminate() }
        XCTAssertEqual(SudoApproval.arguments(of: p.processIdentifier).last, "5")
    }
}
