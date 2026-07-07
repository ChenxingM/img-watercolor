import XCTest

/// TEMPORARY verification test (not part of the suite's intent):
/// reproduces "tap Share while the nonmodal Adjust sheet is open".
final class TempShareWhileParamsTest: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testShareWhileParamsOpen() throws {
        let app = XCUIApplication()
        app.launch()

        app.buttons["try-sample"].tap()
        let save = app.buttons["save-button"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: save)
        waitForExpectations(timeout: 90)

        // Open the Adjust sheet (medium detent, background interactive).
        app.buttons["adjust-button"].tap()
        let paramsDone = app.buttons["params-done"]
        XCTAssertTrue(paramsDone.waitForExistence(timeout: 5))
        snap(app, "A-params-open")

        // Tap Share behind the sheet.
        let share = app.buttons["share-button"]
        NSLog("PROBE share exists=\(share.exists) enabled=\(share.isEnabled) hittable=\(share.isHittable)")
        guard share.isHittable else {
            NSLog("PROBE RESULT: share button NOT hittable while params sheet up")
            return
        }
        share.tap()
        snap(app, "B-share-tapped")

        // Poll up to 30 s: does a share sheet appear while Adjust stays up?
        let activity = app.otherElements["ActivityListView"].firstMatch
        var shareSheetWhileParamsUp = false
        var paramsDismissedItself = false
        for _ in 0..<60 {
            if activity.exists { shareSheetWhileParamsUp = true; break }
            if !paramsDone.exists { paramsDismissedItself = true; break }
            usleep(500_000)
        }
        snap(app, "C-after-wait")
        NSLog("PROBE RESULT: shareSheetWhileParamsUp=\(shareSheetWhileParamsUp) paramsDismissedItself=\(paramsDismissedItself)")

        if paramsDismissedItself {
            // SwiftUI may have swapped presentations: check if share sheet is up now.
            let swapped = activity.waitForExistence(timeout: 10)
            NSLog("PROBE RESULT: presentationSwapped shareSheetNow=\(swapped)")
            snap(app, "D-swapped")
            return
        }

        if !shareSheetWhileParamsUp {
            // Dismiss Adjust manually; does the share sheet pop up late?
            paramsDone.tap()
            let late = activity.waitForExistence(timeout: 10)
            NSLog("PROBE RESULT: shareSheetAfterManualDismiss=\(late)")
            snap(app, "E-after-manual-dismiss")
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
