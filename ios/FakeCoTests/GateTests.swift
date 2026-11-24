import XCTest
@testable import FakeCo

/// The demo gate (README.md, "The demo gate"): the sign-in call, the token's header and Keychain, `gate_required`, and
/// the check for a server without a gate, against the stub server.
@MainActor
final class GateTests: XCTestCase {
    private let server = "http://stub.test"
    private let keychain = Keychain(service: "com.fakeco.securities.tests.gate")
    private let gateRequired = #"{"error":{"code":"gate_required","message":"Sign in to the demo first (POST /gate/login)."}}"#
    private let loginOK = #"{"token":"gate-token-1","expires_at":4102444800,"username":"alice"}"#
    private var app: AppModel!
    private var session: SessionStore!
    private var settings: AppSettings!

    override func setUp() async throws {
        StubServer.reset()
        keychain.delete(account: server)
        keychain.delete(account: "http://other.test")
        session = SessionStore(defaults: UserDefaults(suiteName: "GateTests.session")!)
        session.clear()
        settings = AppSettings(defaults: UserDefaults(suiteName: "GateTests.settings")!)
        settings.serverURL = server
        app = AppModel.forTests(settings: settings, session: session, appVersion: "test")
    }

    override func tearDown() async throws {
        keychain.delete(account: server)
        keychain.delete(account: "http://other.test")
    }

    private func signInToGate() async throws {
        StubServer.reply("POST /gate/login", loginOK)
        try await app.gateSignIn(username: "alice", password: "s3cret")
    }

    func testGateLoginPostsJsonWithoutAnyToken() async throws {
        session.set(token: "person-token", person: Person(id: "CUS-0001", role: .customer, name: "Dana"))
        try await signInToGate()

        let request = try XCTUnwrap(StubServer.seen.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "http://stub.test/gate/login")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String],
                       ["username": "alice", "password": "s3cret"])
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Gate-Token"))
        XCTAssertEqual(app.gate.state, .open)
    }

    func testTokenGoesInXGateTokenOnApiCallsNextToTheBearerAndNotInACookie() async throws {
        try await signInToGate()
        session.set(token: "person-token", person: Person(id: "CUS-0001", role: .customer, name: "Dana"))
        StubServer.reply("GET /api/me", #"{"id":"CUS-0001","role":"customer","name":"Dana"}"#)
        _ = try await app.api.me()

        let request = try XCTUnwrap(StubServer.seen.last)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Gate-Token"), "gate-token-1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer person-token")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    }

    func testTokenSurvivesARestartAndTheLaunchOpensStraightToThePicker() async throws {
        try await signInToGate()

        let relaunched = GateStore(settings: settings, keychain: keychain)
        XCTAssertEqual(relaunched.token, "gate-token-1")
        XCTAssertEqual(relaunched.state, .open)
        // The Keychain holds the token and its expiry, and no password.
        let stored = try XCTUnwrap(keychain.read(account: server))
        let text = String(decoding: stored, as: UTF8.self)
        XCTAssertTrue(text.contains("gate-token-1"))
        XCTAssertFalse(text.contains("s3cret"))
    }

    func testAnExpiredTokenIsNotSentAndTheServerIsAskedAgain() async throws {
        let entry = #"{"token":"old","expiresAt":1000}"#
        keychain.write(Data(entry.utf8), account: server)

        let gate = GateStore(settings: settings, keychain: keychain)
        XCTAssertNil(gate.token)
        XCTAssertEqual(gate.state, .checking)
    }

    func testTokensAreKeptPerServer() async throws {
        try await signInToGate()
        XCTAssertEqual(app.gate.token, "gate-token-1")

        settings.serverURL = "http://other.test"
        XCTAssertNil(app.gate.token, "a token is not sent to another server")
        app.serverChanged()
        XCTAssertEqual(app.gate.state, .checking)

        settings.serverURL = server
        app.serverChanged()
        XCTAssertEqual(app.gate.token, "gate-token-1")
        XCTAssertEqual(app.gate.state, .open)
    }

    func testWrongPasswordThrowsTheGatesMessageAndKeepsPersonAndGateAsTheyAre() async throws {
        session.set(token: "person-token", person: Person(id: "CUS-0001", role: .customer, name: "Dana"))
        StubServer.reply("POST /gate/login", status: 401,
                         #"{"error":{"code":"gate_login_failed","message":"Wrong username or password."}}"#)
        do {
            try await app.gateSignIn(username: "alice", password: "nope")
            XCTFail("expected ApiError")
        } catch let e as ApiError {
            XCTAssertEqual(e.status, 401)
            XCTAssertEqual(e.code, "gate_login_failed")
            XCTAssertEqual(e.localizedDescription, "Wrong username or password.")
        }
        XCTAssertNotNil(session.person, "a 401 of the gate's sign-in is not the person's 401")
        XCTAssertNil(app.gate.token)

        StubServer.reply("POST /gate/login", status: 429,
                         #"{"error":{"code":"gate_login_failed","message":"Too many wrong passwords. Wait a minute."}}"#)
        do {
            try await app.gateSignIn(username: "alice", password: "nope")
            XCTFail("expected ApiError")
        } catch let e as ApiError {
            XCTAssertEqual(e.status, 429)
            XCTAssertEqual(e.localizedDescription, "Too many wrong passwords. Wait a minute.")
        }
    }

    func testGateRequiredDropsTheTokenAndShowsTheGateButKeepsThePerson() async throws {
        try await signInToGate()
        session.set(token: "person-token", person: Person(id: "CUS-0001", role: .customer, name: "Dana"))
        app.showChat()
        StubServer.reply("GET /api/me", status: 401, gateRequired)

        do {
            _ = try await app.api.me()
            XCTFail("expected ApiError")
        } catch let e as ApiError {
            XCTAssertEqual(e.code, "gate_required")
        }

        XCTAssertEqual(app.gate.state, .required(.expired))
        XCTAssertNil(app.gate.token)
        XCTAssertNil(keychain.read(account: server))
        XCTAssertNotNil(session.person)
        XCTAssertEqual(app.path, [])
    }

    func testThePersonsOwnUnauthorizedStillSignsThePersonOutAndKeepsTheGateToken() async throws {
        try await signInToGate()
        session.set(token: "person-token", person: Person(id: "CUS-0001", role: .customer, name: "Dana"))
        StubServer.reply("GET /api/me", status: 401, #"{"error":{"code":"unauthorized","message":"Sign in again."}}"#)

        _ = try? await app.api.me()

        XCTAssertNil(session.person)
        XCTAssertEqual(app.gate.state, .open)
        XCTAssertEqual(app.gate.token, "gate-token-1")
    }

    func testAnAnswerToAnOlderTokenDoesNotDropTheNewOne() async throws {
        try await signInToGate()
        XCTAssertFalse(app.gate.rejected(sentToken: "an-older-token"))
        XCTAssertEqual(app.gate.state, .open)
        XCTAssertEqual(app.gate.token, "gate-token-1")
    }

    func testServerWithoutGateOpensTheAppWithoutAToken() async throws {
        StubServer.reply("GET /api/config", #"{"service_name":"concierge-api"}"#)
        XCTAssertEqual(app.gate.state, .checking)

        await app.checkGate()

        XCTAssertEqual(app.gate.state, .open)
        XCTAssertNil(StubServer.seen.last?.value(forHTTPHeaderField: "X-Gate-Token"))
    }

    func testServerWithAGateShowsTheGateScreenFirst() async throws {
        StubServer.reply("GET /api/config", status: 401, gateRequired)
        await app.checkGate()
        XCTAssertEqual(app.gate.state, .required(.noToken))
    }

    func testServerThatDoesNotAnswerShowsTheGateScreenWhichHasTheServerSettings() async throws {
        settings.serverURL = "not a url" // the call fails before it leaves the app, as an unreachable server does
        await app.checkGate()
        XCTAssertEqual(app.gate.state, .required(.noToken))
    }
}
