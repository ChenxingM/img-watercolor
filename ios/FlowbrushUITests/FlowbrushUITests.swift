import XCTest

/// End-to-end smoke test: pick a photo, wait for the painting, exercise the
/// parameter sheet, pipeline inspector, replay, and save. Screenshots are
/// attached at every state so a headless run doubles as a visual review.
final class FlowbrushUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testFullFlow() throws {
        let app = XCUIApplication()
        app.launch()
        snap(app, "01-empty-state")

        // The bundled sample skips the PhotosPicker: its remote (out-of-process)
        // UI hangs on cold simulator boots and isn't ours to test anyway.
        app.buttons["try-sample"].tap()
        snap(app, "02-sample-loaded")

        // Rendering is done when the save button becomes enabled.
        let save = app.buttons["save-button"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: save)
        waitForExpectations(timeout: 90)
        snap(app, "03-editor-done")

        // Parameter sheet at medium detent; canvas stays visible above it.
        app.buttons["adjust-button"].tap()
        XCTAssertTrue(app.buttons["params-done"].waitForExistence(timeout: 5))
        snap(app, "04-params-sheet")
        app.buttons["params-done"].tap()

        // Preset switch triggers a full re-render.
        let sketch = app.buttons["Sketch"]
        if sketch.waitForExistence(timeout: 3) {
            sketch.tap()
            expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: save)
            waitForExpectations(timeout: 90)
            snap(app, "05-preset-sketch")
        }

        // Pipeline inspector grid + one stage page.
        app.buttons["stages-button"].tap()
        XCTAssertTrue(app.buttons["stages-done"].firstMatch.waitForExistence(timeout: 5))
        snap(app, "06-stages-grid")
        let firstCard = app.scrollViews.buttons.firstMatch
        if firstCard.exists {
            firstCard.tap()
            snap(app, "07-stage-detail")

            // Save the intermediate stage image; the button flips to a
            // checkmark (accessibility value "saved") on success.
            let stageSave = app.buttons["stage-save"]
            XCTAssertTrue(stageSave.waitForExistence(timeout: 5))
            stageSave.tap()
            let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
            var stageSaved = false
            for _ in 0..<60 {
                if stageSave.value as? String == "saved" {
                    stageSaved = true
                    break
                }
                if alert.exists { allowPhotoPermission(alert) }
                usleep(500_000)
            }
            XCTAssertTrue(stageSaved, "stage save confirmation did not appear")
            snap(app, "07b-stage-saved")
        }
        app.buttons["stages-done"].firstMatch.tap()

        // Replay: canvas repaints stroke by stroke.
        let replay = app.buttons["replay-button"]
        if replay.exists && replay.isEnabled {
            replay.tap()
            snap(app, "08-replay")
            if replay.isEnabled { replay.tap() }
        }

        // Save: on a fresh device the add-only photo permission alert appears
        // first. The saved badge is transient, so poll for badge and alert in
        // one loop instead of waiting on them sequentially.
        save.tap()
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        let badge = app.descendants(matching: .any).matching(identifier: "saved-badge").firstMatch
        var sawBadge = false
        for _ in 0..<120 {
            if badge.exists {
                sawBadge = true
                break
            }
            if alert.exists { allowPhotoPermission(alert) }
            usleep(500_000)
        }
        snap(app, "09-saved")
        XCTAssertTrue(sawBadge, "saved badge did not appear")
    }

    private func allowPhotoPermission(_ alert: XCUIElement) {
        // Alert language follows the system locale; the "allow" action is
        // whichever button is not the leading "don't allow".
        let allow = alert.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] '允许' AND NOT label BEGINSWITH '不'")).firstMatch
        if allow.exists {
            allow.tap()
        } else if alert.buttons.count > 1 {
            alert.buttons.element(boundBy: 1).tap()
        }
    }

    @MainActor
    private func snap(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
