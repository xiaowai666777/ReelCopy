#if canImport(XCTest)
import XCTest

final class AppleTests: XCTestCase {
    func testMediaCopy() async throws {
        try await MediaChecks.run()
    }
}
#endif
