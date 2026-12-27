import SwiftUI

/// Runs `action` on each command sent to the window while the view is on
/// screen. A modifier of its own, so that a command redraws nothing else.
private struct WindowCommandHandler: ViewModifier {
    let action: (WindowCommand) -> Void

    @Environment(WindowCommands.self) private var commands

    func body(content: Content) -> some View {
        content.onChange(of: commands.latest?.id) { _, _ in
            if let request = commands.latest { action(request.command) }
        }
    }
}

extension View {
    /// `action` whenever a menu item, the palette or a button of this window
    /// sends a command (`WindowCommands`). Every handler hears every command
    /// and takes its own.
    func onWindowCommand(perform action: @escaping (WindowCommand) -> Void) -> some View {
        modifier(WindowCommandHandler(action: action))
    }
}
