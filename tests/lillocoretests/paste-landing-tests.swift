import Foundation
import Testing
@testable import LilloNative

private final class PasteClock: @unchecked Sendable {
    let start = ContinuousClock.now
    var elapsed: Duration = .zero
    var reads = 0
}

struct PasteLandingTests {
    private typealias Field = NativePasteLanding.Field
    private func run(before: Field?, _ read: @escaping @Sendable (Int) -> Field?) async throws -> (Bool, Duration) {
        let clock = PasteClock()
        let landing = NativePasteLanding(before: before, read: { clock.reads += 1; return read(clock.reads) })
        let seen = try await landing.wait(sleep: { clock.elapsed += $0 }, now: { clock.start + clock.elapsed })
        return (seen, clock.elapsed)
    }
    @Test func reportsTheFirstChangeThenLetsTheAppDraw() async throws {
        let before = Field(location: 4, selected: 0, characters: 10)
        let result = try await run(before: before) { $0 < 5 ? before : Field(location: 9, selected: 0, characters: 15) }
        #expect(result.0 && result.1 == .milliseconds(5 * 20 + 60))
    }
    @Test func replacingASelectionCounts() async throws {
        let before = Field(location: 0, selected: 5, characters: 5)
        #expect(try await run(before: before) { _ in Field(location: 5, selected: 0, characters: 5) }.0)
    }
    @Test func unreadableAndUnchangedFieldsStopAtTheirLimits() async throws {
        let hidden = try await run(before: nil) { _ in Issue.record("Unreadable field was polled"); return nil }
        #expect(!hidden.0 && hidden.1 == .milliseconds(250))
        let before = Field(location: 1, selected: 0, characters: nil)
        for reply in [before, nil] {
            let result = try await run(before: before) { _ in reply }
            #expect(!result.0 && result.1 == .milliseconds(700))
        }
    }
}
