import Foundation
import XCTest

@testable import ThalovantSDK

/// A question's explicit timeout bounds the whole call on a `HubSession`:
/// waiting for the call before it, connecting, sending and collecting.
final class QuestionTimeoutTests: XCTestCase {
    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.locked { count } }
        func next() -> Int {
            lock.locked {
                count += 1
                return count
            }
        }
    }

    private func assertTimesOut(_ asking: () async throws -> ThalovantReply, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await asking()
            XCTFail("the question was answered", file: file, line: line)
        } catch let error as ThalovantTimeoutError {
            XCTAssertEqual(error.kind, .other, file: file, line: line)
        } catch {
            XCTFail("threw \(error)", file: file, line: line)
        }
    }

    func testTheFirstReconnectEndsWithTheQuestionsTimeout() async throws {
        let session = HubSession(
            connect: {
                try await Task.sleep(nanoseconds: 8_000_000_000)
                throw ThalovantConnectionError("Could not reach the hub.")
            }, warm: false)
        let began = questionClock()
        await assertTimesOut { try await session.ask("hello", timeout: 0.5) }
        XCTAssertLessThan(questionClock() - began, 3)
        await session.close()
    }

    func testAQueuedQuestionIsNotSentAfterItsTimeoutAndLeavesTheLinkUp() async throws {
        let fake = RuntimeFake()
        let gate = AsyncGate()
        fake.emitAction = { _ in try await gate.wait(timeout: nil, timeoutError: nil) }
        let client = try fakeClient(fake)
        let builds = Count()
        let session = HubSession(
            connect: {
                _ = builds.next()
                try await client.connect()
                return client
            }, warm: false)
        let ahead = Task { try await session.emit("ahead") }
        try await eventually { fake.emitted.count == 1 }
        let began = questionClock()
        await assertTimesOut { try await session.ask("turn on the lamp", timeout: 0.3) }
        XCTAssertLessThan(questionClock() - began, 3)
        gate.open()
        try await ahead.value
        XCTAssertTrue(session.held)
        XCTAssertEqual(builds.value, 1)
        XCTAssertEqual(fake.emitted.map(\.name), ["ahead"])
        await session.close()
    }
}
