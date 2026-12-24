import Foundation

/// Tab moves between the launcher and the clipboard; a sub-screen exits to the launcher.
enum PaletteTabAction: Equatable {
    /// The typed text rides along, because both ends narrow their own list by the same query.
    case carryQuery(PaletteMode)

    static func resolve(mode: PaletteMode, clipboardEnabled: Bool) -> Self {
        // A stop that is off leaves the ring, so Tab skips it rather than opening nothing.
        mode == .launcher && clipboardEnabled ? .carryQuery(.clipboard) : .carryQuery(.launcher)
    }
}
