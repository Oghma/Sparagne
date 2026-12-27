import SparagneCore
import Testing

@testable import Sparagne

/// The commands a window's views hear (`App/WindowCommands.swift`).
struct WindowCommandsTests {
    @Test("Nothing was asked of a new window")
    func startsEmpty() {
        #expect(WindowCommands().latest == nil)
    }

    @Test("A command carries what it is about, and the same one again is another request")
    func everySendIsARequest() throws {
        let commands = WindowCommands()
        commands.send(.editHome("casa"))
        let first = try #require(commands.latest)
        #expect(first.command == .editHome("casa"))

        commands.send(.editHome("casa"))
        let second = try #require(commands.latest)
        #expect(second.command == first.command)
        // What the views watch, so the second one is heard too.
        #expect(second.id != first.id)

        commands.send(.loanSheet(.schedule("mutuo")))
        #expect(commands.latest?.command == .loanSheet(.schedule("mutuo")))
        #expect(commands.latest?.command != .loanSheet(.edit("mutuo")))
    }

    @Test("A command reaches its own window and no other")
    func windowsAreApart() {
        let front = WindowCommands()
        let back = WindowCommands()
        front.send(.newLoan)
        #expect(front.latest?.command == .newLoan)
        #expect(back.latest == nil)
    }
}
