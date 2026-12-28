package io.ente.space

import androidx.compose.ui.unit.IntSize
import io.ente.space.bindings.UsernameProblem
import io.ente.space.bindings.validateUsername
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

// The first three methods share one installation and one test server, in this order, and each runs
// in its own process. Install the APKs from :space:assembleDebug :space:assembleDebugAndroidTest,
// then run a script from rust/ with
//   cargo run -p ente-test-support --bin with-museum -- <script>
// that calls this for each method, with the port from NEXT_PUBLIC_ENTE_ENDPOINT:
//   adb -s emulator-5584 shell am instrument -w -e server http://10.0.2.2:<port>
//     -e class io.ente.space.AccountTest#<method>
//     io.ente.space.demo.test/androidx.test.runner.AndroidJUnitRunner
class AccountTest : AppTest() {
    @Test
    fun testCreateAccountAndSpace() {
        launch()
        click("Create your Space")
        waitForText("Create an Ente account")
        setField(Email)
        click("I agree to the terms of service and privacy policy")
        click("Continue")
        waitForText("Verify email")
        setField("123456")
        waitForText("Create password")
        setField(Password)
        setField(Password, index = 1)
        click("Create account")
        waitForText("Recovery key")
        click("Continue")
        click("I have saved my recovery key")

        waitForText("What do friends call you?")
        setField("River Otter")
        click("Next")
        waitForText("Pick a username")
        set(waitForField("riverotter"), "ente.otter")
        waitForText("@ente.otter is reserved.")
        set(waitForField("ente.otter"), "river.otter")
        waitForText("@river.otter is free.")
        click("Next")
        click("Skip for now")
        openProfile("River Otter")
    }

    @Test
    fun testRelaunchAndRename() {
        launch()
        openProfile("River Otter")
        set(waitForField("River Otter"), "Sea Otter")
        click("Save")
        openProfile("Sea Otter")
    }

    @Test
    fun testLogOutAndSignIn() {
        launch()
        openProfile("Sea Otter")
        click("Log out")
        waitForText("Log out of Space?")
        click("Log out")

        signIn(Email, Password)
        openProfile("Sea Otter")
    }

    @Test
    fun testWelcomeOffersSignUpAndLogin() {
        launch()
        waitForText("More social, less media.")
        waitForText("Everyday photos for your friends and family.")
        waitForText("Create your Space")
        waitForText("Log in")
    }

    @Test
    fun usernameRulesAnswerWithoutTheServer() {
        assertEquals(UsernameProblem.SHORT, validateUsername("abc"))
        assertEquals(UsernameProblem.LONG, validateUsername("a".repeat(31)))
        assertEquals(UsernameProblem.CHARACTERS, validateUsername("Noor"))
        assertEquals(UsernameProblem.CHARACTERS, validateUsername(".noor"))
        assertEquals(UsernameProblem.RESERVED, validateUsername("entefan"))
        assertNull(validateUsername("asha.k"))
    }

    @Test
    fun sizesFitAreEvenAndNeverGrow() {
        fun size(width: Int, height: Int) =
            clipSize(IntSize(width, height)).let { it.width to it.height }
        assertEquals(1920 to 1080, size(3840, 2160))
        assertEquals(1080 to 1920, size(2160, 3840))
        assertEquals(1440 to 1080, size(4032, 3024))
        assertEquals(1080 to 1080, size(3000, 3000))
        assertEquals(1920 to 800, size(3840, 1600))
        assertEquals(1280 to 720, size(1280, 720))
        assertEquals(638 to 358, size(639, 359))
    }

    private companion object {
        const val Email = "otter@example.org"
        const val Password = "museum-account-fixture-password"
    }
}
