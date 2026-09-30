//
//  MenuBarView.swift
//  AirPodsRouter
//
//  Menu-bar popover: routing controls, live output-quality (A2DP vs HFP),
//  best-effort battery, and settings — built on native Liquid Glass.
//

import SwiftUI
import CoreAudio

@available(macOS 15.0, *)
struct MenuBarView: View {
    @Binding var isEnabled: Bool
    @ObservedObject var audioService: AudioRouterService
    @ObservedObject private var status = AirPodsStatusService.shared

    @State private var showingQuitConfirmation = false
    // Mirrors SMAppService rather than a stored flag: the user can remove the
    // login item from System Settings, and register() can fail.
    @State private var launchAtLogin = LaunchAtLoginService.isEnabled

    private var hasBluetooth: Bool { !audioService.connectedBTOutputs.isEmpty }

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 14) {
                headerView
                qualityView
                mainToggleView

                if hasBluetooth {
                    connectedBTView
                }

                inputPickerView
                settingsView
                quitButton
            }
        }
        .frame(width: 324)
        .padding(18)
        .task {
            while !Task.isCancelled {
                status.refresh(matchingName: audioService.activeOutputName)
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .onChange(of: audioService.connectedBTOutputs) { _, _ in
            status.refresh(matchingName: audioService.activeOutputName)
        }
        // The MenuBarExtra window becomes key each time the popover opens.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            launchAtLogin = LaunchAtLoginService.isEnabled
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.blue.opacity(0.30), Color.blue.opacity(0.08)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 40, height: 40)
                Image(systemName: "airpodspro")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.blue)
                    .symbolRenderingMode(.hierarchical)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("AirPods Router")
                    .font(.system(size: 15, weight: .semibold))
                Text(audioService.lastAction)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if audioService.isStabilizing {
                HStack(spacing: 4) {
                    ProgressView().scaleEffect(0.5).controlSize(.small)
                    Text("Stabilizing")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.blue)
                }
            } else {
                statusDot
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 18)
    }

    private var statusDot: some View {
        ZStack {
            if isEnabled {
                Circle().fill(Color.green.opacity(0.35)).frame(width: 16, height: 16).blur(radius: 4)
            }
            Circle()
                .fill(isEnabled ? Color.green : Color.gray.opacity(0.5))
                .frame(width: 9, height: 9)
        }
    }

    // MARK: - Output quality + battery

    @ViewBuilder
    private var qualityView: some View {
        if hasBluetooth {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: qualityIcon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(qualityColor)
                        .symbolRenderingMode(.hierarchical)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(qualityTitle)
                            .font(.system(size: 13, weight: .semibold))
                        Text(qualitySubtitle)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if audioService.outputQuality == .degraded {
                        Button("Fix") { audioService.applyRoutingRule() }
                            .font(.system(size: 11, weight: .bold))
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                    }
                }

                if status.battery.hasAny {
                    Divider().opacity(0.4)
                    batteryRow
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 18, tint: qualityColor)
        }
    }

    private var batteryRow: some View {
        HStack(spacing: 8) {
            if let l = status.battery.left {
                batteryChip("L", l, charging: status.battery.leftCharging)
            }
            if let r = status.battery.right {
                batteryChip("R", r, charging: status.battery.rightCharging)
            }
            if let s = status.battery.single {
                batteryChip("", s, charging: false)
            }
            if let c = status.battery.caseLevel {
                batteryChip("Case", c, charging: status.battery.caseCharging)
            }
            Spacer()
        }
    }

    private func batteryChip(_ label: String, _ level: Int, charging: Bool) -> some View {
        HStack(spacing: 4) {
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            Image(systemName: charging ? "battery.100.bolt" : batterySymbol(level))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(level <= 20 ? .red : .green)
            Text("\(level)%")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .glassControl(cornerRadius: 9)
    }

    private func batterySymbol(_ level: Int) -> String {
        switch level {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default:    return "battery.100"
        }
    }

    private var qualityIcon: String {
        switch audioService.outputQuality {
        case .high:     return "checkmark.seal.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        case .unknown:  return "waveform"
        }
    }
    private var qualityColor: Color {
        switch audioService.outputQuality {
        case .high:     return .green
        case .degraded: return .orange
        case .unknown:  return .blue
        }
    }
    private var qualityTitle: String {
        switch audioService.outputQuality {
        case .high:     return "High Quality"
        case .degraded: return "Call Mode (HFP)"
        case .unknown:  return audioService.activeOutputName.isEmpty ? "Output" : audioService.activeOutputName
        }
    }
    private var qualitySubtitle: String {
        let khz = audioService.outputSampleRate > 0 ? " · \(Int(audioService.outputSampleRate / 1000)) kHz" : ""
        switch audioService.outputQuality {
        case .high:     return "AAC\(khz) · \(audioService.activeOutputName)"
        case .degraded: return "Mic in use — quality reduced\(khz)"
        case .unknown:  return "No Bluetooth output active"
        }
    }

    // MARK: - Main toggle

    private var mainToggleView: some View {
        Toggle(isOn: $isEnabled.animation(.spring(response: 0.4, dampingFraction: 0.8))) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(isEnabled ? Color.blue.opacity(0.18) : Color.gray.opacity(0.10))
                        .frame(width: 36, height: 36)
                    Image(systemName: isEnabled ? "speaker.wave.3.fill" : "speaker.slash.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isEnabled ? .blue : .secondary)
                        .symbolEffect(.bounce, value: isEnabled)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Route Audio").font(.system(size: 14, weight: .semibold))
                    Text("BT output → Mac mic input")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
        }
        .toggleStyle(.switch)
        .padding(14)
        .glassCard(cornerRadius: 18)
        .onChange(of: isEnabled) { _, newValue in
            if newValue {
                audioService.startMonitoring()
                audioService.applyRoutingRule()
            } else {
                audioService.stopMonitoring()
            }
        }
    }

    // MARK: - Connected devices

    private var connectedBTView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
                Text("Connected Devices").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(audioService.connectedBTOutputs.count)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.green.opacity(0.85)))
            }

            ForEach(audioService.connectedBTOutputs, id: \.id) { device in
                HStack(spacing: 8) {
                    Circle().fill(Color.blue.opacity(0.7)).frame(width: 6, height: 6)
                    Text(device.name).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18)
    }

    // MARK: - Input picker

    private var inputPickerView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Input Device").font(.system(size: 12, weight: .semibold))
            HStack(spacing: 10) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Picker("", selection: Binding<AudioDeviceID>(
                    get: { audioService.selectedInputID ?? 0 },
                    set: { audioService.userSelectedInput(id: $0) }
                )) {
                    ForEach(audioService.availableInputs, id: \.id) { dev in
                        Text(dev.name).tag(dev.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                if let mic = audioService.macBookMic {
                    Button {
                        audioService.userSelectedInput(id: mic.id)
                    } label: {
                        Label("Reset", systemImage: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.blue)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18)
    }

    // MARK: - Settings + Quit

    private var settingsView: some View {
        VStack(spacing: 12) {
            Toggle(isOn: Binding(
                get: { launchAtLogin },
                set: { wanted in
                    if wanted { LaunchAtLoginService.enable() } else { LaunchAtLoginService.disable() }
                    launchAtLogin = LaunchAtLoginService.isEnabled
                }
            ).animation(.spring(response: 0.4, dampingFraction: 0.8))) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(Color.orange.opacity(0.16)).frame(width: 32, height: 32)
                        Image(systemName: "power.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.orange)
                    }
                    Text("Launch at Login").font(.system(size: 13, weight: .medium))
                    Spacer()
                }
            }
            .toggleStyle(.switch)

            Button {
                audioService.applyRoutingRule()
            } label: {
                Label("Apply Routing Now", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.blue)
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1.0 : 0.5)
        }
        .padding(14)
        .glassCard(cornerRadius: 18)
    }

    private var quitButton: some View {
        Button(role: .destructive) {
            showingQuitConfirmation = true
        } label: {
            Label("Quit App", systemImage: "power")
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(.red)
        .alert("Quit AirPods Router?", isPresented: $showingQuitConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Quit", role: .destructive) { NSApp.terminate(nil) }
        } message: {
            Text("Audio routing will stop.")
        }
    }
}
