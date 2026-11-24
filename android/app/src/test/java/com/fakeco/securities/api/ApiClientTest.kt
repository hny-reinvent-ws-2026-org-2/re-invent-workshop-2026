package com.fakeco.securities.api

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.fakeco.securities.AppSettings
import kotlinx.coroutines.test.runTest
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class ApiClientTest {
    private val server = MockWebServer()
    private lateinit var session: SessionStore
    private lateinit var gate: GateStore
    private lateinit var api: ApiClient

    @Before
    fun setUp() {
        server.start()
        val ctx = RuntimeEnvironment.getApplication()
        val settings = AppSettings(ctx).apply { serverUrl = server.url("/").toString() }
        session = SessionStore(ctx)
        gate = GateStore(ctx.getSharedPreferences("test.gate", 0))
        api = ApiClient(settings, session, gate, "0.2.0-demo")
    }

    @After
    fun tearDown() {
        server.close()
    }

    @Test
    fun `chat posts the spec body with token and app version`() = runTest {
        session.set("tok-1", Person("CUS-0001", Role.CUSTOMER, "Dana Ruiz"))
        server.enqueue(
            MockResponse.Builder()
                .body("""{"conversation_id": "c1", "message": {"id": 9, "role": "assistant", "text": "Hi", "cards": []}}""")
                .build(),
        )

        val res = api.chat(null, "Show my portfolio", chip = true)

        val req = server.takeRequest()
        assertEquals("/api/chat", req.url.encodedPath)
        assertEquals("Bearer tok-1", req.headers["Authorization"])
        assertEquals("0.2.0-demo", req.headers["x-app-version"])
        assertEquals("""{"conversation_id":null,"message":"Show my portfolio","chip":true}""", req.body!!.utf8())
        assertEquals("c1", res.response.conversationId)
    }

    @Test
    fun `401 with a token signs out and the error carries the server message`() = runTest {
        session.set("old", Person("CUS-0001", Role.CUSTOMER, "Dana Ruiz"))
        var unauthorized = false
        api.onUnauthorized = { unauthorized = true }
        server.enqueue(
            MockResponse.Builder().code(401).body("""{"error": {"code": "unauthorized", "message": "sign in again"}}""").build(),
        )

        try {
            api.summary()
            fail("expected ApiError")
        } catch (e: ApiError) {
            assertEquals(401, e.status)
            assertEquals("unauthorized", e.code)
            assertEquals("sign in again", e.message)
        }
        assertTrue(unauthorized)
    }

    private fun gateRequired() =
        server.enqueue(
            MockResponse.Builder().code(401).body("""{"error":{"code":"gate_required","message":"Sign in to the demo first (POST /gate/login)."}}""").build(),
        )

    @Test
    fun `the gate token goes in X-Gate-Token next to the person's bearer token, not in a cookie`() = runTest {
        gate.set("gate-tok", "alice")
        session.set("tok-1", Person("CUS-0001", Role.CUSTOMER, "Dana Ruiz"))
        server.enqueue(MockResponse.Builder().body("[]").build())

        api.notifications()

        val req = server.takeRequest()
        assertEquals("gate-tok", req.headers["X-Gate-Token"])
        assertEquals("Bearer tok-1", req.headers["Authorization"])
        assertEquals(null, req.headers["Cookie"])
    }

    @Test
    fun `without a gate token there is no X-Gate-Token`() = runTest {
        server.enqueue(MockResponse.Builder().body("[]").build())

        api.notifications()

        assertEquals(null, server.takeRequest().headers["X-Gate-Token"])
    }

    @Test
    fun `gate_required drops the gate token, asks for the gate screen and keeps the person signed in`() = runTest {
        gate.set("old-gate", "alice")
        session.set("tok-1", Person("CUS-0001", Role.CUSTOMER, "Dana Ruiz"))
        var gateRequired = 0
        var unauthorized = 0
        api.onGateRequired = { gateRequired++ }
        api.onUnauthorized = { unauthorized++ }
        gateRequired()

        try {
            api.summary()
            fail("expected ApiError")
        } catch (e: ApiError) {
            assertEquals(401, e.status)
            assertEquals("gate_required", e.code)
        }

        assertEquals(1, gateRequired)
        assertEquals(0, unauthorized)
        assertNull(gate.token)
        assertEquals("alice", gate.username)
        assertEquals("tok-1", session.token)
        assertEquals("CUS-0001", session.person.value?.id)
    }

    @Test
    fun `the app's own 401 leaves the gate token alone`() = runTest {
        gate.set("gate-tok", "alice")
        session.set("old", Person("CUS-0001", Role.CUSTOMER, "Dana Ruiz"))
        var gateRequired = false
        var unauthorized = false
        api.onGateRequired = { gateRequired = true }
        api.onUnauthorized = { unauthorized = true }
        server.enqueue(MockResponse.Builder().code(401).body("""{"error":{"code":"unauthorized","message":"sign in again"}}""").build())

        try {
            api.summary()
            fail("expected ApiError")
        } catch (e: ApiError) {
            assertEquals("unauthorized", e.code)
        }

        assertTrue(unauthorized)
        assertFalse(gateRequired)
        assertEquals("gate-tok", gate.token)
    }

    @Test
    fun `gate login posts the credentials outside api without the person's token`() = runTest {
        session.set("tok-1", Person("CUS-0001", Role.CUSTOMER, "Dana Ruiz"))
        server.enqueue(MockResponse.Builder().body("""{"token":"gate-tok","expires_at":1790000000,"username":"alice"}""").build())

        val res = api.gateLogin("alice", "s3cret")

        val req = server.takeRequest()
        assertEquals("POST", req.method)
        assertEquals("/gate/login", req.url.encodedPath)
        assertEquals("""{"username":"alice","password":"s3cret"}""", req.body!!.utf8())
        assertEquals(null, req.headers["Authorization"])
        assertEquals("gate-tok", res.token)
        assertEquals("alice", res.username)
        assertEquals(1790000000L, res.expiresAt)
    }

    @Test
    fun `a wrong gate password is an error that does not sign the person out`() = runTest {
        gate.set("gate-tok", "alice")
        session.set("tok-1", Person("CUS-0001", Role.CUSTOMER, "Dana Ruiz"))
        var callbacks = 0
        api.onUnauthorized = { callbacks++ }
        api.onGateRequired = { callbacks++ }
        server.enqueue(MockResponse.Builder().code(401).body("""{"error":{"code":"gate_login_failed","message":"Wrong username or password."}}""").build())

        try {
            api.gateLogin("alice", "nope")
            fail("expected ApiError")
        } catch (e: ApiError) {
            assertEquals(401, e.status)
            assertEquals("gate_login_failed", e.code)
            assertEquals("Wrong username or password.", e.message)
        }

        assertEquals(0, callbacks)
        assertEquals("gate-tok", gate.token)
        assertEquals("tok-1", session.token)
    }

    @Test
    fun `gateEnabled reads the flag from a 401 or a 200 and is null when unknown`() = runTest {
        server.enqueue(MockResponse.Builder().code(401).body("""{"username": null, "enabled": true}""").build())
        server.enqueue(MockResponse.Builder().code(200).body("""{"username": null, "enabled": false}""").build())
        server.enqueue(MockResponse.Builder().code(502).body("<html>bad gateway</html>").build())

        assertEquals(true, api.gateEnabled())
        assertEquals(false, api.gateEnabled())
        assertNull(api.gateEnabled())
        assertEquals("/gate/whoami", server.takeRequest().url.encodedPath)
        server.close()
        assertNull(api.gateEnabled())
    }

    @Test
    fun `unreachable server is status 0`() = runTest {
        server.close()
        try {
            api.personas()
            fail("expected ApiError")
        } catch (e: ApiError) {
            assertEquals(0, e.status)
            assertEquals("network", e.code)
        }
    }
}
