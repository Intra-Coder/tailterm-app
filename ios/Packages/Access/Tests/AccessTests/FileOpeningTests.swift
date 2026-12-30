@testable import Access
import AccessTesting
import Testing

extension ChannelEndTests {
    @Test func cancellingOneFileOpeningReleasesItsWorker() async throws {
        let world = World()
        let link = try await world.connect(World.desk, .files)
        let visit = try await link.openFiles()
        let connection = world.last
        connection.holdsFileOpenings = true
        let pending = Task { try await link.openFiles() }
        await until { connection.openCalls == 2 && connection.blockedCalls == 2 }
        pending.cancel()
        await #expect(throws: AccessError.cancelled) { try await pending.value }
        await until { connection.blockedCalls == 1 }
        let command = try await visit.run([1])
        #expect(await command.read() == .ended(.exited(0)))
        #expect(connection.ended == nil)
        await link.close()
    }

    @Test func aDropIsNotTheEndOfAFileCommand() async throws {
        let world = World()
        world.transport.script.command = { _, _ in }
        let link = try await world.connect(World.desk, .files)
        let visit = try await link.openFiles()
        let command = try await visit.run([1])
        world.last.channels[0].finish(.eof)
        world.last.end(.dropped)
        #expect(await command.read() == .ended(.lost(.dropped)))
        #expect(await visit.end() == .failed(.dropped))
        await #expect(throws: AccessError.dropped) { try await visit.run([2]) }
    }
}
