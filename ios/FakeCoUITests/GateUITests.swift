import XCTest

/// The demo gate screen against `StubGateServer` (no real server, no real credentials): the app is pointed at the stub
/// with the launch argument `-fakeco.server_url` (which also beats a server saved in Server settings). Tokens are kept
/// per server and every test has its own port, so each starts without a token. A person signed in by an earlier test
/// stays signed in behind the gate, so the tests sign out first ("Switch person"). Run only these (the scheme also has
/// the end-to-end scenario, which needs a live server):
///
///     xcodebuild test -scheme FakeCoE2E -destination ... -only-testing:FakeCoUITests/GateUITests
///
/// Screenshots are attached to the test result: "gate-default", "gate-error", "signed-in", "gate-expired" and
/// "settings-edited".
final class GateUITests: XCTestCase {
    private var stub: StubGateServer!
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        stub = try StubGateServer()
        try stub.start()
        app.launchArguments = ["-fakeco.server_url", stub.url]
    }

    override func tearDown() {
        app.terminate()
        stub.stop()
    }

    func testGateScreenThenWrongPasswordThenSignInThenPickerOnRelaunch() throws {
        app.launch()
        XCTAssertTrue(element("gate.title").waitForExistence(timeout: 20), "the gate screen comes before the person picker")
        XCTAssertFalse(element("persona.CUS-0001").exists)
        XCTAssertFalse(element("gate.expired").exists)
        XCTAssertFalse(element("gate.signIn").isEnabled, "Sign in waits for a username and a password")
        snapshot("gate-default")

        // A wrong password: the gate's message, the username stays, the password is cleared.
        signIn(StubGateServer.user, "wrong")
        XCTAssertTrue(element("gate.error").waitForExistence(timeout: 10))
        XCTAssertEqual(element("gate.error").label, "Wrong username or password.")
        XCTAssertEqual(element("gate.username").value as? String, StubGateServer.user)
        XCTAssertFalse(element("persona.CUS-0001").exists)
        snapshot("gate-error")

        // The right one: the person picker, and the token goes with the API calls in X-Gate-Token.
        signIn(StubGateServer.user, StubGateServer.password, typeUsername: false)
        reachPicker()
        XCTAssertFalse(element("gate.title").exists)
        snapshot("signed-in")
        let personas = try XCTUnwrap(stub.requests("GET", "/api/personas").last)
        XCTAssertEqual(personas.headers["x-gate-token"], "stub-gate-token-1")
        XCTAssertNil(personas.headers["authorization"], "the token is not in Authorization")
        XCTAssertNil(personas.headers["cookie"])

        // Relaunch: the token is in the Keychain, so the app opens straight to the picker.
        app.terminate()
        app.launch()
        reachPicker()
        XCTAssertFalse(element("gate.title").exists)
        XCTAssertEqual(stub.requests("POST", "/gate/login").count, 2, "one wrong, one right, none on relaunch")

        // The person picker still works behind the gate: sign in as Kai and reach the staff home.
        element("persona.OPS-kai").tap()
        XCTAssertTrue(element("staff.home").waitForExistence(timeout: 20))
        let login = try XCTUnwrap(stub.requests("POST", "/api/login").last)
        XCTAssertEqual(login.headers["x-gate-token"], "stub-gate-token-1")
        element("topbar.switchPerson").tap() // leave no person behind for the next test (the app keeps one across launches)
        XCTAssertTrue(element("persona.CUS-0001").waitForExistence(timeout: 20))
    }

    func testRevokedTokenBringsTheGateBackWithANote() throws {
        app.launch()
        signIn(StubGateServer.user, StubGateServer.password)
        reachPicker()

        stub.revokeTokens()
        app.terminate()
        app.launch()

        XCTAssertTrue(element("gate.title").waitForExistence(timeout: 20), "gate_required: the token is dropped and the gate screen is shown")
        XCTAssertTrue(element("gate.expired").exists)
        snapshot("gate-expired")
        signIn(StubGateServer.user, StubGateServer.password)
        reachPicker()
    }

    func testTooManyWrongPasswordsShowsTheGatesMessage() {
        app.launch()
        signIn("locked", "anything")
        XCTAssertTrue(element("gate.error").waitForExistence(timeout: 10))
        XCTAssertEqual(element("gate.error").label, "Too many wrong passwords. Wait a minute.")
    }

    func testServerWithoutAGateGoesStraightToThePicker() throws {
        let open = try StubGateServer(gated: false)
        try open.start()
        defer { open.stop() }
        app.launchArguments = ["-fakeco.server_url", open.url]
        app.launch()
        reachPicker()
        XCTAssertFalse(element("gate.title").exists)
        XCTAssertTrue(open.requests("POST", "/gate/login").isEmpty)
    }

    func testServerSettingsWorkOnTheGateScreen() throws {
        // No launch argument here (it would win over a saved setting): the app starts on its default server, where
        // nothing answers, so the gate screen comes up, and its Server settings point the app at the stub.
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(element("gate.title").waitForExistence(timeout: 20))
        element("gate.serverSettings").tap()
        let field = element("settings.server")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap() // the cursor goes to the end
        let old = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + stub.url)
        snapshot("settings-edited")
        XCTAssertEqual(field.value as? String, stub.url)
        element("settings.save").tap()
        XCTAssertTrue(waitUntilGone("settings.save"), "Save closed the sheet")

        XCTAssertTrue(element("gate.title").waitForExistence(timeout: 20))
        signIn(StubGateServer.user, StubGateServer.password)
        reachPicker()
        XCTAssertEqual(stub.requests("POST", "/gate/login").count, 1)
        XCTAssertFalse(stub.requests("GET", "/api/personas").isEmpty, "the app talks to the new server")
    }

    // MARK: Helpers

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Waits for the person picker. A person left signed in by an earlier launch is signed out ("Switch person"): the
    /// gate and the person are separate sign-ins, and a person stays signed in behind the gate.
    private func reachPicker() {
        let picker = element("persona.CUS-0001"), switchPerson = element("topbar.switchPerson")
        let deadline = Date().addingTimeInterval(20)
        while !picker.exists, !switchPerson.exists, Date() < deadline { usleep(200_000) }
        if switchPerson.exists {
            switchPerson.tap()
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 20), "the person picker")
    }

    private func waitUntilGone(_ id: String, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element(id))
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    private func signIn(_ username: String, _ password: String, typeUsername: Bool = true) {
        XCTAssertTrue(element("gate.username").waitForExistence(timeout: 20))
        if typeUsername {
            element("gate.username").tap()
            element("gate.username").typeText(username)
        }
        element("gate.password").tap()
        element("gate.password").typeText(password)
        element("gate.signIn").tap()
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
