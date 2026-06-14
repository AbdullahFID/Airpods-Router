//
//  AppPolicyService.swift
//  AirPodsRouter
//
//  Auto-manage spatializer: off for native apps, on for Chromium browsers.
//  Requires macOS 15+
//

import Foundation
import AppKit
import Combine

@available(macOS 15.0, *)
final class AppPolicyService: ObservableObject {

    static let shared = AppPolicyService()

    @Published var autoManage = UserDefaults.standard.bool(forKey: "spatial.auto") {
        didSet { UserDefaults.standard.set(autoManage, forKey: "spatial.auto") }
    }

    private let nativeSupported: Set<String> = [
        "com.apple.Safari", "com.apple.Music", "com.apple.TV", "com.apple.podcasts"
    ]

    private let injectByDefault: Set<String> = [
        "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "org.chromium.Chromium"
    ]

    private init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            self.handleFrontChange(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        handleFrontChange(NSWorkspace.shared.frontmostApplication)
    }

    private func handleFrontChange(_ app: NSRunningApplication?) {
        guard autoManage else { return }
        guard let bundleID = app?.bundleIdentifier else { return }

        if nativeSupported.contains(bundleID) {
            SpatialAudioService.shared.mode = .off
            ScreenAudioCaptureService.shared.stop()
            SpatialAudioService.shared.lastNote = "Native app → spatializer off"
            return
        }

        if injectByDefault.contains(bundleID) {
            ScreenAudioCaptureService.shared.targetAppBundleID = bundleID
            ScreenAudioCaptureService.shared.stop()
            ScreenAudioCaptureService.shared.start()
            SpatialAudioService.shared.start()
            // Restore last manual choice (default Head Tracked)
            let last = UserDefaults.standard.string(forKey: "spatial.lastManual")
            SpatialAudioService.shared.mode =
                SpatialAudioService.Mode(rawValue: last ?? SpatialAudioService.Mode.headTracked.rawValue) ?? .headTracked
        }
    }

    func rememberManual(_ mode: SpatialAudioService.Mode) {
        UserDefaults.standard.set(mode.rawValue, forKey: "spatial.lastManual")
    }
}
