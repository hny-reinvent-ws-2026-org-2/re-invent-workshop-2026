package com.fakeco.securities.api

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import androidx.core.content.edit
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * The demo gate token (README "The demo gate"): what `POST /gate/login` returned, kept across restarts
 * in Keystore-backed storage. The password is never stored. [ApiClient] sends [token] as `X-Gate-Token`
 * and drops it when the server answers `401 gate_required`.
 *
 * [username] is only remembered to fill the field of the gate screen the next time; it is not a secret,
 * and it never goes into telemetry.
 *
 * @param prefs where to keep the values; null keeps them in memory only (see [create]).
 */
class GateStore(private val prefs: SharedPreferences?) {
    @Volatile private var memoryToken: String? = prefs?.getString(KEY_TOKEN, null)
    @Volatile private var memoryUsername: String? = prefs?.getString(KEY_USERNAME, null)

    val token: String?
        get() = memoryToken

    val username: String
        get() = memoryUsername.orEmpty()

    fun set(token: String, username: String) {
        prefs?.edit {
            putString(KEY_TOKEN, token)
            putString(KEY_USERNAME, username)
        }
        memoryToken = token
        memoryUsername = username
    }

    /** Drops the token; the username stays so the gate screen can offer it again. */
    fun clear() {
        prefs?.edit { remove(KEY_TOKEN) }
        memoryToken = null
    }

    companion object {
        private const val FILE = "fakeco.gate"
        private const val KEY_TOKEN = "token"
        private const val KEY_USERNAME = "username"
        private const val TAG = "fakeco.gate"

        /**
         * Opens the encrypted file. When the Keystore key and the file no longer match (a restored
         * backup, a changed lock screen on some devices), the file is deleted and made again: the person
         * signs in to the gate once more. When even that fails, the token lives in memory only; it is
         * never written in clear text.
         */
        @Suppress("DEPRECATION") // security-crypto is deprecated upstream; there is no replacement that does this in one call.
        fun create(context: Context): GateStore {
            fun open(): SharedPreferences {
                val key = MasterKey.Builder(context).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build()
                return EncryptedSharedPreferences.create(
                    context,
                    FILE,
                    key,
                    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
                )
            }
            return try {
                GateStore(open())
            } catch (e: Exception) {
                Log.w(TAG, "The encrypted gate store did not open; starting it again", e)
                try {
                    context.deleteSharedPreferences(FILE)
                    GateStore(open())
                } catch (e2: Exception) {
                    Log.w(TAG, "The encrypted gate store is not available; the gate token stays in memory", e2)
                    GateStore(null)
                }
            }
        }
    }
}
