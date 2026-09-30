//
//  LaunchAtLoginService.swift
//  AirPodsRouter
//

import Foundation
import ServiceManagement
import os

/// Manages launch-at-login functionality using SMAppService
final class LaunchAtLoginService {
    
    @discardableResult
    static func enable() -> Bool {
        do {
            try SMAppService.mainApp.register()
            Log.app.notice("✅ [LaunchAtLogin] Registered")
            return true
        } catch {
            Log.app.error("❌ [LaunchAtLogin] Failed to register: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
    
    @discardableResult
    static func disable() -> Bool {
        do {
            try SMAppService.mainApp.unregister()
            Log.app.notice("✅ [LaunchAtLogin] Unregistered")
            return true
        } catch {
            Log.app.error("❌ [LaunchAtLogin] Failed to unregister: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
    
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }
}
