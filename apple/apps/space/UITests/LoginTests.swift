import XCTest

final class LoginTests: SpaceUITestCase {
    private let password = "museum-account-fixture-password"

    func testAccountAndProfileSurviveRelaunchAndLogout() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["ENTE_TEST_API_ORIGIN"],
            server.hasPrefix("http://127.0.0.1:"),
            let suffix = environment["ENTE_TEST_EMAIL_SUFFIX"],
            let code = environment["ENTE_TEST_EMAIL_CODE"]
        else { throw XCTSkip("Requires a temporary Museum") }
        let email = "space-login" + suffix
        app.launchEnvironment["ENTE_API_ORIGIN"] = server
        app.launch()

        tap("Create your Space")
        expect("Create an Ente account")
        type(email, into: app.textFields.firstMatch)
        app.switches.firstMatch.tap()
        tap("Continue")
        type(code, into: app.textFields["Verification code"])
        XCTAssertTrue(app.staticTexts["Create password"].waitForExistence(timeout: 20))
        for index in 0...1 { type(password, into: app.secureTextFields.element(boundBy: index)) }
        tap("Create account")
        XCTAssertTrue(app.staticTexts["Recovery key"].waitForExistence(timeout: 120))
        tap("Continue")
        tap("I have saved my recovery key")

        let nameStep = app.staticTexts["What do friends call you?"]
        XCTAssertTrue(nameStep.waitForExistence(timeout: 60))
        type("River Otter", into: app.textFields["Your name"])
        tap("Next")
        XCTAssertTrue(app.staticTexts["@riverotter is free."].waitForExistence(timeout: 20))
        tap("Next")
        tap("Skip for now")
        expect("No photos yet.", timeout: 60)
        snap("empty")
        expectProfile("River Otter")

        app.terminate()
        app.launch()
        expectProfile("River Otter")
        XCTAssertTrue(app.staticTexts["@riverotter"].exists)

        tap("Edit profile")
        type(" Rao", into: app.textFields["Your name"])
        tap("Save")
        XCTAssertTrue(app.staticTexts["River Otter Rao"].waitForExistence(timeout: 20))

        logOut()
        signIn(email, password)
        expectProfile("River Otter Rao")
        XCTAssertFalse(nameStep.exists)
    }

    private func expectProfile(_ name: String) {
        let you = app.buttons["You"]
        XCTAssertTrue(you.waitForExistence(timeout: 60))
        you.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 20))
    }
}
