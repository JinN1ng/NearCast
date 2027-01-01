import CoreMedia
import Foundation

/// Normalizes ReplayKit RPSampleBufferType.audioApp PCM buffers (which may be Big-Endian Int16,
/// Little-Endian Int16, Float32, interleaved or non-interleaved) into a compact Little-Endian Int16
/// binary packet ready for the iPad Safari Web Audio player.
enum AudioConverter {
    /// Packet layout:
    /// [0]: 0x03 (audio packet type)
    /// [1..4]: sampleRate (UInt32 LE)
    /// [5]: channels (UInt8, 1 or 2)
    /// [6...]: Interleaved Int16 LE PCM samples
    static func makeAudioPacket(from sampleBuffer: CMSampleBuffer) -> Data? {
        return autoreleasepool {
            guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
                  let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
                return nil
            }
            let asbd = asbdPtr.pointee
            guard asbd.mFormatID == kAudioFormatLinearPCM else { return nil }

            let sampleRate = UInt32(asbd.mSampleRate.rounded())
            let channels = Int(asbd.mChannelsPerFrame)
            guard sampleRate >= 8000, channels == 1 || channels == 2 else { return nil }

            let flags = asbd.mFormatFlags
            let isFloat = (flags & kAudioFormatFlagIsFloat) != 0
            let isBigEndian = (flags & kAudioFormatFlagIsBigEndian) != 0
            let isNonInterleaved = (flags & kAudioFormatFlagIsNonInterleaved) != 0
            let bitsPerChannel = Int(asbd.mBitsPerChannel)

            var blockBuffer: CMBlockBuffer?
            var bufferListSizeNeeded: Int = 0
            let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: &bufferListSizeNeeded,
                bufferListOut: nil,
                bufferListSize: 0,
                blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil,
                flags: 0,
                blockBufferOut: nil
            )
            guard sizeStatus == noErr, bufferListSizeNeeded > 0 else { return nil }

            let rawBufferList = UnsafeMutableRawPointer.allocate(
                byteCount: bufferListSizeNeeded,
                alignment: MemoryLayout<AudioBufferList>.alignment
            )
            defer { rawBufferList.deallocate() }

            let ablPtr = rawBufferList.bindMemory(to: AudioBufferList.self, capacity: 1)
            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: nil,
                bufferListOut: ablPtr,
                bufferListSize: bufferListSizeNeeded,
                blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment),
                blockBufferOut: &blockBuffer
            )
            guard status == noErr else { return nil }

            let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
            guard !buffers.isEmpty else { return nil }

            let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
            guard numFrames > 0 else { return nil }

            var packet = Data(capacity: 6 + numFrames * channels * 2)
            packet.append(0x03)
            var srLE = sampleRate.littleEndian
            Swift.withUnsafeBytes(of: &srLE) { packet.append(contentsOf: $0) }
            packet.append(UInt8(channels))

            if !isFloat && bitsPerChannel == 16 {
                if !isNonInterleaved {
                    guard let mData = buffers[0].mData else { return nil }
                    let sampleCount = min(Int(buffers[0].mDataByteSize) / 2, numFrames * channels)
                    let ptr = mData.assumingMemoryBound(to: Int16.self)
                    if isBigEndian {
                        for i in 0..<sampleCount {
                            var s = Int16(bigEndian: ptr[i]).littleEndian
                            Swift.withUnsafeBytes(of: &s) { packet.append(contentsOf: $0) }
                        }
                    } else {
                        packet.append(Data(bytes: mData, count: sampleCount * 2))
                    }
                } else {
                    let chCount = min(channels, buffers.count)
                    var chPtrs: [UnsafePointer<Int16>] = []
                    for c in 0..<chCount {
                        guard let mData = buffers[c].mData else { return nil }
                        chPtrs.append(UnsafePointer(mData.assumingMemoryBound(to: Int16.self)))
                    }
                    for f in 0..<numFrames {
                        for c in 0..<chCount {
                            let raw = chPtrs[c][f]
                            var s = (isBigEndian ? Int16(bigEndian: raw) : raw).littleEndian
                            Swift.withUnsafeBytes(of: &s) { packet.append(contentsOf: $0) }
                        }
                    }
                }
                return packet
            } else if isFloat && bitsPerChannel == 32 {
                if !isNonInterleaved {
                    guard let mData = buffers[0].mData else { return nil }
                    let sampleCount = min(Int(buffers[0].mDataByteSize) / 4, numFrames * channels)
                    let ptr = mData.assumingMemoryBound(to: Float32.self)
                    for i in 0..<sampleCount {
                        let clamped = max(-1.0, min(1.0, ptr[i]))
                        var s = Int16(clamped * 32767.0).littleEndian
                        Swift.withUnsafeBytes(of: &s) { packet.append(contentsOf: $0) }
                    }
                } else {
                    let chCount = min(channels, buffers.count)
                    var chPtrs: [UnsafePointer<Float32>] = []
                    for c in 0..<chCount {
                        guard let mData = buffers[c].mData else { return nil }
                        chPtrs.append(UnsafePointer(mData.assumingMemoryBound(to: Float32.self)))
                    }
                    for f in 0..<numFrames {
                        for c in 0..<chCount {
                            let clamped = max(-1.0, min(1.0, chPtrs[c][f]))
                            var s = Int16(clamped * 32767.0).littleEndian
                            Swift.withUnsafeBytes(of: &s) { packet.append(contentsOf: $0) }
                        }
                    }
                }
                return packet
            }

            return nil
        }
    }
}
