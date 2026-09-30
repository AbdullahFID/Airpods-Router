//
//  AudioRouterService.swift
//  AirPodsRouter
//
//  CoreAudio HAL version (no third-party deps). Requires macOS 26+.
//

import Foundation
import CoreAudio
import Combine
import os

@available(macOS 15.0, *)
final class AudioRouterService: ObservableObject {

    // Lightweight device model for the UI
    struct DeviceInfo: Identifiable, Equatable {
        let id: AudioDeviceID
        let name: String
    }

    /// Live audio-quality state of the active output, derived from its
    /// CoreAudio nominal sample rate. Bluetooth headsets run A2DP/AAC at
    /// 44.1–48 kHz for high-quality playback, but collapse to ~16/24 kHz
    /// when the system negotiates the HFP telephony profile (the "AirPods
    /// sound like a phone call" problem this app exists to fix).
    enum OutputQuality: Equatable {
        case unknown          // not a Bluetooth output / can't tell
        case high             // A2DP / AAC — full quality
        case degraded         // HFP call profile — quality reduced
    }

    static let shared = AudioRouterService()

    // MARK: - Published (UI)
    @Published var connectedBTOutputs: [DeviceInfo] = []   // Bluetooth outputs
    @Published var availableInputs: [DeviceInfo] = []      // All input-capable devices
    @Published var selectedInputID: AudioDeviceID?         // Current default input
    @Published var macBookMic: DeviceInfo?                 // Resolved built-in mic
    @Published var isMonitoring = false
    @Published var isStabilizing = false
    @Published var lastAction: String = "Ready"
    @Published var showMenuBar: Bool = true                // Controls visibility from App

    // Quality of the current default output device.
    @Published var outputQuality: OutputQuality = .unknown
    @Published var outputSampleRate: Double = 0
    @Published var activeOutputName: String = ""

    // MARK: - Private
    private let debounceInterval: TimeInterval = 0.35
    private var debounceTimer: Timer?
    private var reassertTimer: Timer?

    // User may manually pick an input; when set ≠ built-in, we stop the auto-reassert.
    private var userDesiredInputID: AudioDeviceID?

    // Per-device sample-rate listener used to track HFP/A2DP transitions live.
    private var qualityListenerDevice: AudioDeviceID?
    private var qualityListenerBlock: AudioObjectPropertyListenerBlock?

    // Heuristics
    private let headphoneNameHints = [
        "airpods", "beats", "buds", "headset", "earbuds", "headphones"
    ]

    private init() {
        setupHALListeners()
    }

    // MARK: - Public

    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        lastAction = "Monitoring started"
        refreshCaches()
        updateMenuBarVisibility()
        Log.router.notice("🎧 [AudioRouter] Monitoring started")
    }

    func stopMonitoring() {
        isMonitoring = false
        isStabilizing = false
        debounceTimer?.invalidate()
        reassertTimer?.invalidate()
        lastAction = "Monitoring stopped"
        Log.router.notice("🎧 [AudioRouter] Monitoring stopped")
    }

    /// Called by UI; debounced to avoid flapping.
    func applyRoutingRule() {
        debounceTimer?.invalidate()
        // Scheduled on the main run loop, so the block always fires on the main thread.
        debounceTimer = Timer.scheduledTimer(withTimeInterval: debounceInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.performRouting() }
        }
    }

    /// Picker action: user explicitly selected an input device.
    func userSelectedInput(id: AudioDeviceID) {
        userDesiredInputID = id
        _ = setDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice, to: id)
        selectedInputID = id
        if macBookMic?.id != id {
            isStabilizing = false
            reassertTimer?.invalidate()
            lastAction = "Input → \(deviceName(id)) (manual)"
        } else {
            reassertInputPreference(for: 3.0, every: 0.25, micID: id)
        }
    }

    // MARK: - Core routing

    /// Route: any Bluetooth output → default/system output; Input → built-in mic (unless user overrode).
    private func performRouting() {
        refreshCaches()

        guard let bt = connectedBTOutputs.first else {
            lastAction = "Idle — no Bluetooth audio"
            updateMenuBarVisibility()
            return
        }

        // OUTPUT (apps) → Bluetooth device
        _ = setDefaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice, to: bt.id)
        // SYSTEM/ALERTS → Bluetooth device
        _ = setDefaultDevice(selector: kAudioHardwarePropertyDefaultSystemOutputDevice, to: bt.id)

        // A manual pick whose device has since vanished (unplugged, BT reconnect
        // re-numbering) must not pin us away from the built-in mic forever.
        if let desired = userDesiredInputID, !availableInputs.contains(where: { $0.id == desired }) {
            userDesiredInputID = nil
        }

        // INPUT → built-in mic, unless user explicitly picked something else
        if let desired = userDesiredInputID, desired != macBookMic?.id {
            _ = setDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice, to: desired)
            lastAction = "✓ \(bt.name) output + \(deviceName(desired)) mic (manual)"
            isStabilizing = false
            reassertTimer?.invalidate()
        } else if let mic = macBookMic {
            _ = setDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice, to: mic.id)
            lastAction = "✓ \(bt.name) output + \(mic.name) mic"
            reassertInputPreference(for: 4.0, every: 0.25, micID: mic.id)
        } else {
            lastAction = "✓ \(bt.name) output (no built-in mic found)"
        }

        updateMenuBarVisibility()
    }

    // MARK: - Stabilization

    private func reassertInputPreference(for duration: TimeInterval, every step: TimeInterval, micID: AudioDeviceID) {
        reassertTimer?.invalidate()
        isStabilizing = true
        let deadline = Date().addingTimeInterval(duration)

        reassertTimer = Timer.scheduledTimer(withTimeInterval: step, repeats: true) { [weak self] t in
            let done = MainActor.assumeIsolated { () -> Bool in
                guard let self = self, self.isMonitoring else { self?.isStabilizing = false; return true }
                if Date() > deadline { self.isStabilizing = false; return true }
                if let desired = self.userDesiredInputID, desired != micID { self.isStabilizing = false; return true }
                if let cur = self.getDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice),
                   cur != micID {
                    _ = self.setDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice, to: micID)
                    Log.router.notice("🔁 [AudioRouter] Reasserted built-in mic")
                }
                return false
            }
            if done { t.invalidate() }
        }
    }

    // MARK: - Discovery & cache

    private func refreshCaches() {
        connectedBTOutputs = detectBluetoothOutputs()
        availableInputs   = detectInputs()
        selectedInputID   = getDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice)
        macBookMic        = resolveBuiltInMic()
        updateOutputQuality()
    }

    // MARK: - Output quality (A2DP vs HFP)

    /// Classify the current default output device's quality from its sample rate
    /// and (re)attach a listener so we react the instant macOS flips A2DP↔HFP.
    private func updateOutputQuality() {
        guard let outID = getDefaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice) else {
            outputQuality = .unknown; outputSampleRate = 0; activeOutputName = ""
            attachQualityListener(to: nil)
            return
        }
        activeOutputName = deviceName(outID)
        let rate = nominalSampleRate(outID)
        outputSampleRate = rate

        let previous = outputQuality
        if isBluetooth(outID) {
            // A2DP (SBC/AAC) only ever runs at 44.1/48 kHz; anything lower is a
            // voice profile (HFP narrow/wide/super-wideband at 8–32 kHz).
            if rate >= 44_100 {
                outputQuality = .high
            } else if rate > 0 {
                outputQuality = .degraded
            } else {
                outputQuality = .unknown
            }
            attachQualityListener(to: outID)
        } else {
            outputQuality = .unknown
            attachQualityListener(to: nil)
        }
        if outputQuality != previous {
            Log.router.notice("🎚️ [AudioRouter] Output quality \(String(describing: previous), privacy: .public) → \(String(describing: self.outputQuality), privacy: .public) (\(Int(rate)) Hz, \(self.activeOutputName, privacy: .public))")
        }
    }

    private func nominalSampleRate(_ id: AudioDeviceID) -> Double {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    private func attachQualityListener(to id: AudioDeviceID?) {
        if qualityListenerDevice == id { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if let old = qualityListenerDevice, let blk = qualityListenerBlock {
            AudioObjectRemovePropertyListenerBlock(old, &addr, DispatchQueue.main, blk)
        }
        qualityListenerDevice = nil
        qualityListenerBlock = nil
        guard let id else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateOutputQuality() }
        }
        AudioObjectAddPropertyListenerBlock(id, &addr, DispatchQueue.main, block)
        qualityListenerDevice = id
        qualityListenerBlock = block
    }

    private func updateMenuBarVisibility() {
        // Show only when a Bluetooth output exists
        showMenuBar = !connectedBTOutputs.isEmpty
    }

    private func detectBluetoothOutputs() -> [DeviceInfo] {
        allDevices()
            .filter { isAlive($0) && hasOutput($0) && isBluetooth($0) }
            .map { DeviceInfo(id: $0, name: deviceName($0)) }
            .sorted { $0.name < $1.name }
    }

    private func detectInputs() -> [DeviceInfo] {
        allDevices()
            .filter { isAlive($0) && hasInput($0) }
            .map { DeviceInfo(id: $0, name: deviceName($0)) }
            .sorted { $0.name < $1.name }
    }

    private func resolveBuiltInMic() -> DeviceInfo? {
        let inputs = detectInputs()
        // Transport type is locale-independent and also covers iMac/"Microphone"
        // naming; the name match is only a fallback for odd drivers.
        return inputs.first { transportType($0.id) == kAudioDeviceTransportTypeBuiltIn }
            ?? inputs.first { isBuiltInMicName($0.name) }
    }

    // MARK: - HAL listeners

    private func setupHALListeners() {
        // Devices added/removed
        addListener(selector: kAudioHardwarePropertyDevices) { [weak self] in
            guard let self, self.isMonitoring, UserDefaults.standard.bool(forKey: "isEnabled") else { return }
            self.refreshCaches()
            self.updateMenuBarVisibility()
            if !self.connectedBTOutputs.isEmpty {
                self.applyRoutingRule()
            } else {
                self.lastAction = "Idle — no Bluetooth audio"
            }
        }

        // Default input changed (update picker & honour manual choices)
        addListener(selector: kAudioHardwarePropertyDefaultInputDevice) { [weak self] in
            guard let self else { return }
            self.selectedInputID = self.getDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice)
        }

        // Default output changed (keep caches fresh)
        addListener(selector: kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.refreshCaches()
        }
    }

    private func addListener(selector: AudioObjectPropertySelector, handler: @escaping () -> Void) {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain   // ✅ modern element constant
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            DispatchQueue.main.async { handler() }
        }
        // System-object listeners live for the whole process (`shared` is never
        // released), so they are intentionally never removed.
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            DispatchQueue.main,
            block
        )
    }

    // MARK: - HAL helpers

    private func allDevices() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain   // ✅
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize) == noErr else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)

        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }
        return ids
    }

    private func deviceName(_ id: AudioDeviceID) -> String {
        safeDeviceName(id) ?? "Device \(id)"
    }

    /// Warning-free CFString fetch using Unmanaged<CFString>.
    private func copyCFStringProperty(_ objectID: AudioObjectID,
                                      selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain   // ✅
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &addr, 0, nil, &size) == noErr,
              size == UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        else { return nil }

        var unmanaged: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &unmanaged) { ptr in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let u = unmanaged else { return nil }
        // Get semantics → unretained
        return (u.takeUnretainedValue() as String)
    }

    private func safeDeviceName(_ id: AudioDeviceID) -> String? {
        // Try modern name first
        if let s = copyCFStringProperty(id, selector: kAudioObjectPropertyName) { return s }
        // Legacy fallback
        if let s = copyCFStringProperty(id, selector: kAudioDevicePropertyDeviceNameCFString) { return s }
        return nil
    }

    private func isAlive(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain   // ✅
        )
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &val)
        return val != 0
    }

    private func hasInput(_ id: AudioDeviceID) -> Bool {
        countStreams(id, scope: kAudioDevicePropertyScopeInput) > 0
    }

    private func hasOutput(_ id: AudioDeviceID) -> Bool {
        countStreams(id, scope: kAudioDevicePropertyScopeOutput) > 0
    }

    private func countStreams(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain   // ✅
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &dataSize) == noErr else { return 0 }
        return Int(dataSize) / MemoryLayout<AudioStreamID>.size
    }

    /// nil when the HAL can't report a transport (distinct from a real value).
    private func transportType(_ id: AudioDeviceID) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain   // ✅
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport) == noErr else { return nil }
        return transport
    }

    private func isBluetooth(_ id: AudioDeviceID) -> Bool {
        if let transport = transportType(id) {
            // A known transport is authoritative: name hints would otherwise
            // misclassify wired "External Headphones", USB headsets and AirPlay.
            return transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE
        }
        let n = deviceName(id).lowercased()
        return headphoneNameHints.contains(where: { n.contains($0) })
    }

    private func isBuiltInMicName(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.contains("built-in") || n.contains("internal") || n.contains("macbook")
    }

    private func getDefaultDevice(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain   // ✅
        )
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr else {
            return nil
        }
        return id
    }

    @discardableResult
    private func setDefaultDevice(selector: AudioObjectPropertySelector, to id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain   // ✅
        )
        var dev = id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &dev)
        if status == noErr {
            if let name = safeDeviceName(id) {
                let tag: String
                switch selector {
                case kAudioHardwarePropertyDefaultOutputDevice:        tag = "Output"
                case kAudioHardwarePropertyDefaultSystemOutputDevice:  tag = "System Output"
                case kAudioHardwarePropertyDefaultInputDevice:         tag = "Input"
                default:                                               tag = "Device"
                }
                Log.router.notice("✅ [AudioRouter] \(tag, privacy: .public) → \(name, privacy: .public)")
            }
            return true
        } else {
            Log.router.error("❌ [AudioRouter] Failed to set default (selector \(selector)) to device \(id) OSStatus=\(status)")
            return false
        }
    }
}
