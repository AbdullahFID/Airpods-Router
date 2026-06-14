//
//  ScreenAudioCaptureService.swift
//  AirPodsRouter
//
//  Audio-only per-app capture via ScreenCaptureKit (macOS 15+).
//

import Foundation
import ScreenCaptureKit
import AVFAudio
import CoreMedia
import Combine
import AppKit

@available(macOS 15.0, *)
final class ScreenAudioCaptureService: NSObject, ObservableObject, SCStreamDelegate, SCStreamOutput {

    static let shared = ScreenAudioCaptureService()

    @Published var targetAppBundleID: String =
        UserDefaults.standard.string(forKey: "spatial.targetBundle") ?? "com.google.Chrome" {
        didSet { UserDefaults.standard.set(targetAppBundleID, forKey: "spatial.targetBundle") }
    }

    private var stream: SCStream?
    private var conf = SCStreamConfiguration()

    // MARK: Control

    func start() {
        Task { await startForBundleID(targetAppBundleID) }
    }

    func stop() {
        try? stream?.stopCapture()
        stream = nil
    }

    // MARK: Capture

    @MainActor
    func startForBundleID(_ bundleID: String) async {
        // If already running, stop first to avoid duplicate outputs.
        if stream != nil { stop() }

        do {
            let content = try await SCShareableContent.current

            guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) else {
                print("🎧 [Capture] App not found: \(bundleID)")
                return
            }
            guard let display = content.displays.first else {
                print("🎧 [Capture] No display available")
                return
            }

            // Fresh configuration each start
            conf = SCStreamConfiguration()
            conf.capturesAudio = true                     // audio on
            // (no capturesVideo property on macOS 15)
            conf.sampleRate = 48_000
            conf.channelCount = 2
            conf.minimumFrameInterval = CMTime(value: 1, timescale: 60)

            // Prefer not to capture our own app’s audio if the SDK provides it
            if conf.responds(to: Selector(("setExcludesCurrentProcessAudio:"))) {
                conf.setValue(true, forKey: "excludesCurrentProcessAudio")
            }

            // Per-app audio filter (macOS 15 expects includingApplications/exceptingWindows)
            let filter = SCContentFilter(
                display: display,
                including: [app],
                exceptingWindows: []
            )

            let s = SCStream(filter: filter, configuration: conf, delegate: self)

            // AUDIO output on a dedicated queue
            let handlerQueue = DispatchQueue(label: "airpodsrouter.capture.audio")
            try s.addStreamOutput(self,
                                  type: SCStreamOutputType.audio,
                                  sampleHandlerQueue: handlerQueue)

            // DUMMY VIDEO SINK (consume screen frames; we’ll just drop them in the callback)
            // Prevents “video queue NOT found” spam.
            try? s.addStreamOutput(self,
                                   type: SCStreamOutputType.screen,
                                   sampleHandlerQueue: handlerQueue)

            try await s.startCapture()
            self.stream = s
            print("🎧 [Capture] Started (audio-only) for \(bundleID)")

            // Give the audio pipeline a moment, then start the spatial renderer.
            handlerQueue.asyncAfter(deadline: .now() + 0.6) {
                SpatialAudioService.shared.start()
            }

        } catch {
            print("❌ [Capture] \(error.localizedDescription)")
        }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sbuf: CMSampleBuffer,
                of type: SCStreamOutputType) {

        switch type {
        case SCStreamOutputType.audio:
            guard sbuf.isValid,
                  CMSampleBufferDataIsReady(sbuf),
                  let fdesc = CMSampleBufferGetFormatDescription(sbuf),
                  let asbd  = CMAudioFormatDescriptionGetStreamBasicDescription(fdesc)
            else { return }

            // Build an AVAudioFormat that matches the buffer
            guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                          sampleRate: Double(asbd.pointee.mSampleRate),
                                          channels: asbd.pointee.mChannelsPerFrame,
                                          interleaved: false)
            else { return }

            guard let block = CMSampleBufferGetDataBuffer(sbuf) else { return }
            var totalLen = 0
            var rawPtr: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &rawPtr)
            guard let base = rawPtr else { return }

            let frames = AVAudioFrameCount(totalLen) / (fmt.streamDescription.pointee.mBytesPerFrame)
            guard let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else { return }
            pcm.frameLength = frames

            if let dst = pcm.floatChannelData {
                let frameCount = Int(frames)
                let chans = Int(fmt.channelCount)
                let strideBytes = frameCount * MemoryLayout<Float>.size
                for ch in 0..<chans {
                    let src = base.advanced(by: ch * strideBytes)
                        .withMemoryRebound(to: Float.self, capacity: frameCount) { $0 }
                    dst[ch].update(from: src, count: frameCount)
                }
            }

            SpatialAudioService.shared.push(pcm)

        case SCStreamOutputType.screen:
            // We deliberately drop video frames. This keeps ScreenCaptureKit happy
            // and suppresses the “video queue not found” errors.
            return

        default:
            return
        }
    }
}
