import XCTest

/// Drives the low-battery warning through the app's own strap-event handler (App/WhoopSync/Support/BatteryCheck.swift)
/// and checks the driver's reports. Each test needs a Simulator whose notification prompt hasn't been answered:
/// scripts/battery-check.sh runs each in a new one.
final class BatteryCheckUITests: XCTestCase {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() { continueAfterFailure = false }

    /// Granted: one warning for the first low episode, through repeats, a reconnect, a relaunch and an unknown
    /// value; none for 15%; one more for the drop after it. The stale-sync notice still reschedules and clears.
    func testWarningsWithPermission() {
        let app = XCUIApplication()
        var r = play(app, "14 14 reconnect 14 other:5 report", prompt: "Allow", reports: 1)
        expect(r[0], battery: "14", presented: "1", warned: "yes", auth: "authorized")

        // Relaunched while low: the flag outlives the launch.
        app.terminate()
        r = play(app, "14 unknown report", reports: 1)
        expect(r[0], battery: "14", presented: "1", warned: "yes", auth: "authorized")

        // 15% ends the episode without a warning; the next drop warns again.
        app.terminate()
        r = play(app, "15 report 14 report", reports: 2)
        expect(r[0], battery: "15", presented: "1", warned: "no", auth: "authorized")
        expect(r[1], battery: "14", presented: "2", warned: "yes", auth: "authorized")

        // A completed download pushes the stale-sync notice back.
        app.terminate()
        r = play(app, "report download report", reports: 2)
        let before = Double(r[0]["staleScheduledAt"] ?? ""), after = Double(r[1]["staleScheduledAt"] ?? "")
        XCTAssertNotNil(before, "no stale-sync notice pending after launch: \(r[0])")
        XCTAssertNotNil(after, "no stale-sync notice pending after the download: \(r[1])")
        if let before, let after { XCTAssertGreaterThan(after, before, "the download didn't reschedule the stale-sync notice") }

        // A delivered stale-sync notice is cleared when the app comes back to the foreground: it's in Notification
        // Center before, and gone after.
        app.terminate()
        r = play(app, "stale report", reports: 1)
        XCUIDevice.shared.press(.home)
        let seen = staleNotice.waitForExistence(timeout: 25)
        print("BATTERYCHECK stale-sync banner seen in the background: \(seen)")
        XCTAssertTrue(seen, "the 10 s stale-sync notice wasn't shown")
        waitForBannerToGo()
        let listedBefore = staleNoticeInNotificationCenter(expected: true)
        print("BATTERYCHECK stale-sync notice in Notification Center before foregrounding: \(listedBefore)")
        XCTAssertTrue(listedBefore, "the delivered stale-sync notice isn't in Notification Center")
        app.activate()
        r = reports(app, count: 2)
        print("BATTERYCHECK after foregrounding: \(r.last ?? [:])")
        XCTAssertEqual(r.last?["staleDelivered"], "no", "foregrounding didn't clear the delivered stale-sync notice")
        XCTAssertEqual(r.last?["presented"], "2", "a low-battery notification was presented again")
        XCUIDevice.shared.press(.home)
        let listedAfter = staleNoticeInNotificationCenter(expected: false)
        print("BATTERYCHECK stale-sync notice in Notification Center after foregrounding: \(listedAfter)")
        XCTAssertFalse(listedAfter, "the stale-sync notice is still in Notification Center after foregrounding")
    }

    /// Denied: the percentage still updates, and no warning is presented or recorded.
    func testNoWarningWithoutPermission() {
        let app = XCUIApplication()
        let r = play(app, "14 13 report", prompt: "Don’t Allow", reports: 1)
        expect(r[0], battery: "13", presented: "0", warned: "no", auth: "denied")
        print("BATTERYCHECK stale-sync notice with notifications off: \(r[0]["staleScheduledAt"] ?? "?")")
    }

    // MARK: - Helpers

    /// The stale-sync notice, as a banner or in Notification Center.
    private var staleNotice: XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "stopped syncing"))
            .firstMatch
    }

    /// The banner has to go first, or Notification Center's check would find the banner instead.
    private func waitForBannerToGo() {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: staleNotice)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 20), .completed, "the stale-sync banner didn't go away")
    }

    /// Opens Notification Center from the Home Screen, looks for the stale-sync notice, and closes it again. When it's
    /// `expected` to be there, waits for it; otherwise gives it as long to show up before saying it isn't.
    private func staleNoticeInNotificationCenter(expected: Bool) -> Bool {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.005))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.7)))
        let found: Bool
        if expected {
            found = staleNotice.waitForExistence(timeout: 10)
        } else {
            Thread.sleep(forTimeInterval: 5)
            found = staleNotice.exists
        }
        XCUIDevice.shared.press(.home)
        return found
    }

    /// Launches the app in demo mode with a battery script, answers the notification prompt with `prompt` if it shows,
    /// and returns the script's reports, parsed.
    private func play(_ app: XCUIApplication, _ script: String, prompt: String? = nil, reports count: Int) -> [[String: String]] {
        app.launchArguments = ["-demo", "YES", "-batteryScript", script]
        app.launch()
        let r = reports(app, count: count, prompt: prompt)
        for line in r { print("BATTERYCHECK \(script): \(line.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))") }
        return r
    }

    private func reports(_ app: XCUIApplication, count: Int, prompt: String? = nil) -> [[String: String]] {
        let result = app.staticTexts["batteryCheckResult"]
        let deadline = Date().addingTimeInterval(120)
        var parsed: [[String: String]] = []
        while Date() < deadline {
            if let prompt {
                let button = springboard.buttons[prompt]
                if button.exists { button.tap() }
            }
            if result.exists { parsed = parse(result.label) }
            if parsed.count >= count { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertGreaterThanOrEqual(parsed.count, count, "the driver gave \(parsed.count) of \(count) reports")
        return parsed
    }

    private func parse(_ label: String) -> [[String: String]] {
        label.split(separator: "\n").filter { $0.hasPrefix("REPORT ") }.map { line in
            Dictionary(line.dropFirst(7).split(separator: " ").compactMap { field -> (String, String)? in
                let kv = field.split(separator: "=", maxSplits: 1)
                return kv.count == 2 ? (String(kv[0]), String(kv[1])) : nil
            }, uniquingKeysWith: { $1 })
        }
    }

    private func expect(_ r: [String: String], battery: String, presented: String, warned: String, auth: String,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r["battery"], battery, "battery shown: \(r)", file: file, line: line)
        XCTAssertEqual(r["presented"], presented, "low-battery notifications presented: \(r)", file: file, line: line)
        XCTAssertEqual(r["warned"], warned, "strap marked warned: \(r)", file: file, line: line)
        XCTAssertEqual(r["auth"], auth, "notification permission: \(r)", file: file, line: line)
    }
}
