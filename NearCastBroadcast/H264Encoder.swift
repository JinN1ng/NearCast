import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Real-time low-latency hardware H.264 encoder powered by VideoToolbox.
/// Scales input buffers directly on the Apple Silicon media engine with zero B-frames.
final class H264Encoder {
    struct Config {
        var maxDimension: Int = 1920
        var targetFPS: Int = 60
        var bitrateMbps: Double = 10.0
    }

    var onInitSegment: ((Data, String, Int, Int) -> Void)?
    var onEncodedFrame: ((Data, Bool, Double) -> Void)?

    private let encodeQueue = DispatchQueue(label: "com.jinn1ng.nearcast.h264-encode")
    private var session: VTCompressionSession?
    private var config = Config()

    private var currentWidth: Int = 0
    private var currentHeight: Int = 0
    private var lastFormatDescription: CMFormatDescription?
    private var needsKeyFrame: Bool = true
    private var isInvalidated: Bool = false

    deinit {
        invalidate()
    }

    func updateConfig(maxDimension: Int? = nil, targetFPS: Int? = nil, bitrateMbps: Double? = nil) {
        encodeQueue.async { [weak self] in
            guard let self = self, !self.isInvalidated else { return }
            var changed = false
            if let md = maxDimension {
                let clamped = max(640, min(2560, md))
                if clamped != self.config.maxDimension {
                    self.config.maxDimension = clamped
                    changed = true
                }
            }
            if let fps = targetFPS {
                let clamped = max(15, min(60, fps))
                if clamped != self.config.targetFPS {
                    self.config.targetFPS = clamped
                    changed = true
                }
            }
            if let mbps = bitrateMbps {
                let clamped = max(2.0, min(25.0, mbps))
                if abs(clamped - self.config.bitrateMbps) > 0.1 {
                    self.config.bitrateMbps = clamped
                    changed = true
                }
            }
            if changed {
                self.tearDownSession()
            }
        }
    }

    func requestKeyFrame() {
        encodeQueue.async { [weak self] in
            self?.needsKeyFrame = true
        }
    }

    func encode(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime) {
        encodeQueue.async { [weak self] in
            guard let self = self, !self.isInvalidated else { return }

            let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
            let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
            guard srcWidth > 0, srcHeight > 0 else { return }

            let (targetW, targetH) = Self.scaledDimensions(
                srcWidth: srcWidth,
                srcHeight: srcHeight,
                maxDimension: self.config.maxDimension
            )

            if self.session == nil || targetW != self.currentWidth || targetH != self.currentHeight {
                self.createSession(width: targetW, height: targetH)
            }

            guard let session = self.session else { return }

            var frameProperties: CFDictionary?
            if self.needsKeyFrame {
                self.needsKeyFrame = false
                frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            }

            var infoFlags = VTEncodeInfoFlags()
            VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: presentationTimeStamp,
                duration: .invalid,
                frameProperties: frameProperties,
                sourceFrameRefcon: nil,
                infoFlagsOut: &infoFlags
            )
        }
    }

    func invalidate() {
        encodeQueue.sync {
            isInvalidated = true
            tearDownSession()
        }
    }

    // MARK: - Session Management

    private func createSession(width: Int, height: Int) {
        tearDownSession()

        var newSession: VTCompressionSession?
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: Self.compressionCallback,
            refcon: refcon,
            compressionSessionOut: &newSession
        )

        guard status == noErr, let session = newSession else {
            return
        }

        let bitrate = Int(config.bitrateMbps * 1_000_000)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (config.targetFPS * 2) as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 2.0 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: config.targetFPS as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)

        let bytesPerSecondLimit = max(bitrate / 4, 500_000)
        let dataRateLimits: [NSNumber] = [NSNumber(value: bytesPerSecondLimit), NSNumber(value: 1)]
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits as CFArray)

        let transferProps: [CFString: Any] = [
            kVTPixelTransferPropertyKey_ScalingMode: kVTScalingMode_Normal
        ]
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PixelTransferProperties, value: transferProps as CFDictionary)

        VTCompressionSessionPrepareToEncodeFrames(session)

        self.session = session
        self.currentWidth = width
        self.currentHeight = height
        self.lastFormatDescription = nil
        self.needsKeyFrame = true
    }

    private func tearDownSession() {
        if let session = session {
            VTCompressionSessionInvalidate(session)
            self.session = nil
        }
        lastFormatDescription = nil
        currentWidth = 0
        currentHeight = 0
    }

    private static let compressionCallback: VTCompressionOutputCallback = {
        outputCallbackRefCon, _, status, infoFlags, sampleBuffer in
        guard status == noErr,
              !infoFlags.contains(.frameDropped),
              let refcon = outputCallbackRefCon,
              let sampleBuffer = sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }

        let encoder = Unmanaged<H264Encoder>.fromOpaque(refcon).takeUnretainedValue()
        encoder.handleEncodedSampleBuffer(sampleBuffer)
    }

    private func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }

        if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            let formatChanged: Bool
            if let last = lastFormatDescription {
                formatChanged = !CMFormatDescriptionEqual(last, otherFormatDescription: formatDesc)
            } else {
                formatChanged = true
            }

            if formatChanged {
                let dims = CMVideoFormatDescriptionGetDimensions(formatDesc)
                let w = Int(dims.width)
                let h = Int(dims.height)
                if let initSeg = FMP4Muxer.makeInitSegment(formatDescription: formatDesc, width: w, height: h) {
                    lastFormatDescription = formatDesc
                    onInitSegment?(initSeg.data, initSeg.codecString, w, h)
                }
            }
        }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let totalLength = CMBlockBufferGetDataLength(blockBuffer)
        guard totalLength > 0 else { return }

        var avccData = Data(count: totalLength)
        let copyStatus = avccData.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: totalLength, destination: baseAddress)
        }
        guard copyStatus == noErr else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsSeconds = pts.isValid ? CMTimeGetSeconds(pts) : CFAbsoluteTimeGetCurrent()
        onEncodedFrame?(avccData, isKeyframe, ptsSeconds)
    }

    private static func scaledDimensions(srcWidth: Int, srcHeight: Int, maxDimension: Int) -> (Int, Int) {
        let longEdge = max(srcWidth, srcHeight)
        let scale: Double = longEdge > maxDimension ? Double(maxDimension) / Double(longEdge) : 1.0
        var w = Int((Double(srcWidth) * scale).rounded())
        var h = Int((Double(srcHeight) * scale).rounded())
        // H.264 requires even dimensions
        w = max(2, (w / 2) * 2)
        h = max(2, (h / 2) * 2)
        return (w, h)
    }
}
