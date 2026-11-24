// "Demo access": the sign-in of the demo gate (README.md, "The demo gate"), before the person picker. The gate says who
// may use the demo; the picker says which role it plays.
import SwiftUI

/// The screen with its state. RootView shows it while `AppModel.gate.state` is `required`.
struct GateScreen: View {
    @Environment(AppModel.self) private var app
    let reason: GateStore.Reason
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var showSettings = false

    var body: some View {
        GateContent(
            username: $username,
            password: $password,
            busy: busy,
            error: error,
            expired: reason == .expired,
            serverURL: app.settings.serverURL,
            onSubmit: submit,
            onOpenSettings: { showSettings = true }
        )
        .serverSettingsSheet(isPresented: $showSettings) { _ in error = nil }
        .onAppear { app.gateScreenShown(reason: reason) }
        .telemetryScreen("GateScreen")
    }

    private func submit() {
        busy = true
        error = nil
        Task {
            do {
                try await app.gateSignIn(username: username.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
                password = "" // the gate is open: RootView moves on to the person picker
            } catch {
                self.error = error.localizedDescription
                if (error as? ApiError)?.status == 401 { password = "" }
            }
            busy = false
        }
    }
}

/// The form, drawn from the state passed in, so previews and tests render it.
///
/// - busy: a sign-in is running; the button waits and the fields are locked.
/// - error: why the last sign-in failed (the gate's own words, or that the server cannot be reached).
/// - expired: the gate dropped the token the app had, so say so above the form.
/// - serverURL: shown under the form, so a wrong address is easy to spot.
struct GateContent: View {
    @Binding var username: String
    @Binding var password: String
    let busy: Bool
    let error: String?
    let expired: Bool
    let serverURL: String
    let onSubmit: () -> Void
    let onOpenSettings: () -> Void

    private var canSubmit: Bool { !busy && !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Demo access").font(.title2.bold()).accessibilityIdentifier("gate.title")
                        Text("This demo is private. Sign in with the username and password you were given.")
                            .foregroundStyle(Theme.onSurfaceVariant)
                    }
                    if expired {
                        Text("Your demo access ended. Sign in again.")
                            .foregroundStyle(Theme.onSurface)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Theme.primaryContainer, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityIdentifier("gate.expired")
                    }
                    ErrorBox(message: error).accessibilityIdentifier("gate.error")
                    field("Username") {
                        TextField("Username", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .accessibilityIdentifier("gate.username")
                    }
                    field("Password") {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .submitLabel(.go)
                            .onSubmit { if canSubmit { onSubmit() } }
                            .accessibilityIdentifier("gate.password")
                    }
                    Button(action: onSubmit) {
                        HStack(spacing: 8) {
                            if busy { ProgressView() }
                            Text("Sign in").fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("gate.signIn")
                    Text("Server: \(serverURL)").font(.caption).foregroundStyle(Theme.onSurfaceVariant).textSelection(.enabled)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .disabled(busy)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Principal, not leading: iOS 26 puts a leading item in a glass capsule that cuts off the name.
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 10) {
                        BrandMark()
                        Text("FakeCo Securities").font(.headline)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Server settings", action: onOpenSettings)
                        .accessibilityIdentifier("gate.serverSettings")
                }
            }
        }
    }

    /// A label above the field, as on the sign-in screen.
    private func field<Field: View>(_ label: String, @ViewBuilder _ content: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(Theme.onSurfaceVariant)
            content()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.outline))
        }
    }
}

#if DEBUG
#Preview("Empty") {
    GateContent(username: .constant(""), password: .constant(""), busy: false, error: nil, expired: false,
                serverURL: "http://localhost:30080", onSubmit: {}, onOpenSettings: {})
}

#Preview("Wrong password") {
    GateContent(username: .constant("alice"), password: .constant(""), busy: false, error: "Wrong username or password.",
                expired: false, serverURL: "http://localhost:30080", onSubmit: {}, onOpenSettings: {})
}

#Preview("Expired") {
    GateContent(username: .constant(""), password: .constant(""), busy: false, error: nil, expired: true,
                serverURL: "http://localhost:30080", onSubmit: {}, onOpenSettings: {})
}
#endif
