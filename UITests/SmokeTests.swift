import XCTest

/// Runs on a new simulator that UITests/run.sh has filled with samples from 2024, next to the simulator's own photos in
/// other months: photos of January 20-21 (two pairs of copies, and one that only looks like a copy), February 10, March
/// 11-13 and July 14-16, screenshots of May 21-22, videos of March 15-16.
/// Deleting is permanent there, so each test deletes only what no other test uses: `testDeletingFromTheBin` in July,
/// `testDuplicates` in January, `testScreenshots` the screenshots, `testVideos` the videos and the photo of February. That
/// way the tests can run in any order.
@MainActor
final class SmokeTests: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// What was on the screen when a test failed, as a picture and as the element tree.
    override func tearDown() async throws {
        guard let testRun, testRun.totalFailureCount > 0 else { return }
        let test = name.filter(\.isLetter)
        screenshot("failed-\(test)")
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "failed-\(test)-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }

    func testReviewingAMonthAndReopeningTheApp() {
        launch("--fresh-progress")
        expect("month-2024-03", value: "0 of 3 reviewed")
        expect("month-2024-07", value: "0 of ? reviewed")    // 2 or 3: the other test deletes one
        expect("home-bin", value: "0 items")
        screenshot("01-home")

        expect("month-2024-03").tap()
        expectDeck(left: 3, card: "March 13")
        let undo = element("deck-undo")
        XCTAssertFalse(undo.isEnabled, "There's nothing to undo yet")
        screenshot("02-deck")

        swipeCard(from: 0.8, to: 0.2, screenshotWhileHeld: "03-deck-swiping-left")
        expectDeck(left: 2, card: "March 12")
        XCTAssertTrue(undo.isEnabled)
        screenshot("04-deck-after-swipe")

        // Swiping right also means "go back": on iOS 26 from anywhere on the screen, before that from its left edge.
        for start in [0.3, 0.01] {
            swipeCard(from: start, to: start + 0.6)
            XCTAssertFalse(element("home-bin").waitForExistence(timeout: 2), "Swiping right from \(start) went back to Home")
            expectDeck(left: 1, card: "March 11")
            undo.tap()
            expectDeck(left: 2, card: "March 12")
        }
        undo.tap()
        expectDeck(left: 3, card: "March 13")
        XCTAssertFalse(undo.isEnabled, "Every decision is undone")

        // From here on nothing is undone unless it's decided again, so the bin and the counts show what each swipe and
        // each button really did.
        swipeCard(from: 0.8, to: 0.2)
        expectDeck(left: 2, card: "March 12")
        expect("deck-delete").tap()
        expectDeck(left: 1, card: "March 11")
        expect("deck-back").tap()
        expect("month-2024-03", value: "2 of 3 reviewed")
        expect("home-bin", value: "2 photos").tap()
        expect("bin-rescue", label: "Keep photo from March 13, 2024*").tap()
        expect("bin-delete", label: "Delete 1 photo")
        leaveBin()
        expect("month-2024-03", value: "2 of 3 reviewed")
        expect("home-bin", value: "1 photo")

        app.terminate()
        launch()
        expect("month-2024-03", value: "2 of 3 reviewed")
        expect("home-bin", value: "1 photo")
        screenshot("05-home-reopened")

        expect("month-2024-03").tap()
        expectDeck(left: 1, card: "March 11")
        XCTAssertFalse(undo.isEnabled, "Undo only goes back to when the deck was opened")
        screenshot("06-deck-last-photo")
        swipeCard(from: 0.3, to: 0.9)
        expect("deck-finished")
        XCTAssertFalse(element("deck-delete").isEnabled)
        XCTAssertFalse(element("deck-keep").isEnabled)
        screenshot("07-deck-finished")

        expect("deck-open-bin").tap()
        expectPhoto("bin-cell", "March 12")
        expect("bin-delete", label: "Delete 1 photo")
        leaveBin()
        expect("deck-finished")
        undo.tap()
        expectDeck(left: 1, card: "March 11")
        expect("deck-keep").tap()
        expect("deck-finished")
        expect("deck-back").tap()
        expect("month-2024-03", value: "3 of 3 reviewed")
        expect("home-bin", value: "1 photo")
    }

    func testDeletingFromTheBin() {
        launch("--fresh-progress")
        expect("month-2024-03", value: "0 of 3 reviewed")
        expect("month-2024-07", value: "0 of 3 reviewed")
        expect("home-bin", value: "0 items").tap()
        expect("bin-empty")
        XCTAssertFalse(element("bin-delete").exists, "An empty bin has nothing to delete")
        screenshot("11-bin-empty")
        leaveBin()

        expect("month-2024-07").tap()
        expectDeck(left: 3, card: "July 16")
        expect("deck-delete").tap()
        expectDeck(left: 2, card: "July 15")
        expect("deck-delete").tap()
        expectDeck(left: 1, card: "July 14")
        expect("deck-back").tap()
        expect("month-2024-07", value: "2 of 3 reviewed")
        expect("home-bin", value: "2 photos").tap()
        expectPhoto("bin-cell", "July 16")
        expectPhoto("bin-cell", "July 15")
        expect("bin-explanation")
        expect("bin-delete", label: "Delete 2 photos")
        screenshot("12-bin")

        expect("bin-rescue", label: "Keep photo from July 16, 2024*").tap()
        let delete = expect("bin-delete", label: "Delete 1 photo")
        tapDeleteThenDontAllow(screenshot: "13-delete-dialog")
        expectPhoto("bin-cell", "July 15")
        screenshot("14-bin-after-dont-allow")

        delete.tap()
        answerDeleteDialog(allow: true, screenshot: "15-delete-dialog-again")
        expect("bin-empty", timeout: 60)
        leaveBin()
        // With the bin empty, one photo gone and one still reviewed, it was the marked one that went, not the rescued one.
        expect("month-2024-07", value: "1 of 2 reviewed")
        expect("month-2024-03", value: "0 of 3 reviewed")
        expect("home-bin", value: "0 items")
        screenshot("16-home-after-delete")
    }

    /// Exact copies are found here as on an iPhone. How photos look can't be compared in the simulator, so there are no
    /// similar shots. Photos 8 and 9 are there twice. Another photo 8 has the same date, size and beginning as those two, but
    /// it says "not a copy" at the bottom.
    func testDuplicates() {
        launch("--fresh-progress")
        expect("month-2024-01", value: "0 of 5 reviewed", hint: """
            If it's 0 of 3, this simulator keeps two identical files as one photo. Then the list that run.sh printed before the \
            tests has only three photos of January 2024, and exact copies can't be tested here.
            """)
        expect("home-duplicates", value: "Exact copies and similar shots").tap()
        screenshot("41-duplicates-scanning")    // or already the first group
        cancelScanIfInTime()

        expect("duplicates-left", timeout: 120)
        goingOnAfterFailures {
            expect("duplicates-only-exact", hint: """
                So the app trusts the fingerprints here. Either the check in Fingerprinter doesn't work, or this simulator makes \
                real ones: see "UI tests" in docs/ARCHITECTURE.md.
                """)
            XCTAssertFalse(element("duplicates-unchecked").exists, "All files are here, so every photo can be checked")
        }
        expectPair("January 21", left: "2 groups left", keeping: 1)
        screenshot("42-duplicates-pair")

        // Another keeper can be chosen with a tap on the photo or on its button. Neither that nor leaving marks anything.
        app.descendants(matching: .any).matching(identifier: "duplicates-photo").element(boundBy: 1).tap()
        expectPair("January 21", left: "2 groups left", keeping: 2)
        screenshot("43-duplicates-other-keeper")
        leaveDuplicates()
        expect("home-bin", value: "0 items")
        expect("home-duplicates", value: "Scan finished").tap()
        expectPair("January 21", left: "2 groups left", keeping: 1)
        app.buttons.matching(identifier: "duplicates-keep").element(boundBy: 1).tap()
        expectPair("January 21", left: "2 groups left", keeping: 2)
        tapOnceEnabled("duplicates-accept")

        expectPair("January 20", left: "1 group left", keeping: 1)
        tapOnceEnabled("duplicates-skip")
        expect("duplicates-done")
        screenshot("44-duplicates-done")
        expect("duplicates-open-bin").tap()
        expectPhoto("bin-cell", "January 21")
        expect("bin-delete", label: "Delete 1 photo")
        leaveBin()
        expect("duplicates-done")

        // One photo 8 is marked and one is kept. The skipped pair isn't decided.
        app.terminate()
        launch()
        expect("month-2024-01", value: "2 of 5 reviewed")
        expect("home-bin", value: "1 photo")

        // A new scan offers the skipped pair again, but not the accepted one. With both accepted there's nothing left.
        expect("home-duplicates").tap()
        expect("duplicates-left", timeout: 120)
        expectPair("January 20", left: "1 group left", keeping: 1)
        tapOnceEnabled("duplicates-accept")
        expect("duplicates-done")
        expect("duplicates-start").tap()
        expect("duplicates-none", timeout: 120)
        screenshot("45-duplicates-none")
        leaveDuplicates()

        expect("home-bin", value: "2 photos").tap()
        expect("bin-rescue", label: "Keep photo from January 21, 2024*").tap()
        expectPhoto("bin-cell", "January 20")
        expect("bin-delete", label: "Delete 1 photo").tap()
        answerDeleteDialog(allow: true, screenshot: "46-delete-dialog-duplicate")
        expect("bin-empty", timeout: 60)
        leaveBin()
        // Of five photos only the marked 9 is gone. Both copies of 8 and the other 9 are kept, so the one that's left to
        // review was never in a group. The screenshot has to say "not a copy".
        expect("month-2024-01", value: "3 of 4 reviewed").tap()
        expectDeck(left: 1, card: "January 21")
        screenshot("47-deck-not-a-copy")
    }

    /// Everything here depends on the simulator treating the two PNGs as screenshots, so no other test does.
    func testScreenshots() {
        func expectBothPiles(_ value: String, line: UInt = #line) {
            expect("month-2024-05", value: value, line: line)
            expect("pile-screenshots", value: value, line: line)
        }
        launch("--fresh-progress")
        expect("pile-screenshots", value: "0 of 2 reviewed", hint: """
            If it's 0 items, this simulator doesn't treat the sample PNGs as screenshots, as earlier ones did because of their \
            EXIF UserComment. Then the list that run.sh printed before the tests doesn't show ZKINDSUBTYPE 10 for them.
            """)
        expect("month-2024-05", value: "0 of 2 reviewed")

        expect("month-2024-05").tap()
        expectDeck(left: 2, card: "May 22", kind: "screenshot")
        screenshot("21-deck-screenshot")
        expect("deck-delete").tap()
        expectDeck(left: 1, card: "May 21", kind: "screenshot")
        expect("deck-back").tap()
        expectBothPiles("1 of 2 reviewed")
        expect("home-bin", value: "1 photo")    // once, although it's in two piles
        screenshot("22-home-screenshot-decided")

        // Only the other one is offered in Screenshots. Decided and undone there, it's undone in May too.
        expect("pile-screenshots").tap()
        expectDeck(left: 1, card: "May 21", kind: "screenshot")
        expect("deck-keep").tap()
        expect("deck-finished")
        expect("deck-undo").tap()
        expectDeck(left: 1, card: "May 21", kind: "screenshot")
        expect("deck-back").tap()
        expectBothPiles("1 of 2 reviewed")
        expect("pile-screenshots").tap()
        expect("deck-keep").tap()
        expect("deck-finished")
        expect("deck-back").tap()
        expectBothPiles("2 of 2 reviewed")

        // Rescued means kept, so it stays reviewed in both.
        expect("home-bin", value: "1 photo").tap()
        expectPhoto("bin-cell", "May 22", kind: "screenshot")
        expect("bin-delete", label: "Delete 1 photo")
        expect("bin-rescue", label: "Keep screenshot from May 22, 2024*").tap()
        expect("bin-empty")
        leaveBin()
        expectBothPiles("2 of 2 reviewed")
        expect("home-bin", value: "0 items")

        // Deleted in one pile, they're gone from both.
        launch("--fresh-progress")
        expect("pile-screenshots", value: "0 of 2 reviewed").tap()
        expectDeck(left: 2, card: "May 22", kind: "screenshot")
        expect("deck-delete").tap()
        expectDeck(left: 1, card: "May 21", kind: "screenshot")
        expect("deck-delete").tap()
        expect("deck-open-bin").tap()
        expect("bin-delete", label: "Delete 2 photos").tap()
        answerDeleteDialog(allow: true, screenshot: "23-delete-dialog-screenshots")
        expect("bin-empty", timeout: 60)
        leaveBin()
        expect("deck-empty", label: "No screenshots")
        XCTAssertFalse(element("deck-finished").exists, "An empty pile isn't \"All done\"")
        screenshot("24-deck-no-screenshots")
        expect("deck-back").tap()
        expect("pile-screenshots", value: "0 items")
        expect("month-2024-03")    // the next month, so May would be on the screen too
        XCTAssertFalse(element("month-2024-05").exists, "The screenshots of May are still there")
    }

    /// What's checked about the sound is the button's label, so what the app believes. Whether the player is really muted,
    /// XCUITest can't tell.
    func testVideos() {
        launch("--fresh-progress")
        expect("pile-videos", value: "0 of 2 reviewed")
        expect("month-2024-03", value: "0 of 3 reviewed")    // the videos are from March too, but months don't count them

        // A photo to share the bin with the videos
        expect("month-2024-02").tap()
        expectDeck(left: 1, card: "February 10")
        expect("deck-delete").tap()
        expect("deck-finished")
        expect("deck-back").tap()

        expect("pile-videos").tap()
        var plays = false
        goingOnAfterFailures {
            // The date shows that March really has videos. The sizes are those of the files in UITests/Fixtures.
            expectDeck(left: 2, card: "March 16", kind: "video", hint: "Maybe the simulator didn't keep the video's date.")
            expect("deck-size", label: "*78 ?B")
            plays = topVideoPlays(screenshot: "31-deck-video", otherwise: "This Mac may not be able to play video.")
            if plays {
                expect("deck-sound", label: "Turn sound on", hint: "A video has to start muted.").tap()
                expect("deck-sound", label: "Turn sound off", hint: "The button didn't turn the sound on.")
                _ = topVideoPlays(
                    screenshot: "32-deck-video-sound-on",
                    otherwise: "It did play while it was muted, so this Mac may have no sound output."
                )
                expect("deck-sound").tap()
                expect("deck-sound", label: "Turn sound on", hint: "The button didn't turn the sound off.")
                _ = topVideoPlays(otherwise: "It stopped when its sound was turned off.")
                expect("deck-sound").tap()
                expect("deck-sound", label: "Turn sound off", hint: "The button didn't turn the sound on again.")
            }
        }

        // Leaving with the sound on decides nothing, and the same video comes back muted.
        expect("deck-back").tap()
        expect("pile-videos", value: "0 of 2 reviewed").tap()
        goingOnAfterFailures {
            expectDeck(left: 2, card: "March 16", kind: "video")
            if plays && topVideoPlays(otherwise: "It did play before the deck was closed with the sound on.") {
                expect("deck-sound", label: "Turn sound on", hint: "In a reopened deck a video has to start muted.").tap()
                expect("deck-sound", label: "Turn sound off", hint: "The button didn't turn the sound on.")
            }
        }

        // The sound was on, but the next video is muted, and so is the same one when Undo brings it back.
        swipeCard(from: 0.8, to: 0.2)
        expectDeck(left: 1, card: "March 15", kind: "video")
        goingOnAfterFailures {
            expect("deck-size", label: "*72 ?B")
            if plays { expect("deck-sound", label: "Turn sound on", hint: "The next video has to start muted.") }
        }
        screenshot("33-deck-next-video")
        expect("deck-undo").tap()
        expectDeck(left: 2, card: "March 16", kind: "video")
        if plays { expect("deck-sound", label: "Turn sound on", hint: "After Undo a video has to start muted.") }
        expect("deck-delete").tap()
        expectDeck(left: 1, card: "March 15", kind: "video")
        expect("deck-delete").tap()
        expect("deck-finished")
        XCTAssertTrue(element("deck-sound").waitForNonExistence(timeout: 10), "There's no video left to play")

        expect("deck-open-bin").tap()
        expectPhoto("bin-cell", "March 16", kind: "video")
        expectPhoto("bin-cell", "March 15", kind: "video")
        expectPhoto("bin-cell", "February 10")
        expect("bin-delete", label: "Delete 1 photo and 2 videos")
        screenshot("34-bin-photo-and-videos")
        expect("bin-rescue", label: "Keep video from March 15, 2024*").tap()
        expect("bin-delete", label: "Delete 1 photo and 1 video")
        tapDeleteThenDontAllow(screenshot: "35-delete-dialog-photo-and-video")
        expectPhoto("bin-cell", "March 16", kind: "video")
        expectPhoto("bin-cell", "February 10")
        expect("bin-delete", label: "Delete 1 photo and 1 video")
        leaveBin()

        // Undo takes back the rescued one's decision, so it can be marked again.
        expect("deck-undo").tap()
        expectDeck(left: 1, card: "March 15", kind: "video")
        expect("deck-delete").tap()
        expect("deck-finished")
        expect("deck-back").tap()
        expect("pile-videos", value: "2 of 2 reviewed")
        expect("month-2024-03", value: "0 of 3 reviewed")
        expect("home-bin", value: "1 photo and 2 videos")

        app.terminate()
        launch()
        expect("pile-videos", value: "2 of 2 reviewed")
        expect("home-bin", value: "1 photo and 2 videos").tap()
        expect("bin-delete", label: "Delete 1 photo and 2 videos").tap()
        answerDeleteDialog(allow: true, screenshot: "36-delete-dialog-all")
        // One answer emptied the bin, so Apple asked once for the photo and the videos together.
        expect("bin-empty", timeout: 60)
        leaveBin()
        expect("home-bin", value: "0 items")
        expect("month-2024-03", value: "0 of 3 reviewed")
        expect("month-2024-01")    // the next month, so February would be on the screen too
        XCTAssertFalse(element("month-2024-02").exists, "The photo of February is still there")
        expect("pile-videos").tap()
        expect("deck-empty", label: "No videos")
        XCTAssertFalse(element("deck-finished").exists, "An empty pile isn't \"All done\"")
        screenshot("37-deck-no-videos")
    }

    // MARK: Steps

    /// Opens the app and waits for Home with both sample months. Only the first launch on a simulator asks for photo access.
    private func launch(_ arguments: String...) {
        app.launchArguments = arguments
        app.launch()
        let first = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'home-bin' OR identifier == 'home-not-asked'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 120), "The app shows neither Home nor that it needs photo access")
        if element("home-not-asked").exists { allowPhotoAccess() }
        XCTAssertTrue(isThere(element("home-bin"), timeout: 120), "Home doesn't show its rows")
        for id in ["month-2024-03", "month-2024-07"] {
            scrollHome(to: id)
            if isThere(element(id), timeout: 30) { continue }
            let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'month-'")).allElementsBoundByIndex
            XCTFail("""
                No \(id). Maybe the simulator didn't keep the dates of the sample photos. \
                It has \(rows.map { "\($0.identifier) (\($0.value ?? ""))" })
                """)
        }
    }

    /// Apple's question belongs to SpringBoard and covers the app.
    private func allowPhotoAccess() {
        let allow = springboard.buttons["Allow Full Access"].firstMatch
        let isAsking = allow.waitForExistence(timeout: 60)
        screenshot("00-photo-access")
        guard isAsking else {
            return XCTFail("SpringBoard has no \"Allow Full Access\" button:\n\(springboard.debugDescription)")
        }
        allow.tap()
    }

    /// A List has only the rows near the screen, so this looks for one further down and further up. The months come last.
    private func scrollHome(to id: String) {
        let row = element(id)
        let isMonth = id.hasPrefix("month-")
        for goesDown in [isMonth, isMonth, !isMonth, !isMonth] where !(row.exists && row.isHittable) {
            if goesDown { app.swipeUp() } else { app.swipeDown() }
        }
    }

    /// Drags the top card between two points given as fractions of its width. The screenshot is taken by a timer, because
    /// XCUITest only returns once the finger is up. If timers don't run during a drag, that screenshot is missing.
    private func swipeCard(from start: Double, to end: Double, screenshotWhileHeld shot: String? = nil) {
        let card = expect("deck-card")
        // ponytail: assumes the drag starts within 5 seconds of the call. If the picture shows no drag, hold longer.
        let timer = shot.map { shot in
            Timer(timeInterval: 6, repeats: false) { [self] _ in
                MainActor.assumeIsolated { screenshot(shot) }
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        card.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.5)),
            withVelocity: .default,
            thenHoldForDuration: shot == nil ? 0 : 8
        )
        timer?.invalidate()
    }

    /// For what may fail on a CI Mac only. The test still fails, but not before it has checked the rest.
    private func goingOnAfterFailures(_ checks: () -> Void) {
        continueAfterFailure = true
        checks()
        continueAfterFailure = false
    }

    /// Whether the top video plays without a tap: it has its sound button, and its picture changes again and again. Where it
    /// gets stuck tells the app's mistakes from what this Mac can't do.
    private func topVideoPlays(screenshot name: String? = nil, otherwise hint: String, line: UInt = #line) -> Bool {
        defer { if let name { screenshot(name) } }
        guard element("deck-sound").waitForExistence(timeout: 60) else {
            let problem = if element("deck-video-error").exists {
                "The card says that the video couldn't be loaded, so Photos gave the app nothing it can play. \(hint)"
            } else if element("deck-play").exists {
                "The card has a play button, so this simulator has Auto-Play Video Previews off or Reduce Motion on."
            } else {
                "The video didn't start: after a minute its card has no sound button and no error."
            }
            XCTFail(problem, line: line)
            return false
        }
        // The samples look different in every frame. Six pictures, because loading alone changes the card a few times.
        var pictures: Set<Data> = []
        let end = Date(timeIntervalSinceNow: 60)
        while pictures.count < 6, Date() < end { pictures.insert(element("deck-card").screenshot().pngRepresentation) }
        guard pictures.count == 6 else {
            XCTFail("The app says that the video plays, but its picture stands still. \(hint)", line: line)
            return false
        }
        return true
    }

    private func tapDeleteThenDontAllow(screenshot name: String) {
        let delete = expect("bin-delete")
        delete.tap()
        answerDeleteDialog(allow: false, screenshot: name)
        XCTAssertTrue(delete.wait(for: \.isEnabled, toEqual: true, timeout: 60), "The app still waits for Photos")
        let alert = app.alerts.firstMatch
        if alert.waitForExistence(timeout: 5) {
            XCTFail("Don't Allow was shown as an error: \(alert.staticTexts.allElementsBoundByIndex.map { $0.label })")
        }
    }

    private func leaveBin() {
        app.navigationBars["Review Bin"].buttons.firstMatch.tap()
    }

    private func leaveDuplicates() {
        app.navigationBars["Duplicates"].buttons.firstMatch.tap()
    }

    /// Cancels the scan and starts another one. The scan of so few photos may be over before the tap. Then this checks
    /// nothing, and there's no picture of the cancelled scan. Either way a scan or its result is on the screen afterwards.
    private func cancelScanIfInTime() {
        let cancel = element("duplicates-cancel")
        // `cancel.tap()` would fail if the button went away meanwhile, so this taps the place where it was.
        guard cancel.exists, let frame = try? cancel.snapshot().frame else { return }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "Cancel was tapped, but the scan goes on")
        if element("duplicates-start").waitForExistence(timeout: 5) {
            screenshot("48-duplicates-cancelled")
            expect("duplicates-start").tap()
        } else {
            // Too late, so the tap may have hit something of the first group.
            launch("--fresh-progress")
            expect("home-duplicates").tap()
        }
    }

    /// Accept and Skip are off for the first half second of each group.
    private func tapOnceEnabled(_ id: String, line: UInt = #line) {
        let button = expect(id, line: line)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 30), "\(id) stays off", line: line)
        button.tap()
    }

    /// Answers Apple's question before a deletion. Which process shows it and what its buttons say isn't documented, so this
    /// looks in SpringBoard and in the app, and taps only labels it knows. The app's own Delete button is left out.
    private func answerDeleteDialog(allow: Bool, screenshot name: String) {
        let yes = NSPredicate(
            format: "label MATCHES[c] %@ AND NOT identifier BEGINSWITH 'bin-'",
            "allow|delete( (\\d+|this|these))?( (photo|video|item)s?)?"
        )
        let no = NSPredicate(format: "label MATCHES[c] %@", "don.t (allow|delete)|cancel")
        var host: XCUIApplication?
        for _ in 0..<30 where host == nil {
            host = [springboard, app].first {
                $0.buttons.matching(no).firstMatch.waitForExistence(timeout: 1) && $0.buttons.matching(yes).firstMatch.exists
            }
        }
        screenshot(name)
        guard let host else {
            return XCTFail("""
                Apple's delete dialog isn't in SpringBoard or the app, or its buttons have other names.
                SpringBoard:
                \(springboard.debugDescription)
                App:
                \(app.debugDescription)
                """)
        }
        host.buttons.matching(allow ? yes : no).firstMatch.tap()
    }

    // MARK: Checks

    /// The element with this identifier and, if given, this label and value. `*` and `?` are wildcards in those two.
    private func element(_ id: String, label: String? = nil, value: String? = nil) -> XCUIElement {
        var conditions = [NSPredicate(format: "identifier == %@", id)]
        if let label { conditions.append(NSPredicate(format: "label LIKE %@", label)) }
        if let value { conditions.append(NSPredicate(format: "value LIKE %@", value)) }
        return app.descendants(matching: .any)
            .matching(NSCompoundPredicate(andPredicateWithSubpredicates: conditions)).firstMatch
    }

    /// Looks once before it waits, because XCTest waits at least a second, even for what's there already.
    private func isThere(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        element.exists || element.waitForExistence(timeout: timeout)
    }

    /// Waits for that element, and scrolls to it if it's a row of Home. The limits are long because a CI simulator can be very
    /// slow; they cost time only on failure.
    @discardableResult
    private func expect(
        _ id: String, label: String? = nil, value: String? = nil, hint: String = "", timeout: TimeInterval = 30,
        file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIElement {
        let match = element(id, label: label, value: value)
        if id.hasPrefix("home-") || id.hasPrefix("pile-") || id.hasPrefix("month-") { scrollHome(to: id) }
        if !isThere(match, timeout: timeout) {
            let wanted = [label, value].compactMap { $0 }.joined(separator: ", ")
            let seen = app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
                .map { "\($0.label), \($0.value ?? "")" }
            XCTFail("Expected \(id) \(wanted), found \(seen). \(hint)", file: file, line: line)
        }
        return match
    }

    private func expectDeck(
        left: Int, card day: String, kind: String = "photo", hint: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        expect("deck-left", label: "\(left) left", file: file, line: line)
        expectPhoto("deck-card", day, kind: kind, hint: hint, file: file, line: line)
    }

    /// The group on the screen has two photos of this day, and the first or second one is shown as the keeper.
    private func expectPair(_ day: String, left: String, keeping number: Int, line: UInt = #line) {
        expect("duplicates-left", label: left, line: line)
        expect("duplicates-kind", label: "Exact copies", line: line)
        expectPhoto("duplicates-photo", day, line: line)
        expect("duplicates-accept", label: "*Mark 1 photo for deletion", value: "Keeps number \(number)", line: line)
        let keepers = app.buttons.matching(identifier: "duplicates-keep").allElementsBoundByIndex.map { $0.isSelected }
        XCTAssertEqual(keepers, [number == 1, number == 2], "Which photos of the group are shown as the keeper", line: line)
    }

    /// Waits for every "deck-card", "bin-cell" or "duplicates-photo" of this day and for its picture, so that no screenshot
    /// shows a spinner. `kind` is "photo", "screenshot" or "video"; a video's picture is its still.
    private func expectPhoto(
        _ id: String, _ day: String, kind: String = "photo", hint: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let label = "\(kind) from \(day), 2024*"
        expect(id, label: label, hint: hint, file: file, line: line)
        let loading = element(id, label: label, value: "Loading")
        XCTAssertTrue(
            !loading.exists || loading.waitForNonExistence(timeout: 60),
            "\(id): the picture of \(day) is still loading after a minute", file: file, line: line
        )
        XCTAssertFalse(element(id, label: label, value: "?*").exists, "\(id): no picture of \(day)", file: file, line: line)
    }

    /// Saved to the "screenshots" artifact of the CI run: the only way to see the app without a Mac. It shows the whole
    /// screen, because Apple's dialog may not belong to the app. run.sh cuts names at the first underscore.
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
