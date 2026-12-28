import Foundation
import Testing

@testable import Space

@Test
func usernameRulesAnswerWithoutTheServer() {
    #expect(validateUsername(username: "abc") == .short)
    #expect(validateUsername(username: String(repeating: "a", count: 31)) == .long)
    #expect(validateUsername(username: "Noor") == .characters)
    #expect(validateUsername(username: ".noor") == .characters)
    #expect(validateUsername(username: "entefan") == .reserved)
    #expect(validateUsername(username: "noor_9.k") == nil)
}

@Test @MainActor
func aPictureOnScreenOutlivesTheCache() async throws {
    let pictures = SpacePictures()
    let source = FakeSpace()
    pictures.attach(source)
    let id = "test-image"
    var print = await pictures.image(id, filling: CGSize(width: 800, height: 800))
    let printWidth = try #require(print).size.width
    pictures.cache.removeAllObjects()
    var thumbnail = await pictures.image(id, filling: CGSize(width: 24, height: 24))
    let thumbnailWidth = try #require(thumbnail).size.width
    #expect(thumbnailWidth < printWidth)
    // A released image goes with the run loop's next pass, not at once.
    func settles(at width: CGFloat?) async throws -> Bool {
        for _ in 0..<100 where pictures.decoded(id)?.size.width != width {
            try await Task.sleep(for: .milliseconds(10))
        }
        return pictures.decoded(id)?.size.width == width
    }
    #expect(try await settles(at: printWidth))

    pictures.cache.removeAllObjects()
    withExtendedLifetime(print) {}
    print = nil
    #expect(try await settles(at: thumbnailWidth))
    withExtendedLifetime(thumbnail) {}
    thumbnail = nil
    #expect(try await settles(at: nil))
}
