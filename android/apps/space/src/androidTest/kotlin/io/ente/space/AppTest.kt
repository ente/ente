package io.ente.space

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertTrue

open class AppTest {
    private val instrumentation
        get() = InstrumentationRegistry.getInstrumentation()

    protected fun launch(): Activity =
        instrumentation.startActivitySync(
            Intent(instrumentation.targetContext, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("server", InstrumentationRegistry.getArguments().getString("server"))
        )

    protected fun signIn(email: String, password: String) {
        click("Log in")
        waitForText("Log in to Ente")
        setField(email)
        click("Continue")
        waitFor { it.contentDescription?.toString() == "Enter your password" }
        setField(password)
        click("Log in")
    }

    protected fun openProfile(name: String) {
        click("Your profile")
        waitForField(name)
    }

    protected fun waitForField(text: String) = waitFor {
        it.isEditable && it.text?.toString() == text
    }

    protected fun setField(text: String, index: Int = 0) {
        val field = waitFor { it.isEditable && it.isEnabled }
        set(
            if (index == 0) field else waitFor { it.isEditable && it.isEnabled && it != field },
            text,
        )
    }

    protected fun set(field: AccessibilityNodeInfo, text: String) {
        val value =
            Bundle().apply {
                putCharSequence(
                    AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                    text,
                )
            }
        assertTrue(field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, value))
    }

    protected fun click(label: String) =
        act(AccessibilityNodeInfo.ACTION_CLICK) { it.isLabelled(label) }

    private fun act(
        action: Int,
        index: Int = 0,
        matches: (AccessibilityNodeInfo) -> Boolean,
    ) {
        waitUntil {
            val control =
                nodes().filter(matches).mapNotNull { it.nearest(action) }.elementAtOrNull(index)
            control?.takeIf { it.performAction(action) }
        }
    }

    private fun AccessibilityNodeInfo.nearest(action: Int): AccessibilityNodeInfo? =
        generateSequence(this) { it.parent }
            .firstOrNull { node -> node.isEnabled && node.actionList.any { it.id == action } }

    protected fun waitForText(text: String) {
        waitFor { it.isLabelled(text) }
    }

    protected fun AccessibilityNodeInfo.isLabelled(label: String) =
        contentDescription?.toString() == label || text?.toString() == label

    protected fun waitFor(predicate: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo =
        waitUntil {
            nodes().firstOrNull(predicate)
        }

    protected fun <T : Any> waitUntil(find: () -> T?): T {
        val deadline = SystemClock.uptimeMillis() + Patience
        while (SystemClock.uptimeMillis() < deadline) {
            find()?.let {
                return it
            }
            SystemClock.sleep(50)
        }
        val visible = nodes().mapNotNull { it.contentDescription ?: it.text }.toList()
        error("Expected control was not visible among $visible")
    }

    // Compose sends no event for a label that changes and changes back within a moment, so a copy
    // read in between would stay in the cache.
    private fun nodes(): Sequence<AccessibilityNodeInfo> {
        val automation = instrumentation.uiAutomation
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) automation.clearCache()
        return automation.rootInActiveWindow?.withChildren().orEmpty()
    }

    private fun AccessibilityNodeInfo.withChildren(): Sequence<AccessibilityNodeInfo> = sequence {
        yield(this@withChildren)
        for (index in 0 until childCount) getChild(index)?.let { yieldAll(it.withChildren()) }
    }

    private companion object {
        const val Patience = 30_000L
    }
}
