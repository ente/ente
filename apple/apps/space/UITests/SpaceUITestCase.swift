import XCTest

@MainActor
class SpaceUITestCase: XCTestCase {
    let app = XCUIApplication()

    func tap(_ label: String) {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 20), label)
        button.tap()
    }

    func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(text)
    }

    func expect(_ text: String, timeout: TimeInterval = 20) {
        XCTAssertTrue(element(text).waitForExistence(timeout: timeout), text)
    }

    func element(_ label: String) -> XCUIElement {
        app.descendants(matching: .any)[label].firstMatch
    }

    func expectGone(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForNonExistence(timeout: 20), element.description)
    }

    func signIn(_ email: String, _ password: String) {
        tap("Log in")
        type(email, into: app.textFields.firstMatch)
        tap("Continue")
        type(password, into: app.secureTextFields.firstMatch)
        tap("Log in")
    }

    func logOut() {
        tap("Log out")
        app.sheets.buttons["Log out"].tap()
        XCTAssertTrue(app.buttons["Create your Space"].waitForExistence(timeout: 60))
    }

    func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
