//
//  AirPodsStatusService.swift
//  AirPodsRouter
//
//  Best-effort AirPods battery readout for the popover.
//
//  Apple's rich battery/ANC APIs (AudioAccessoryServices / BluetoothManager)
//  are gated behind restricted, Apple-only entitlements
//  (com.apple.AudioAccessoryServices, com.apple.bluetooth.internal/system),
//  so a third-party app can't use them. The one public path that needs no
//  entitlement is `system_profiler SPBluetoothDataType`, which surfaces
//  Left/Right/Case levels for many models. It's best-effort: some devices
//  (e.g. AirPods Max over classic Bluetooth) report nothing, in which case
//  the UI simply hides the battery row.
//

import Foundation
import Combine
import os

@available(macOS 15.0, *)
final class AirPodsStatusService: ObservableObject {

    static let shared = AirPodsStatusService()

    nonisolated struct Battery: Equatable, Sendable {
        var left: Int?
        var right: Int?
        var single: Int?
        var caseLevel: Int?
        var leftCharging = false
        var rightCharging = false
        var caseCharging = false

        var hasAny: Bool { left != nil || right != nil || single != nil || caseLevel != nil }

        /// Lowest bud level, for a compact summary glyph.
        var budsMin: Int? { [left, right, single].compactMap { $0 }.min() }
    }

    @Published var battery = Battery()
    @Published var deviceName: String = ""
    @Published var lastUpdated: Date?

    private var inFlight = false
    private let queue = DispatchQueue(label: "airpodsrouter.battery", qos: .utility)

    /// system_profiler normally answers in ~150 ms; past this it is wedged on
    /// bluetoothd and would otherwise block every future refresh via `inFlight`.
    private nonisolated static let profilerTimeout: TimeInterval = 10

    private init() {}

    /// Refresh battery best-effort. Prefers the device matching `matchingName`
    /// (the active output) and otherwise reports the first connected device
    /// that exposes any battery level.
    func refresh(matchingName: String? = nil) {
        guard !inFlight else { return }
        inFlight = true
        queue.async { [weak self] in
            let result = Self.queryBattery(matchingName: matchingName)
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight = false
                if let result {
                    self.battery = result.battery
                    self.deviceName = result.name
                    self.lastUpdated = Date()
                } else {
                    self.battery = Battery()
                    self.deviceName = ""
                }
            }
        }
    }

    private nonisolated static func queryBattery(matchingName: String?) -> (name: String, battery: Battery)? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["-json", "SPBluetoothDataType"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch {
            Log.status.error("❌ [AirPodsStatus] system_profiler failed to launch: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + profilerTimeout) {
            if proc.isRunning {
                Log.status.error("⏱️ [AirPodsStatus] system_profiler timed out; terminating")
                proc.terminate()
            }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationReason == .exit, proc.terminationStatus == 0 else { return nil }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = json["SPBluetoothDataType"] as? [[String: Any]] else { return nil }

        var candidates: [(String, [String: Any])] = []
        for top in arr {
            if let connected = top["device_connected"] as? [[String: Any]] {
                for entry in connected {
                    for (name, props) in entry where props is [String: Any] {
                        candidates.append((name, props as! [String: Any]))
                    }
                }
            }
        }

        if let want = matchingName, !want.isEmpty,
           let match = candidates.first(where: { $0.0 == want }) {
            let b = parse(match.1)
            return b.hasAny ? (match.0, b) : nil
        }
        for (name, props) in candidates {
            let b = parse(props)
            if b.hasAny { return (name, b) }
        }
        return nil
    }

    private nonisolated static func parse(_ p: [String: Any]) -> Battery {
        func level(_ any: Any?) -> Int? {
            guard let s = any as? String else { return nil }
            let digits = s.filter(\.isNumber)
            return Int(digits)
        }
        func charging(_ any: Any?) -> Bool {
            guard let s = (any as? String)?.lowercased() else { return false }
            return s.contains("yes") || s.contains("true")
        }
        var b = Battery()
        b.left = level(p["device_batteryLevelLeft"])
        b.right = level(p["device_batteryLevelRight"])
        b.caseLevel = level(p["device_batteryLevelCase"])
        b.single = level(p["device_batteryLevelMain"]) ?? level(p["device_batteryLevel"])
        b.leftCharging = charging(p["device_batteryLevelLeftCharging"])
        b.rightCharging = charging(p["device_batteryLevelRightCharging"])
        b.caseCharging = charging(p["device_batteryLevelCaseCharging"])
        return b
    }
}
