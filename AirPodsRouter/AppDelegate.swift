import Cocoa
import os

@available(macOS 15.0, *)
class AppDelegate: NSObject, NSApplicationDelegate {
    /// Builds ≤1.0 shipped without CFBundleIdentifier, so AppKit stored their
    /// preferences under the bare process name instead of the bundle ID.
    private static let legacyDefaultsDomain = "AirPodsRouter"
    private static let legacyMigratedKey = "migratedLegacyDefaults"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        migrateLegacyDefaults()
        if UserDefaults.standard.object(forKey: "isEnabled") == nil {
            UserDefaults.standard.set(true, forKey: "isEnabled")
        }
        AudioRouterService.shared.startMonitoring()
        if UserDefaults.standard.bool(forKey: "isEnabled") {
            AudioRouterService.shared.applyRoutingRule()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AudioRouterService.shared.stopMonitoring()
    }

    private func migrateLegacyDefaults() {
        let standard = UserDefaults.standard
        guard !standard.bool(forKey: Self.legacyMigratedKey) else { return }
        defer { standard.set(true, forKey: Self.legacyMigratedKey) }

        guard let legacy = UserDefaults(suiteName: Self.legacyDefaultsDomain) else { return }
        if standard.object(forKey: "isEnabled") == nil, let enabled = legacy.object(forKey: "isEnabled") as? Bool {
            standard.set(enabled, forKey: "isEnabled")
        }
        // The old login item is keyed to the old code identity, so re-register
        // under the real bundle ID to keep launch-at-login working after update.
        if legacy.bool(forKey: "launchAtLogin"), !LaunchAtLoginService.isEnabled {
            LaunchAtLoginService.enable()
        }
        Log.app.notice("✅ [AppDelegate] Migrated legacy defaults from '\(Self.legacyDefaultsDomain, privacy: .public)'")
    }
}
