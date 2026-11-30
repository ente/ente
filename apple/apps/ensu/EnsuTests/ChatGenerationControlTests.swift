import XCTest
import os

@testable import Ensu

final class ChatGenerationControlTests: XCTestCase {
    func testCancelDuringPreparationInvalidatesIt() {
        let control = ChatGenerationControl()
        let actions = recordActions(control)

        control.cancel(invalidatePreparation: false)

        XCTAssertEqual(actions.withLock { $0 }, ["cancel"])
        XCTAssertThrowsError(try control.beginAnswer())
    }

    func testCancelDuringAnswerStopsTheTurn() throws {
        let control = ChatGenerationControl()
        let actions = recordActions(control)
        try control.beginAnswer()

        control.cancel(invalidatePreparation: false)

        XCTAssertEqual(actions.withLock { $0 }, ["stop"])
        XCTAssertThrowsError(try control.checkCancellation())
    }

    func testInvalidationDuringAnswerCancelsPreparation() throws {
        let control = ChatGenerationControl()
        let actions = recordActions(control)
        try control.beginAnswer()

        control.cancel(invalidatePreparation: true)

        XCTAssertEqual(actions.withLock { $0 }, ["cancel"])
    }

    func testStopReachesATurnRegisteredAfterCancellation() throws {
        let control = ChatGenerationControl()
        let count = OSAllocatedUnfairLock(initialState: 0)
        try control.beginAnswer()
        control.cancel(invalidatePreparation: false)

        control.setTurn { count.withLock { $0 += 1 } }
        control.clearPreparationCancellation()
        control.cancel(invalidatePreparation: false)

        XCTAssertEqual(count.withLock { $0 }, 1)
    }

    private func recordActions(_ control: ChatGenerationControl) -> OSAllocatedUnfairLock<[String]>
    {
        let actions = OSAllocatedUnfairLock(initialState: [String]())
        control.setPreparationCancellation { actions.withLock { $0.append("cancel") } }
        control.setTurn { actions.withLock { $0.append("stop") } }
        return actions
    }
}
