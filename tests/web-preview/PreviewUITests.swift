import AppKit
import XCTest

@MainActor
final class PreviewUITests: XCTestCase {
    private let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
    private let app = XCUIApplication()

    private func capture(_ name: String) {
        for attachment in [XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .original),
                           XCTAttachment(string: app.debugDescription)] {
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testPreview() throws {
        continueAfterFailure = false
        app.launchArguments = ["-shakeEnabled", "NO", "-newShelfHotKey", "{}", "-SUEnableAutomaticChecks", "NO",
                               "-resetPreviewTrial", "YES"]
        app.launch()
        let page = URL(fileURLWithPath: "TEST_PAGE")
        let browser = XCUIApplication(bundleIdentifier: "com.apple.Safari")
        let wasRunning = browser.state != .notRunning
        NSWorkspace.shared.activateFileViewerSelecting([page])
        let site = finder.windows["PreviewSite"]
        defer {
            app.terminate()
            if !wasRunning && browser.state != .notRunning { browser.terminate() }
            if site.exists { site.buttons[XCUIIdentifierCloseWindow].click() }
        }
        XCTAssertTrue(site.waitForExistence(timeout: 10))
        func at(_ point: CGPoint) -> XCUICoordinate {
            site.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x - site.frame.minX,
                                                                            dy: point.y - site.frame.minY))
        }
        func click(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 5))
            at(CGPoint(x: element.frame.midX, y: element.frame.midY)).click()
        }
        func key(_ key: XCUIKeyboardKey) {
            finder.typeKey(key, modifierFlags: [])
            Thread.sleep(forTimeInterval: 0.8)
        }
        func checkFinder() {
            XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.apple.finder")
        }
        let scriptTitle = "JavaScript を実行して PDF にする"
        let scriptButton = app.buttons[scriptTitle].firstMatch
        func checkPDF(_ name: String, runsScripts: Bool = false) {
            click(runsScripts ? scriptButton : app.buttons["PDF にする"].firstMatch)
            let result = app.descendants(matching: .any)["Report.pdf をドラッグしてコピー"].firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10))
            checkFinder()
            capture(name)
            click(app.buttons["戻る"].firstMatch)
        }
        func drop(_ names: [String], usingEye: Bool = false) {
            let paste = app.buttons["ペースト"].firstMatch
            XCTAssertTrue(paste.waitForExistence(timeout: 5))
            let card = CGPoint(x: paste.frame.midX, y: paste.frame.midY - 120)
            for name in names {
                let predicate = NSPredicate(format: "value == %@ OR label == %@", name, name)
                let file = site.descendants(matching: .any).matching(predicate).firstMatch
                XCTAssertTrue(file.exists)
                let origin = file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                origin.click(forDuration: 0.5, thenDragTo: at(card))
                Thread.sleep(forTimeInterval: 0.8)
            }
            if usingEye {
                at(card).hover()
                click(app.buttons["Report.html\n原本 をクイックルック"].firstMatch)
            } else {
                at(card).click()
                key(.space)
            }
        }
        let panel = app.dialogs["Report.html"]
        let allow = app.buttons["フォルダを許可…"].firstMatch
        let link = app.links["ブラウザへ"].firstMatch
        drop(["Report.html", "Note.txt"])
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        capture("html")
        checkFinder()
        let withoutStyle = link.frame.minY
        func checkResources() {
            XCTAssertTrue(link.waitForExistence(timeout: 5))
            XCTAssertFalse(allow.exists)
            // The SVG and a paragraph that the external CSS makes visible move the links down.
            XCTAssertGreaterThan(link.frame.minY, withoutStyle + 60)
        }
        click(allow)
        Thread.sleep(forTimeInterval: 1)
        capture("folder")
        key(.escape)
        capture("cancel")
        checkFinder()
        XCTAssertTrue(allow.exists)
        key(.space)
        capture("closed")
        XCTAssertFalse(panel.exists)
        XCTAssertFalse(scriptButton.exists)
        checkPDF("pdf-before")
        key(.space)
        click(allow)
        Thread.sleep(forTimeInterval: 1)
        key(.return)
        checkResources()
        capture("after")
        checkFinder()
        key(.rightArrow)
        capture("text")
        XCTAssertTrue(app.dialogs["Note.txt"].exists)
        key(.leftArrow)
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        click(app.links["目次"].firstMatch)
        capture("end")
        click(app.links["先頭へ"].firstMatch)
        capture("top")
        checkFinder()
        key(.escape)
        XCTAssertFalse(panel.exists)
        XCTAssertFalse(scriptButton.exists)
        app.descendants(matching: .statusItem).firstMatch.click()
        app.menuItems["設定…"].click()
        app.buttons["渡す形"].firstMatch.click()
        capture("tools-off")
        let toggle = NSPredicate(format: "label == %@ AND elementType != %d", "「\(scriptTitle)」ボタンを表示",
                                 XCUIElement.ElementType.staticText.rawValue)
        app.descendants(matching: .any).matching(toggle).firstMatch.click()
        XCTAssertTrue(scriptButton.waitForExistence(timeout: 5))
        capture("tools-on")
        app.dialogs["Okineko 設定"].buttons[XCUIIdentifierCloseWindow].click()
        // XCUITest activates the app to click its menu item. Start both PDF checks from Finder again.
        finder.activate()
        checkFinder()
        checkPDF("pdf-after")
        capture("tools")
        checkPDF("pdf-script", runsScripts: true)

        app.terminate()
        app.launchArguments.removeLast(2)
        app.launch()
        NSWorkspace.shared.activateFileViewerSelecting([page])
        drop(["Report.html"])
        checkResources()
        capture("restart")
        app.descendants(matching: .statusItem).firstMatch.click()
        app.menuItems["設定…"].click()
        app.buttons["シェルフ"].firstMatch.click()
        capture("settings")
        let revoke = app.buttons["許可を取り消す"].firstMatch
        XCTAssertTrue(revoke.waitForExistence(timeout: 5))
        revoke.click()
        Thread.sleep(forTimeInterval: 1)
        capture("revoke")
        XCTAssertFalse(revoke.exists)
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        app.dialogs["Okineko 設定"].buttons[XCUIIdentifierCloseWindow].click()
        Thread.sleep(forTimeInterval: 1)
        capture("forgotten")
        click(panel.buttons[XCUIIdentifierCloseWindow])
        XCTAssertTrue(scriptButton.waitForExistence(timeout: 5))
        // Report is still selected. Clicking its body a second time would clear the selection.
        drop(["Report_files"], usingEye: true)
        checkResources()
        capture("paired")
        checkFinder()
        print("WEB_PREVIEW_CLICK \(Date().timeIntervalSince1970)")
        click(link)
        Thread.sleep(forTimeInterval: 3)
        capture("link")
        XCTAssertFalse(panel.exists)
        XCTAssertEqual(browser.state, .runningForeground)
    }
}
