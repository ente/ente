package io.ente.photos.lab

import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.platform.app.InstrumentationRegistry
import io.ente.accounts.accountReader
import java.net.HttpURLConnection
import java.net.URL
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LoginTest {
    private val instrumentation
        get() = InstrumentationRegistry.getInstrumentation()

    private val arguments
        get() = InstrumentationRegistry.getArguments()

    private val email
        get() = requireNotNull(arguments.getString("email"))

    private val otherEmail = "arun@example.org"

    @Test
    fun testLoginAndStartSignup() {
        launch()
        submitLogin(email)
        waitForAccount(email)
        openAccounts("Add account")
        click("Sign up")
        waitFor { it.isCheckable }
        setField(otherEmail)
        click("I agree to the terms of service and privacy policy")
        click("Continue")
        waitFor { it.text?.toString() == "Verify email" }
        setField("123456")
        waitFor { it.text?.toString() == "Create password" }
    }

    @Test
    fun testResumeSignupAndSwitchAccounts() {
        launch()
        waitForAccount(email)
        openAccounts("Resume signup")
        waitFor { it.text?.toString() == "Create password" }
        setField("museum-account-fixture-password")
        setField("museum-account-fixture-password", index = 1)
        click("Create account")
        waitFor { it.text?.toString() == "Recovery key" }
        click("Continue")
        click("I have saved my recovery key")
        waitForAccount(otherEmail)
        openAccounts("Switch to $email")
        waitForAccount(email)
        val app = instrumentation.targetContext.applicationContext as PhotosLab
        runBlocking {
            val saved = app.accounts.snapshot()
            val other = saved.logins.single { it.email == otherEmail }
            accountReader(app, app.clientPackage, BuildConfig.VERSION_NAME).use { reader ->
                assertTrue(reader.devices(other.id).any { it.current })
            }
            assertEquals(saved, app.accounts.snapshot())
        }
    }

    @Test
    fun testRestoreAndLogout() {
        val control = requireNotNull(arguments.getString("raceControl"))
        request("$control/expire")
        launch(control)
        waitForAccount(email)
        openAccounts("Settings")
        click("Active sessions")
        click("Switch to $otherEmail")
        waitForAccount(otherEmail)
        openAccounts("Log in again as $email")
        submitPassword()
        waitForAccount(email)
        logout()
        click("Switch to $otherEmail")
        waitForAccount(otherEmail)
        openAccounts("Settings")
        click("Active sessions")
        waitFor { it.text?.toString() == "This device" }
        click("Back")
        confirmLogout()
        waitForLogin()
    }

    @Test
    fun testLoginAfterSignup() {
        launch()
        waitForLogin()
        submitLogin(otherEmail)
        waitForAccount(otherEmail)
        logout()
        waitForLogin()
    }

    private fun openAccounts(action: String) {
        click("Accounts")
        click(action)
    }

    private fun logout() {
        openAccounts("Settings")
        confirmLogout()
    }

    private fun confirmLogout() {
        click("Log out")
        waitFor { it.text?.toString()?.startsWith("Log out of ") == true }
        click("Log out")
    }

    @Test
    fun testLateLoginAfterCancellation() = runBlocking {
        val origin = requireNotNull(arguments.getString("raceServer"))
        val control = requireNotNull(arguments.getString("raceControl"))
        val activity = launch(origin)

        fun holdLogin() {
            submitLogin(email)
            request("$control/held")
        }

        holdLogin()
        click("Back")
        waitForLogin()
        assertEquals("revoked", request("$control/release"))
        waitForLogin()

        holdLogin()
        instrumentation.runOnMainSync { activity.finish() }
        withTimeout(10_000) { while (!activity.isDestroyed) delay(50) }
        assertEquals("revoked", request("$control/release"))
        launch(origin)
        waitForLogin()
    }

    private fun launch(
        origin: String = requireNotNull(arguments.getString("server"))
    ): android.app.Activity {
        val app = instrumentation.targetContext.applicationContext as PhotosLab
        app.testServer = origin
        return instrumentation.startActivitySync(
            Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }

    private fun submitLogin(address: String) {
        setField(address)
        click("Continue")
        submitPassword()
    }

    private fun submitPassword() {
        waitFor { it.contentDescription?.toString() == "Enter your password" }
        setField("museum-account-fixture-password")
        click("Log in")
    }

    private fun waitForAccount(address: String) {
        waitFor { it.stateDescription?.toString() == "Signed in as $address" }
    }

    private fun waitForLogin() {
        waitFor { it.text?.toString() == "Login to Ente" }
    }

    private fun request(url: String): String {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = 60_000
        connection.readTimeout = 60_000
        return try {
            connection.inputStream.bufferedReader().use { it.readText() }
        } finally {
            connection.disconnect()
        }
    }

    private fun setField(text: String, index: Int = 0) {
        val field = waitFor { it.isEditable && it.isEnabled }
        val input =
            if (index == 0) field else waitFor { it.isEditable && it.isEnabled && it != field }
        assertTrue(
            input.performAction(
                AccessibilityNodeInfo.ACTION_SET_TEXT,
                Bundle().apply {
                    putCharSequence(
                        AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                        text,
                    )
                },
            )
        )
    }

    private fun click(label: String) {
        var node = waitFor {
            (it.contentDescription?.toString() == label || it.text?.toString() == label) &&
                generateSequence(it) { parent -> parent.parent }
                    .any { parent -> parent.isClickable && parent.isEnabled }
        }
        while (!node.isClickable) node = checkNotNull(node.parent)
        assertTrue(node.isEnabled)
        assertTrue(node.performAction(AccessibilityNodeInfo.ACTION_CLICK))
    }

    private fun waitFor(predicate: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo {
        val deadline = SystemClock.uptimeMillis() + 20_000
        while (SystemClock.uptimeMillis() < deadline) {
            find(instrumentation.uiAutomation.rootInActiveWindow, predicate)?.let {
                return it
            }
            SystemClock.sleep(50)
        }
        error("Expected account control was not visible")
    }

    private fun find(
        node: AccessibilityNodeInfo?,
        predicate: (AccessibilityNodeInfo) -> Boolean,
    ): AccessibilityNodeInfo? {
        if (node == null) return null
        if (predicate(node)) return node
        for (index in 0 until node.childCount) {
            find(node.getChild(index), predicate)?.let {
                return it
            }
        }
        return null
    }
}
