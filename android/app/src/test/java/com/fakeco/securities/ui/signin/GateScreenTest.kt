package com.fakeco.securities.ui.signin

import android.app.Application
import androidx.compose.runtime.Composable
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.fakeco.securities.ui.FakeCoTheme
import com.github.takahirom.roborazzi.captureRoboImage
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The demo access screen: its buttons, and screenshots (app/build/outputs/roborazzi/Gate_*.png). */
@RunWith(AndroidJUnit4::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w411dp-h891dp-xxhdpi", application = Application::class)
class GateScreenTest {
    @get:Rule val compose = createComposeRule()

    private fun screen(
        username: String = "",
        password: String = "",
        expired: Boolean = false,
        busy: Boolean = false,
        error: String? = null,
        onSubmit: () -> Unit = {},
        onOpenSettings: () -> Unit = {},
    ): @Composable () -> Unit = {
        FakeCoTheme {
            GateScreen(username, {}, password, {}, expired, busy, error, "http://10.0.2.2:30080", onSubmit, onOpenSettings)
        }
    }

    private fun shot(name: String, dark: Boolean, content: @Composable () -> Unit) {
        RuntimeEnvironment.setQualifiers(if (dark) "+night" else "+notnight")
        captureRoboImage("build/outputs/roborazzi/Gate_${name}_${if (dark) "dark" else "light"}.png", content = content)
    }

    @Test
    fun signInIsOffWithoutAPassword() {
        compose.setContent(screen(username = "alice"))
        compose.onNodeWithText(GATE_SIGN_IN_LABEL).assertIsNotEnabled()
    }

    @Test
    fun signInIsOffWithoutAUsername() {
        compose.setContent(screen(password = "s3cret"))
        compose.onNodeWithText(GATE_SIGN_IN_LABEL).assertIsNotEnabled()
    }

    @Test
    fun signInIsOnWithBoth() {
        compose.setContent(screen(username = "alice", password = "s3cret"))
        compose.onNodeWithText(GATE_SIGN_IN_LABEL).assertIsEnabled()
    }

    @Test
    fun signInIsOffWhileBusy() {
        compose.setContent(screen(username = "alice", password = "s3cret", busy = true))
        compose.onNodeWithText(GATE_SIGN_IN_LABEL).assertIsNotEnabled()
    }

    @Test
    fun theButtonsCallBack() {
        val calls = mutableListOf<String>()
        compose.setContent(screen(username = "alice", password = "s3cret", onSubmit = { calls += "submit" }, onOpenSettings = { calls += "settings" }))

        compose.onNodeWithText(GATE_SIGN_IN_LABEL).performClick()
        compose.onNodeWithText("Server settings").performClick()

        assertEquals(listOf("submit", "settings"), calls)
    }

    @Test
    fun onlyThePasswordFieldIsMarkedAsAPassword() {
        compose.setContent(screen(username = "alice", password = "s3cret"))
        // Marks it for accessibility services and for the keyboard; the dots are drawn by PasswordVisualTransformation.
        compose.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsProperties.Password)).assertCountEquals(1)
    }

    @Test fun emptyLight() = shot("empty", false, screen())

    @Test fun emptyDark() = shot("empty", true, screen())

    @Test fun wrongPasswordLight() = shot("wrong_password", false, screen("alice", "nope", error = "Wrong username or password."))

    @Test fun expiredDark() = shot("expired", true, screen("alice", expired = true))

    @Test fun busyLight() = shot("busy", false, screen("alice", "s3cret", busy = true))
}
