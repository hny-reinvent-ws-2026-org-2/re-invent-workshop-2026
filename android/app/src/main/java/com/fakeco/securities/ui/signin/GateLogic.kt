// The parts of the "Demo access" screen that do not draw: the sign-in call and its telemetry.
package com.fakeco.securities.ui.signin

import com.fakeco.securities.api.ApiClient
import com.fakeco.securities.api.ApiError
import com.fakeco.securities.api.GateStore
import com.fakeco.securities.telemetry.Telemetry
import io.opentelemetry.api.common.AttributeKey
import io.opentelemetry.api.common.Attributes
import io.opentelemetry.api.logs.Severity
import kotlinx.coroutines.CancellationException

/**
 * Telemetry of the demo gate screen. The OTLP endpoint is not behind the gate, so this works before anyone is
 * signed in. The username and the password are never an attribute; the functions that make the attributes do not
 * take them. The names are the contract for the iOS app (android/README.md).
 */
object GateTelemetry {
    const val SHOWN = "app.gate.shown"
    const val SIGN_IN = "app.gate.sign_in"

    /** Why the screen is shown: [NO_TOKEN] (nothing stored) or [REQUIRED] (the server answered 401 gate_required). */
    val REASON: AttributeKey<String> = AttributeKey.stringKey("app.gate.reason")

    /** Sign-in tries on this screen since it was shown, including this one. */
    val ATTEMPTS: AttributeKey<Long> = AttributeKey.longKey("app.gate.attempts")

    /** From the screen shown to the sign-in that worked, in milliseconds. */
    val SIGN_IN_DURATION_MS: AttributeKey<Long> = AttributeKey.longKey("app.gate.sign_in.duration_ms")

    private val HTTP_STATUS: AttributeKey<Long> = AttributeKey.longKey("http.response.status_code")

    const val NO_TOKEN = "no_token"
    const val REQUIRED = "required"

    fun shownAttributes(reason: String): Attributes = Attributes.of(REASON, reason)

    fun signedInAttributes(durationMs: Long, attempts: Int): Attributes =
        Attributes.of(SIGN_IN_DURATION_MS, durationMs, ATTEMPTS, attempts.toLong())

    /** [status] is the HTTP status, or 0 when the server was not reached (then there is no status attribute). */
    fun failedAttributes(status: Int, attempts: Int): Attributes =
        Attributes.builder().put(ATTEMPTS, attempts.toLong()).apply { if (status > 0) put(HTTP_STATUS, status.toLong()) }.build()

    fun shown(reason: String) = Telemetry.event(SHOWN, shownAttributes(reason))

    fun signedIn(durationMs: Long, attempts: Int) = Telemetry.event(SIGN_IN, signedInAttributes(durationMs, attempts))

    fun failed(code: String, status: Int, attempts: Int) =
        Telemetry.log(Severity.WARN, "gate sign in failed: $code", failedAttributes(status, attempts))
}

/**
 * Signs in to the demo gate and keeps the token in [gate] (never the password).
 *
 * @param attempts how many tries this screen has had before this one
 * @param shownAtMillis when the screen was shown (same clock as [now]); the time to sign in is measured from there
 * @return the username the server gave back
 * Emits app.gate.sign_in on success, or logs "gate sign in failed: <code>" and rethrows the [ApiError].
 */
suspend fun gateSignIn(
    api: ApiClient,
    gate: GateStore,
    username: String,
    password: String,
    attempts: Int,
    shownAtMillis: Long,
    now: () -> Long = System::currentTimeMillis,
): String {
    val res = try {
        api.gateLogin(username.trim(), password)
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        val error = e as? ApiError
        GateTelemetry.failed(error?.code ?: e.javaClass.simpleName, error?.status ?: 0, attempts + 1)
        throw e
    }
    gate.set(res.token, res.username.ifEmpty { username.trim() })
    GateTelemetry.signedIn(now() - shownAtMillis, attempts + 1)
    return res.username
}
