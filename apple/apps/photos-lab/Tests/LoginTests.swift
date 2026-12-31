import XCTest

@MainActor
final class LoginTests: XCTestCase {
    private let app = XCUIApplication()
    private let environment = ProcessInfo.processInfo.environment

    func testSignupSwitchAndLogout() async throws {
        let first = try launch("ENTE_TEST_API_ORIGIN")
        let second = "mira@example.org"
        submitLogin(first)
        waitForAccount(first)
        openAccounts("Add account")
        let email = app.textFields.firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        app.buttons["Sign up"].tap()
        email.tap()
        email.typeText(second)
        XCTAssertFalse(app.buttons["Continue"].isEnabled)
        app.switches.firstMatch.tap()
        app.buttons["Continue"].tap()
        let code = app.textFields["Verification code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        code.typeText("123456")
        let createPassword = app.staticTexts["Create password"]
        XCTAssertTrue(createPassword.waitForExistence(timeout: 10))

        app.terminate()
        app.launch()
        waitForAccount(first)
        openAccounts("Resume signup")
        XCTAssertTrue(createPassword.waitForExistence(timeout: 10))
        for index in 0...1 {
            let field = app.secureTextFields.element(boundBy: index)
            field.tap()
            field.typeText("museum-account-fixture-password")
        }
        app.buttons["Create account"].tap()
        let recoveryKey = app.staticTexts["Recovery key"]
        XCTAssertTrue(recoveryKey.waitForExistence(timeout: 120))
        app.buttons["Continue"].tap()
        app.buttons["I have saved my recovery key"].tap()
        waitForAccount(second)
        openAccounts("Switch to \(first)")
        waitForAccount(first)
        app.terminate()
        let control = try controlURL()
        let (_, response) = try await URLSession.shared.data(
            from: control.appending(path: "expire"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        app.launchEnvironment["ENTE_API_ORIGIN"] = control.absoluteString
        app.launch()
        waitForAccount(first)
        openAccounts("Active sessions")
        let switchAccount = app.buttons["Switch to \(second)"]
        XCTAssertTrue(switchAccount.waitForExistence(timeout: 10))
        switchAccount.tap()
        waitForAccount(second)
        openAccounts("Log in again as \(first)")
        submitPassword()
        waitForAccount(first)
        app.launchEnvironment["ENTE_API_ORIGIN"] = environment["ENTE_TEST_API_ORIGIN"]
        logout()
        let choose = app.buttons["Switch to \(second)"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        waitForAccount(second)
        openAccounts("Active sessions")
        XCTAssertTrue(app.staticTexts["This device"].waitForExistence(timeout: 10))
        app.buttons["Back"].tap()
        confirmLogout()
        verifySignedOutAfterRelaunch()
        submitLogin(second)
        waitForAccount(second)
        logout()
        verifySignedOutAfterRelaunch()
    }

    private func openAccounts(_ action: String) {
        app.buttons["Accounts"].tap()
        app.buttons[action].tap()
    }

    private func logout() {
        app.buttons["Accounts"].tap()
        confirmLogout()
    }

    private func confirmLogout() {
        app.buttons["Log out"].tap()
        app.sheets.buttons["Log out"].tap()
    }

    private func controlURL() throws -> URL {
        let control = try XCTUnwrap(environment["ENTE_TEST_RACE_CONTROL"])
        return try XCTUnwrap(
            URL(string: control).flatMap { $0.host == "127.0.0.1" ? $0 : nil })
    }

    func testBackRevokesLateLogin() async throws {
        let email = try launch("ENTE_TEST_RACE_ORIGIN")
        let origin = try controlURL()
        submitLogin(email)
        let (_, held) = try await URLSession.shared.data(from: origin.appending(path: "held"))
        XCTAssertEqual((held as? HTTPURLResponse)?.statusCode, 200)
        app.buttons["Back"].tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        let (result, _) = try await URLSession.shared.data(from: origin.appending(path: "release"))
        XCTAssertEqual(String(decoding: result, as: UTF8.self), "revoked")

        verifySignedOutAfterRelaunch()
    }

    private func verifySignedOutAfterRelaunch() {
        let email = app.textFields.firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(email.waitForExistence(timeout: 5))
    }

    private func launch(_ key: String) throws -> String {
        guard let server = environment[key], server.hasPrefix("http://127.0.0.1:"),
            let email = environment["ENTE_TEST_EMAIL"], email.hasSuffix("@example.org")
        else { throw XCTSkip("Requires a temporary Museum account") }
        app.launchEnvironment["ENTE_API_ORIGIN"] = server
        app.launch()
        return email
    }

    private func submitLogin(_ email: String) {
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(email)
        app.buttons["Continue"].tap()
        submitPassword()
    }

    private func submitPassword() {
        let password = app.secureTextFields.firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        password.tap()
        password.typeText("museum-account-fixture-password")
        app.buttons["Log in"].tap()
    }

    private func waitForAccount(_ email: String) {
        let account = app.buttons.matching(
            NSPredicate(format: "label == 'Accounts' AND value == %@", email))
        XCTAssertTrue(account.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 120))
    }
}
