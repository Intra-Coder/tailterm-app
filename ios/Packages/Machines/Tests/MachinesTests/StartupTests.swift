import Foundation
import Testing

@MainActor
@Test func startupWaitsForActiveUnlockAndPublishesRecovery() async throws {
    let startup = ProtectedStartup<Int>()
    var stream = startup.states().makeAsyncIterator()
    #expect(await stream.next() == .waiting)
    let failing: () throws -> Int = { throw CocoaError(.fileWriteOutOfSpace) }
    startup.prepare(active: false, unlocked: { true }, make: failing)
    startup.prepare(active: true, unlocked: { false }, make: failing)
    #expect(startup.state == .waiting)
    startup.prepare(active: true, unlocked: { true }, make: failing)
    try #require(await stream.next() == .unavailable(.space))
    startup.prepare(active: true, unlocked: { false }, make: { 3 })
    #expect(startup.state == .unavailable(.space))
    startup.prepare(active: true, unlocked: { true }, make: { throw CocoaError(.fileWriteUnknown) })
    #expect(await stream.next() == .unavailable(.other))
    startup.prepare(active: true, unlocked: { true }, make: { 1 })
    #expect(await stream.next() == .ready)
    #expect(startup.value == 1)
    startup.prepare(active: true, unlocked: { true }, make: failing)
    #expect(startup.state == .ready)
}
