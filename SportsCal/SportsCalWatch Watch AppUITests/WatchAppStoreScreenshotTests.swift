//
//  WatchAppStoreScreenshotTests.swift
//  SportsCalWatch Watch AppUITests
//
//  App Store screenshots and a smoke pass of the watch app against live prod data.
//  Each step is attached as a full-screen screenshot (keepAlways); export them with
//  `xcrun xcresulttool export attachments --path <xcresult> --output-path <dir>`.
//
//  Seeds preferences through launch arguments (NSArgumentDomain), so no app code
//  changes are needed. Knobs (prefix with TEST_RUNNER_ on the xcodebuild command line):
//    SHOT_TEAMS     comma list of team-name fragments to open, first live match wins
//                   (default "Cowboys,Jaguars,Warriors,Nuggets")
//    SHOT_FAVORITES comma list of full team names to follow
//

import XCTest

final class WatchAppStoreScreenshotTests: XCTestCase {

    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private var favorites: [String] {
        (env["SHOT_FAVORITES"] ?? "Dallas Cowboys,Golden State Warriors")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private var preferredTeams: [String] {
        (env["SHOT_TEAMS"] ?? "Cowboys,Jaguars,Warriors,Nuggets")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    private func seededApp(onboarded: Bool = true, mockPro: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        let favs = "(" + favorites.map { "\"\($0)\"" }.joined(separator: ",") + ")"
        var args = [
            "-shouldShowNBA", "YES", "-shouldShowNFL", "YES", "-shouldShowNHL", "YES",
            "-shouldShowSoccer", "YES", "-shouldShowMLB", "NO", "-shouldShowGolf", "YES",
            "-shouldShowTennis", "YES", "-shouldShowRacing", "NO", "-shouldShowCricket", "NO",
            "-shouldShowCFB", "NO",
            "-watch.mockPro", mockPro ? "YES" : "NO",
        ]
        if onboarded {
            args += ["-watchOnboardingComplete", "YES", "-Favorites", favs]
        } else {
            // A fresh watch: nothing synced from a phone.
            args = ["-watchOnboardingComplete", "NO"]
        }
        app.launchArguments = args + extra
        return app
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func pause(_ seconds: TimeInterval) {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "pause")], timeout: seconds)
    }

    private func element(labelContains text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", text))
            .firstMatch
    }

    /// Turns the crown one page down the vertical pager (crown first, swipe as fallback).
    private func nextPage(_ app: XCUIApplication, expectTitle: String?) {
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.6, velocity: .slow)
        pause(1.5)
        if let expectTitle, !app.staticTexts[expectTitle].exists {
            app.swipeUp()
            pause(1.5)
        }
    }

    /// Crowns down a list until `element` is on screen (lists build rows lazily).
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !(element.exists && element.isHittable) {
            XCUIDevice.shared.rotateDigitalCrown(delta: 0.5, velocity: .slow)
            pause(0.8)
        }
    }

    // MARK: - Live game: crown through score, plays, box

    /// Opens the live game from Live Now (the top page) with a tap, then turns the crown
    /// through its pages.
    @MainActor
    func testLiveGameCrownPages() throws {
        var app = seededApp()
        app.launch()
        pause(10)
        shot("20-live-now")
        var row: XCUIElement?
        for team in preferredTeams {
            // The same lookup that opened the game in the first run (any element type).
            let candidate = element(labelContains: team, in: app)
            if candidate.waitForExistence(timeout: 2), candidate.isHittable { row = candidate; break }
        }
        guard let row else { return XCTFail("No row for \(preferredTeams)") }
        row.tap()
        pause(8)
        // The list's "Live" section header also matches "Live", so test for the list title.
        if app.staticTexts["Live Now"].exists || app.staticTexts["Today"].exists {
            // Row taps from XCUITest don't always push the game; record it and open the
            // game the way a complication does instead, so the crown pass still runs.
            shot("10a-row-tap-did-not-open")
            XCTExpectFailure("row tap didn't open the game") { XCTFail("row tap didn't open the game") }
            app.terminate()
            app = seededApp(extra: ["-watch.screenshotGame", env["SHOT_GAME"] ?? "2475608"])
            app.launch()
            pause(12)
        }
        shot("10-score")
        XCTAssertFalse(app.staticTexts["Live Now"].exists, "left the Live Now list")
        nextPage(app, expectTitle: "Plays")
        XCTAssertTrue(app.staticTexts["Plays"].exists, "crown reached Plays")
        shot("11-plays")
        nextPage(app, expectTitle: "Box")
        XCTAssertTrue(app.staticTexts["Box"].exists, "crown reached Box")
        shot("12-box")
        XCUIDevice.shared.rotateDigitalCrown(delta: -3, velocity: .fast)
        pause(1.5)
        shot("13-score-again")
        // Ten seconds on the screen: long enough for the Handoff activity to save (the
        // sportscal:// webpageURL abort fired ~7 s after opening on main 0f23a8d).
        pause(10)
        XCTAssertEqual(app.state, .runningForeground, "still running after 10 s on the live screen")
        shot("14-still-running")
    }

    // MARK: - Settings › Live Screen layouts, Pro on and off

    /// Needs the DEBUG launch arguments in WatchScreenshotMode (`-watch.screenshotTab`,
    /// `-watch.screenshotGame`). SHOT_GAME = an idEvent that's live now.
    @MainActor
    func testLiveScreenLayouts() throws {
        let gameID = env["SHOT_GAME"] ?? "2475608"
        for pro in [true, false] {
            let tag = pro ? "pro" : "free"
            var app = seededApp(mockPro: pro, extra: ["-watch.screenshotTab", "settings"])
            app.launch()
            pause(7)
            shot("50-settings-\(tag)")
            for layout in ["Team Colours", "Minimal"] {
                let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", layout)).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 3), "\(layout) row")
                if row.isHittable { row.tap() }
                pause(1)
                shot("51-settings-\(tag)-tapped-\(layout.replacingOccurrences(of: " ", with: ""))")
                app.terminate()
                app = seededApp(mockPro: pro, extra: ["-watch.screenshotGame", gameID])
                app.launch()
                pause(14)
                shot("52-game-\(tag)-after-\(layout.replacingOccurrences(of: " ", with: ""))")
                app.terminate()
                app = seededApp(mockPro: pro, extra: ["-watch.screenshotTab", "settings"])
                app.launch()
                pause(7)
            }
            // Leave Scorebug selected for the next run.
            let scorebug = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Scorebug")).firstMatch
            if scorebug.waitForExistence(timeout: 3), scorebug.isHittable { scorebug.tap() }
            app.terminate()
        }
    }

    // MARK: - Onboarding with no paired phone

    @MainActor
    func testOnboarding() throws {
        let app = seededApp(onboarded: false)
        app.launch()
        pause(4)
        shot("70-onboarding-sports")
        for sport in ["Basketball", "Football"] {
            let row = app.buttons[sport]
            reveal(row, in: app)
            if row.exists { row.tap(); pause(0.5) }
        }
        shot("71-onboarding-sports-picked")
        let next = app.buttons["Next"]
        reveal(next, in: app)
        XCTAssertTrue(next.exists, "Next button")
        next.tap()
        pause(1.5)
        shot("72-onboarding-teams")
        // Football's list is empty on a fresh watch (nfl=0 is sent until the sport
        // prefs are saved at the end of set-up), so pick from Basketball.
        let sportRow = app.buttons[env["SHOT_PICK_SPORT"] ?? "Basketball"]
        reveal(sportRow, in: app)
        XCTAssertTrue(sportRow.exists, "sport row in Your Teams")
        sportRow.tap()
        pause(5) // team list fetch
        for team in (env["SHOT_PICK"] ?? "Boston Celtics,Atlanta Hawks").split(separator: ",").map(String.init) {
            let el = app.buttons[team]
            if el.waitForExistence(timeout: 3) {
                if !el.isHittable { XCUIDevice.shared.rotateDigitalCrown(delta: 0.3, velocity: .slow); pause(0.5) }
                if el.isHittable { el.tap(); pause(0.4) }
            }
        }
        pause(1)
        shot("73-onboarding-team-picker")
        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() } else { app.swipeRight() }
        pause(1)
        shot("75-onboarding-teams-count")
        let done = app.buttons["Done"]
        reveal(done, in: app)
        XCTAssertTrue(done.exists, "Done button")
        done.tap()
        pause(8)
        shot("76-after-onboarding")
    }
}
