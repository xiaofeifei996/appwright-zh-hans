import AppIntents

/// Tells the system to re-read the app entities behind "Open <app> in Appwright", so Spotlight and Siri follow the
/// project list. Handed to the live `ProjectStore` as its change hook and run once at launch; the store itself never
/// sees AppIntents.
enum AppShortcutsRefresh {
    @Sendable static func update() {
        AppwrightShortcuts.updateAppShortcutParameters()
    }
}
