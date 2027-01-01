import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ReplayKit

class SampleHandler: RPBroadcastSampleHandler {
    private var server: HTTPWebSocketServer?
    private var h264Encoder: H264Encoder?
    private var mjpegEncoder: MJPEGEncoder?

    private let mjpegQueue = DispatchQueue(label: "com.jinn1ng.nearcast.mjpeg-encode")
    private let stateLock = NSLock()

    private var targetFPS: Int = 60
    private var maxDimension: Int = 1920
    private var bitrateMbps: Double = 10.0
    private var jpegQuality: Double = 0.62

    private var currentWidth: Int = 0
    private var currentHeight: Int = 0
    private var currentOrientation: Int = 0

    private var lastAcceptedVideoTime: CFAbsoluteTime = 0
    private var lastMJPEGTime: CFAbsoluteTime = 0
    private var isEncodingMJPEG: Bool = false

    // Actual FPS tracking
    private var fpsFrameCounter: Int = 0
    private var fpsWindowStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var measuredFPS: Double = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let server = HTTPWebSocketServer(port: 8080)
        let encoder = H264Encoder()
        let mjpeg = MJPEGEncoder()

        encoder.onInitSegment = { [weak self, weak server] initData, mime, width, height in
            self?.stateLock.lock()
            self?.currentWidth = width
            self?.currentHeight = height
            self?.stateLock.unlock()
            server?.updateInitSegment(initData, mime: mime, width: width, height: height)
        }

        encoder.onEncodedFrame = { [weak server] avccData, isKeyframe, ptsSeconds in
            server?.broadcastEncodedFrame(avccData: avccData, isKeyframe: isKeyframe, ptsSeconds: ptsSeconds)
        }

        server.onRequestKeyFrame = { [weak encoder] in
            encoder?.requestKeyFrame()
        }

        server.onConfigUpdate = { [weak self, weak encoder] update in
            guard let self = self else { return }
            self.stateLock.lock()
            if let md = update.maxDimension { self.maxDimension = max(640, min(2560, md)) }
            if let fps = update.fps { self.targetFPS = max(15, min(60, fps)) }
            if let mbps = update.bitrateMbps { self.bitrateMbps = max(2.0, min(25.0, mbps)) }
            if let q = update.jpegQuality { self.jpegQuality = max(0.25, min(0.9, q)) }
            let md = self.maxDimension
            let fps = self.targetFPS
            let mbps = self.bitrateMbps
            self.stateLock.unlock()

            encoder?.updateConfig(maxDimension: md, targetFPS: fps, bitrateMbps: mbps)
        }

        server.statusProvider = { [weak self] in
            guard let self = self else {
                return ServerStatusSnapshot(width: 0, height: 0, fps: 60, actualFps: 0, bitrateMbps: 10, orientation: 0, maxDimension: 1920)
            }
            self.stateLock.lock()
            defer { self.stateLock.unlock() }
            return ServerStatusSnapshot(
                width: self.currentWidth,
                height: self.currentHeight,
                fps: self.targetFPS,
                actualFps: self.measuredFPS,
                bitrateMbps: self.bitrateMbps,
                orientation: self.currentOrientation,
                maxDimension: self.maxDimension
            )
        }

        do {
            try server.start()
            self.server = server
            self.h264Encoder = encoder
            self.mjpegEncoder = mjpeg
        } catch {
            finishBroadcastWithError(error)
        }
    }

    override func broadcastPaused() {
        // Keep HTTP server alive so iPad stays connected
    }

    override func broadcastResumed() {
        h264Encoder?.requestKeyFrame()
    }

    override func broadcastFinished() {
        h264Encoder?.invalidate()
        h264Encoder = nil
        mjpegEncoder = nil
        server?.stop()
        server = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case .video:
            handleVideoSampleBuffer(sampleBuffer)
        case .audioApp:
            handleAppAudioSampleBuffer(sampleBuffer)
        case .audioMic:
            break
        @unknown default:
            break
        }
    }

    // MARK: - Video Processing

    private func handleVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let server = server,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        // Track ReplayKit rotation attachment
        if let rawOrient = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
           let cgOrient = CGImagePropertyOrientation(rawValue: rawOrient.uint32Value) {
            let deg = Self.degrees(for: cgOrient)
            stateLock.lock()
            let changed = (deg != currentOrientation)
            if changed { currentOrientation = deg }
            stateLock.unlock()
            if changed {
                server.updateOrientation(deg)
            }
        }

        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        let fps = targetFPS
        let md = maxDimension
        let jq = jpegQuality
        let needWarmup = (currentWidth == 0)
        let minInterval = fps >= 58 ? 0.0 : (1.0 / (Double(fps) + 1.5))
        let shouldAcceptVideo = (now - lastAcceptedVideoTime) >= minInterval
        if shouldAcceptVideo {
            lastAcceptedVideoTime = now
            fpsFrameCounter += 1
            let elapsed = now - fpsWindowStart
            if elapsed >= 1.0 {
                measuredFPS = Double(fpsFrameCounter) / elapsed
                fpsFrameCounter = 0
                fpsWindowStart = now
            }
        }
        stateLock.unlock()

        guard shouldAcceptVideo else { return }

        // Only run H.264 hardware encoding when at least one H.264 viewer is connected
        // (or on the very first frame to warm up cached init/keyframe for instant join)
        let h264Viewers = server.h264ViewerCount
        if h264Viewers > 0 || needWarmup {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            h264Encoder?.encode(pixelBuffer: pixelBuffer, presentationTimeStamp: pts)
        }

        // Only run JPEG encoding when at least one MJPEG viewer is connected
        if server.mjpegViewerCount > 0 {
            let mjpegMinInterval = 1.0 / 30.0
            stateLock.lock()
            let canEncodeMJPEG = !isEncodingMJPEG && (now - lastMJPEGTime) >= mjpegMinInterval
            if canEncodeMJPEG {
                isEncodingMJPEG = true
                lastMJPEGTime = now
            }
            stateLock.unlock()

            if canEncodeMJPEG {
                let mjpegMaxDim = min(md, 1280)
                mjpegQueue.async { [weak self, weak server] in
                    defer {
                        self?.stateLock.lock()
                        self?.isEncodingMJPEG = false
                        self?.stateLock.unlock()
                    }
                    if let jpeg = self?.mjpegEncoder?.encode(
                        pixelBuffer: pixelBuffer,
                        maxDimension: mjpegMaxDim,
                        quality: jq
                    ) {
                        server?.broadcastJPEG(jpeg)
                    }
                }
            }
        }
    }

    // MARK: - Audio Processing

    private func handleAppAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let server = server, server.audioViewerCount > 0 else { return }
        if let packet = AudioConverter.makeAudioPacket(from: sampleBuffer) {
            server.broadcastAudioPacket(packet)
        }
    }

    private static func degrees(for orientation: CGImagePropertyOrientation) -> Int {
        switch orientation {
        case .up, .upMirrored:
            return 0
        case .right, .rightMirrored:
            return 90
        case .down, .downMirrored:
            return 180
        case .left, .leftMirrored:
            return 270
        }
    }
}
