package com.fakeco.securities.ui.signin

import android.os.Bundle
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.core.os.bundleOf
import androidx.fragment.app.Fragment
import androidx.fragment.compose.content
import com.fakeco.securities.BuildConfig
import com.fakeco.securities.api.ApiError
import com.fakeco.securities.telemetry.Telemetry
import com.fakeco.securities.ui.FakeCoTheme
import com.fakeco.securities.ui.app
import com.fakeco.securities.ui.navigator
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * Demo access: sign in to the demo gate, then go on to the person picker (or the person's home, when someone
 * is still signed in). Shown when no gate token is stored, or after the server answered `401 gate_required`.
 * When the server says the gate is off, it goes on at once. The server settings work here as on the picker.
 */
class GateFragment : Fragment() {
    override fun onCreateView(inflater: LayoutInflater, container: ViewGroup?, savedInstanceState: Bundle?): View = content {
        val scope = rememberCoroutineScope()
        val reason = requireArguments().getString(ARG_REASON, GateTelemetry.NO_TOKEN)
        var username by rememberSaveable { mutableStateOf(app.gate.username) }
        // Not rememberSaveable: the password does not go into the saved instance state.
        var password by remember { mutableStateOf("") }
        var busy by remember { mutableStateOf(false) }
        var error by remember { mutableStateOf<String?>(null) }
        var attempts by rememberSaveable { mutableStateOf(0) }
        var serverUrl by remember { mutableStateOf(app.settings.serverUrl) }
        var showSettings by rememberSaveable { mutableStateOf(false) }
        val shownAt = rememberSaveable { System.currentTimeMillis() }
        var reported by rememberSaveable { mutableStateOf(false) }

        // With the gate off nobody needs to sign in. A server that cannot be asked (null) gets the form, so the
        // server settings are within reach. A new server is asked again.
        LaunchedEffect(serverUrl) {
            if (app.api.gateEnabled() == false) {
                navigator.gatePassed()
            } else if (!reported) {
                reported = true
                GateTelemetry.shown(reason)
            }
        }

        FakeCoTheme {
            GateScreen(
                username = username,
                onUsernameChange = { username = it },
                password = password,
                onPasswordChange = { password = it },
                expired = reason == GateTelemetry.REQUIRED && attempts == 0,
                busy = busy,
                error = error,
                serverUrl = serverUrl,
                onSubmit = {
                    busy = true
                    error = null
                    scope.launch {
                        try {
                            gateSignIn(app.api, app.gate, username, password, attempts, shownAt)
                            navigator.gatePassed()
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            attempts++
                            val api = e as? ApiError
                            error = gateErrorText(api?.status ?: 0, api?.message)
                            busy = false
                        }
                    }
                },
                onOpenSettings = { showSettings = true },
            )
            if (showSettings) {
                ServerSettingsDialog(
                    serverUrl = app.settings.serverUrl,
                    otlpOverride = app.settings.otlpOverride,
                    defaultServerUrl = BuildConfig.DEFAULT_SERVER_URL,
                    activeOtlpUrl = Telemetry.otlpUrl,
                    sessionId = Telemetry.sessionId,
                    onSave = { server, otlp ->
                        app.settings.serverUrl = server
                        app.settings.otlpOverride = otlp
                        showSettings = false
                        error = null
                        serverUrl = app.settings.serverUrl
                    },
                    onDismiss = { showSettings = false },
                )
            }
        }
    }

    companion object {
        private const val ARG_REASON = "reason"

        /** [reason] is [GateTelemetry.NO_TOKEN] or [GateTelemetry.REQUIRED]. */
        fun newInstance(reason: String) = GateFragment().apply { arguments = bundleOf(ARG_REASON to reason) }
    }
}
