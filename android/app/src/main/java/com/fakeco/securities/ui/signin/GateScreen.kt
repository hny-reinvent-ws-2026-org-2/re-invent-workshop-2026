// The "Demo access" screen: username and password of the demo gate, before the person picker.
// Drawn from state passed in (GateFragment holds the state), so tests render it.
package com.fakeco.securities.ui.signin

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.fakeco.securities.ui.ErrorBox

const val GATE_SIGN_IN_LABEL = "Sign in"

/**
 * @param expired true when the server turned the old sign-in down (it ended, or the password changed)
 * @param busy a sign-in call is running; the fields and the button are disabled
 * @param error why the last sign-in failed
 * @param serverUrl shown under the form, so a wrong address is easy to spot
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GateScreen(
    username: String,
    onUsernameChange: (String) -> Unit,
    password: String,
    onPasswordChange: (String) -> Unit,
    expired: Boolean,
    busy: Boolean,
    error: String?,
    serverUrl: String,
    onSubmit: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    val canSubmit = !busy && username.isNotBlank() && password.isNotEmpty()
    Scaffold(
        contentWindowInsets = WindowInsets.safeDrawing,
        topBar = {
            TopAppBar(
                title = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        BrandMark()
                        Text("FakeCo Securities", fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 10.dp))
                    }
                },
                actions = { TextButton(onClick = onOpenSettings) { Text("Server settings") } },
            )
        },
    ) { inner ->
        Column(
            Modifier.fillMaxSize().padding(inner).padding(horizontal = 16.dp).verticalScroll(rememberScrollState()),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Column(Modifier.padding(top = 24.dp).widthIn(max = 420.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Demo access", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                Text(
                    "This demo is private. Sign in with the username and password you were given, then pick a person.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (expired) ErrorBox("Your demo access ended. Sign in again.")
                ErrorBox(error)
                OutlinedTextField(
                    value = username,
                    onValueChange = onUsernameChange,
                    label = { Text("Username") },
                    singleLine = true,
                    enabled = !busy,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, imeAction = ImeAction.Next),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = password,
                    onValueChange = onPasswordChange,
                    label = { Text("Password") },
                    singleLine = true,
                    enabled = !busy,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { if (canSubmit) onSubmit() }),
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Button(onClick = onSubmit, enabled = canSubmit) { Text(GATE_SIGN_IN_LABEL) }
                    if (busy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                }
                Text("Server: $serverUrl", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

/** The text for a failed gate sign-in: the server's words for a wrong password or a lockout, ours when it was not reached. */
fun gateErrorText(status: Int, message: String?): String = when (status) {
    0 -> "${message ?: "Could not reach the server."} Check the address under Server settings."
    else -> message ?: "Could not sign in."
}
