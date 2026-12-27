/// What the Keyboard Shortcuts window lists.
enum AppShortcuts {
    static let all: [ShortcutSection] = [
        ShortcutSection("While Music is playing", [
            .init("Volume Up", "Volume Down", action: "Change Music's volume instead of the system volume"),
        ]),
        ShortcutSection("While the menu is open", [
            .init("⌘Q", action: "Quit AudioControl"),
        ]),
    ]
}
