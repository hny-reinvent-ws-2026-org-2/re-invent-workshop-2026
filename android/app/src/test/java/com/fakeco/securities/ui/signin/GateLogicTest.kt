package com.fakeco.securities.ui.signin

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.fakeco.securities.AppSettings
import com.fakeco.securities.api.ApiClient
import com.fakeco.securities.api.ApiError
import com.fakeco.securities.api.GateStore
import com.fakeco.securities.api.SessionStore
import kotlinx.coroutines.test.runTest
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

// Plain Application: FakeCoApp would start the telemetry agent.
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class GateLogicTest {
    private lateinit var server: MockWebServer
    private lateinit var gate: GateStore
    private lateinit var api: ApiClient

    @Before
    fun setUp() {
        server = MockWebServer().apply { start() }
        val context = ApplicationProvider.getApplicationContext<Application>()
        val settings = AppSettings(context).apply { serverUrl = server.url("/").toString() }
        gate = GateStore(context.getSharedPreferences("test.gate", 0))
        api = ApiClient(settings, SessionStore(context), gate, "test")
    }

    @After
    fun tearDown() {
        server.close()
    }

    private fun json(body: String, code: Int = 200) =
        server.enqueue(MockResponse.Builder().code(code).addHeader("Content-Type", "application/json").body(body).build())

    @Test
    fun signingInKeepsTheTokenAndTheServersSpellingOfTheUsername() = runTest {
        json("""{"token":"gate-tok","expires_at":1790000000,"username":"alice"}""")

        val name = gateSignIn(api, gate, "  Alice ", "s3cret", attempts = 0, shownAtMillis = 0)

        assertEquals("alice", name)
        assertEquals("gate-tok", gate.token)
        assertEquals("alice", gate.username)
        // The server lowercases the name; the app sent it trimmed and as typed.
        assertEquals("""{"username":"Alice","password":"s3cret"}""", server.takeRequest().body!!.utf8())
    }

    @Test
    fun aWrongPasswordThrowsTheServersMessageAndStoresNothing() = runTest {
        json("""{"error":{"code":"gate_login_failed","message":"Wrong username or password."}}""", code = 401)

        try {
            gateSignIn(api, gate, "alice", "nope", attempts = 2, shownAtMillis = 0)
            fail("expected ApiError")
        } catch (e: ApiError) {
            assertEquals(401, e.status)
            assertEquals("Wrong username or password.", gateErrorText(e.status, e.message))
        }
        assertNull(gate.token)
        assertEquals("", gate.username)
    }

    @Test
    fun aLockoutAndAnUnreachableServerHaveTheirOwnText() {
        assertEquals("Too many wrong passwords. Wait a minute.", gateErrorText(429, "Too many wrong passwords. Wait a minute."))
        assertEquals("Could not reach the server. Check the address under Server settings.", gateErrorText(0, "Could not reach the server."))
    }

    @Test
    fun telemetryAttributesNeverCarryTheUsernameOrPassword() {
        val all = listOf(
            GateTelemetry.shownAttributes(GateTelemetry.REQUIRED),
            GateTelemetry.signedInAttributes(durationMs = 4200, attempts = 2),
            GateTelemetry.failedAttributes(status = 401, attempts = 1),
            GateTelemetry.failedAttributes(status = 0, attempts = 1),
        )

        assertEquals(mapOf("app.gate.reason" to "required"), all[0].asMap().mapKeys { it.key.key })
        assertEquals(mapOf("app.gate.sign_in.duration_ms" to 4200L, "app.gate.attempts" to 2L), all[1].asMap().mapKeys { it.key.key })
        assertEquals(mapOf("app.gate.attempts" to 1L, "http.response.status_code" to 401L), all[2].asMap().mapKeys { it.key.key })
        // Not reached: no status to report.
        assertEquals(setOf("app.gate.attempts"), all[3].asMap().keys.map { it.key }.toSet())
        assertFalse(all.any { a -> a.asMap().keys.any { it.key.contains("user", true) || it.key.contains("password", true) } })
    }

    @Test
    fun theStoreKeepsTheTokenAcrossRestartsAndClearKeepsTheUsername() {
        val prefs = ApplicationProvider.getApplicationContext<Application>().getSharedPreferences("test.gate.restart", 0)
        GateStore(prefs).set("gate-tok", "alice")

        val again = GateStore(prefs)
        assertEquals("gate-tok", again.token)
        assertEquals("alice", again.username)

        again.clear()
        assertNull(again.token)
        assertNull(GateStore(prefs).token)
        assertEquals("alice", GateStore(prefs).username)
    }

    @Test
    fun withoutStorageTheTokenLivesInMemory() {
        val memory = GateStore(null)
        memory.set("gate-tok", "alice")
        assertEquals("gate-tok", memory.token)
        memory.clear()
        assertNull(memory.token)
    }
}
