//
//  SpatialAudioService.swift
//  AirPodsRouter
//
//  Head-tracked spatializer using AVAudioEnvironmentNode + CMHeadphoneMotionManager.
//  macOS 15+
//

import Foundation
import AVFAudio
import CoreMotion
import Combine

@available(macOS 15.0, *)
final class SpatialAudioService: ObservableObject {

    enum Mode: String { case off, fixed, headTracked }

    static let shared = SpatialAudioService()

    @Published var mode: Mode =
        UserDefaults.standard.string(forKey: "spatial.mode").flatMap(Mode.init) ?? .off {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "spatial.mode"); applyMode() }
    }
    @Published var isRunning = false
    @Published var lastNote: String = "Idle"

    private let engine = AVAudioEngine()
    private let env = AVAudioEnvironmentNode()
    private var sourceNode: AVAudioSourceNode!

    private let fifoQ = DispatchQueue(label: "spatial.fifo.q")
    private var fifo: [AVAudioPCMBuffer] = []
    private var fifoFrames: AVAudioFrameCount = 0
    private let maxFIFO: AVAudioFrameCount = 48_000 * 2

    private let motion = CMHeadphoneMotionManager()
    private let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

    private init() { buildGraph() }

    func start() {
        guard !isRunning else { return }
        do {
            try engine.start()
            isRunning = true
            lastNote = "Engine started"
            applyMode()
        } catch {
            lastNote = "Engine start failed: \(error.localizedDescription)"
        }
    }

    func stop() {
        engine.stop()
        stopHeadTracking()
        isRunning = false
        lastNote = "Engine stopped"
    }

    func push(_ buf: AVAudioPCMBuffer) {
        fifoQ.async {
            if self.fifoFrames > self.maxFIFO { self.fifo.removeAll(); self.fifoFrames = 0 }
            self.fifo.append(buf)
            self.fifoFrames += buf.frameLength
        }
    }

    private func buildGraph() {
        env.renderingAlgorithm = .HRTF
        env.outputType = .auto

        sourceNode = AVAudioSourceNode(format: fmt) { [weak self] _, _, frameCount, ablPtr -> OSStatus in
            guard let self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
            for i in 0..<abl.count { memset(abl[i].mData, 0, Int(abl[i].mDataByteSize)) }

            var remaining = frameCount
            self.fifoQ.sync {
                while remaining > 0, !self.fifo.isEmpty {
                    var head = self.fifo[0]
                    let copyFrames = min(remaining, head.frameLength)
                    let chans = Int(min(abl.count, Int(head.format.channelCount)))

                    for ch in 0..<chans {
                        if let src = head.floatChannelData?[ch],
                           let dst = abl[ch].mData?.assumingMemoryBound(to: Float.self) {
                            let dstStart = Int(frameCount - remaining)
                            dst.advanced(by: dstStart).update(from: src, count: Int(copyFrames))
                        }
                    }

                    head.frameLength -= copyFrames
                    if head.frameLength == 0 {
                        _ = self.fifo.removeFirst()
                    } else {
                        let newBuf = AVAudioPCMBuffer(pcmFormat: head.format, frameCapacity: head.frameLength)!
                        newBuf.frameLength = head.frameLength
                        let chans2 = Int(min(Int(head.format.channelCount), abl.count))
                        for ch in 0..<chans2 {
                            if let src = head.floatChannelData?[ch],
                               let dst = newBuf.floatChannelData?[ch] {
                                memcpy(dst,
                                       src.advanced(by: Int(copyFrames)),
                                       Int(head.frameLength) * MemoryLayout<Float>.size)
                            }
                        }
                        self.fifo[0] = newBuf
                    }

                    remaining -= copyFrames
                    self.fifoFrames = max(0, self.fifoFrames - copyFrames)
                }
            }
            return noErr
        }

        engine.attach(sourceNode)
        engine.attach(env)
        engine.connect(sourceNode, to: env, format: fmt)
        engine.connect(env, to: engine.mainMixerNode, format: fmt)
    }

    private func applyMode() {
        switch mode {
        case .off:
            stopHeadTracking()
            env.renderingAlgorithm = .equalPowerPanning
            env.listenerAngularOrientation = .init(yaw: 0, pitch: 0, roll: 0)
            lastNote = "Mode: Off"

        case .fixed:
            stopHeadTracking()
            env.renderingAlgorithm = .HRTF
            env.listenerAngularOrientation = .init(yaw: 0, pitch: 0, roll: 0)
            lastNote = "Mode: Fixed"

        case .headTracked:
            env.renderingAlgorithm = .HRTF
            startHeadTracking()
            lastNote = "Mode: Head Tracked"
        }
    }

    private func startHeadTracking() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.startDeviceMotionUpdates(to: .main) { [weak self] dm, _ in
            guard let att = dm?.attitude else { return }
            self?.env.listenerAngularOrientation =
                AVAudio3DAngularOrientation(yaw:  Float(att.yaw),
                                            pitch: Float(att.pitch),
                                            roll:  Float(att.roll))
        }
    }

    private func stopHeadTracking() {
        motion.stopDeviceMotionUpdates()
    }
}
