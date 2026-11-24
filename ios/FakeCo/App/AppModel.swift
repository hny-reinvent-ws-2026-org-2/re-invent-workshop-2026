import Foundation
import Observation
import OpenTelemetryApi

/// The shared objects every screen uses (Android: FakeCoApp plus MainActivity's Navigator). Screens get it from the
/// environment: `@Environment(AppModel.self) private var app`.
@MainActor
@Observable
final class AppModel {
    let settings: AppSettings
    let session: SessionStore
    let gate: GateStore
    let api: ApiClient

    /// The screens pushed on the home screen. Home itself follows `session.person`: sign-in when nil, else the home of
    /// the person's role.
    var path: [Route] = []

    enum Route: Hashable {
        /// The Concierge chat; nil opens a new conversation.
        case chat(conversationId: String?)
    }

    /// When the gate screen came up for the sign-in in progress, and the failed attempts since (for telemetry).
    private var gateShownAt: Date?
    private var gateFailedAttempts = 0

    init(settings: AppSettings, session: SessionStore, gate: GateStore, api: ApiClient) {
        self.settings = settings
        self.session = session
        self.gate = gate
        self.api = api
        api.onUnauthorized = { [weak self] in self?.signOut() }
        api.onGateRequired = { [weak self] sent in self?.gateRequired(sentToken: sent) }
    }

    /// The app's objects, with telemetry started first (before the API client sends anything), as on Android.
    static func live() -> AppModel {
        let settings = AppSettings()
        let session = SessionStore()
        // Unit tests start telemetry with in-memory exporters themselves.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            Telemetry.start(otlpURL: settings.otlpURL, currentPersona: { session.currentPerson })
        }
        let gate = GateStore(settings: settings)
        let api = ApiClient(settings: settings, session: session, gate: gate, appVersion: Telemetry.appVersion)
        return AppModel(settings: settings, session: session, gate: gate, api: api)
    }

    // MARK: Navigation

    func showChat(conversationId: String? = nil) { path.append(.chat(conversationId: conversationId)) }

    func back() { if !path.isEmpty { path.removeLast() } }

    /// "Switch person": forget the token and go back to sign-in.
    func signOut() {
        path = []
        session.clear()
    }

    // MARK: Demo gate

    /// Asks the server whether it has a gate, when the app has no token for it: a call without a token that answers 401
    /// `gate_required` shows the gate screen; any other answer means there is no gate (it is off). A server that cannot
    /// be reached shows the gate screen too, which has the server settings.
    func checkGate() async {
        guard gate.state == .checking else { return }
        var gateRequired = true
        do {
            _ = try await api.config()
            gateRequired = false
        } catch {}
        if !Task.isCancelled { gate.checked(gateRequired: gateRequired) }
    }

    /// Server settings were saved with another server: its token, or its gate, is not this one's.
    func serverChanged() {
        gate.serverChanged()
        if gate.state != .open { path = [] }
    }

    /// A call came back 401 `gate_required`: the token is dropped and the gate screen comes back. The person stays
    /// signed in behind it.
    private func gateRequired(sentToken: String?) {
        if gate.rejected(sentToken: sentToken) { path = [] }
    }

    /// The gate screen is on screen: records `app.gate.shown` and starts the clock of "time to sign in".
    func gateScreenShown(reason: GateStore.Reason) {
        if gateShownAt == nil {
            gateShownAt = Date()
            gateFailedAttempts = 0
        }
        Telemetry.event("app.gate.shown", attributes: ["app.gate.reason": .string(reason.rawValue)])
    }

    /// Signs in to the gate with the username and password, and keeps the token it gives (not the password). Throws the
    /// `ApiError`: `gate_login_failed` with status 401 for a wrong password and 429 after repeated failures.
    ///
    /// Telemetry, with neither username nor password in any attribute: a `GateSignIn` span around the call; on success an
    /// `app.gate.sign_in` event with `app.gate.time_to_sign_in_ms` (from the gate screen coming up) and
    /// `app.gate.failed_attempts`; on failure a WARN log record "gate sign in failed: <error code>" with the status.
    func gateSignIn(username: String, password: String) async throws {
        let span = Telemetry.tracer.spanBuilder(spanName: "GateSignIn").setSpanKind(spanKind: .internal).setNoParent().startSpan()
        do {
            let res = try await api.gateLogin(username: username, password: password)
            span.setAttribute(key: "http.response.status_code", value: 200)
            span.end()
            gate.signedIn(token: res.token, expiresAt: res.expiresAt)
            var attributes: [String: AttributeValue] = ["app.gate.failed_attempts": .int(gateFailedAttempts)]
            if let shown = gateShownAt { attributes["app.gate.time_to_sign_in_ms"] = .int(Int(Date().timeIntervalSince(shown) * 1000)) }
            Telemetry.event("app.gate.sign_in", attributes: attributes, span: span.context)
            gateShownAt = nil
        } catch {
            let api = error as? ApiError
            span.setAttribute(key: "http.response.status_code", value: api?.status ?? 0)
            span.status = .error(description: api?.code ?? String(describing: type(of: error)))
            span.end()
            gateFailedAttempts += 1
            Telemetry.log(.warn, "gate sign in failed: \(api?.code ?? String(describing: type(of: error)))",
                          attributes: ["http.response.status_code": .int(api?.status ?? 0)], span: span.context)
            throw error
        }
    }

    // MARK: Sign-in

    /// Signs in as `userId` and returns the person, with account_id for a customer (Android: SignInLogic.signIn).
    ///
    /// The token is stored before GET /api/me, which needs it; when /api/me fails the person from the login response is
    /// kept, as in the web app. Emits app.sign_in after success (it carries the new persona), or logs WARN
    /// "sign in failed: <code>" and rethrows.
    @discardableResult
    func signIn(userId: String) async throws -> Person {
        let person: Person
        do {
            let res = try await api.login(userId: userId)
            session.set(token: res.token, person: res.user)
            if let me = try? await api.me() {
                session.set(token: res.token, person: me)
                person = me
            } else {
                person = res.user
            }
        } catch {
            if error is CancellationError { throw error }
            Telemetry.log(.warn, "sign in failed: \((error as? ApiError)?.code ?? String(describing: type(of: error)))")
            throw error
        }
        path = []
        Telemetry.event("app.sign_in")
        return person
    }
}
