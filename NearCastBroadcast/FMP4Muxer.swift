import CoreMedia
import Foundation

/// Pure-Swift ISO BMFF (Fragmented MP4) muxer tailored for Safari MediaSource / ManagedMediaSource.
/// Produces an initialization segment (ftyp + moov) and single-frame media segments (moof + mdat)
/// directly from VideoToolbox AVCC H.264 output with zero B-frames.
enum FMP4Muxer {
    static let timescale: UInt32 = 90_000

    struct InitSegmentResult {
        let data: Data
        let codecString: String
    }

    static func makeInitSegment(
        formatDescription: CMVideoFormatDescription,
        width: Int,
        height: Int
    ) -> InitSegmentResult? {
        guard let avcCData = extractAVCC(from: formatDescription), avcCData.count >= 4 else {
            return nil
        }

        let codecString = String(
            format: "video/mp4; codecs=\"avc1.%02x%02x%02x\"",
            avcCData[1],
            avcCData[2],
            avcCData[3]
        )

        var initData = Data()
        initData.append(makeFTYP())
        initData.append(makeMOOV(width: UInt32(width), height: UInt32(height), avcC: avcCData))
        return InitSegmentResult(data: initData, codecString: codecString)
    }

    static func makeMediaSegment(
        avccData: Data,
        isKeyframe: Bool,
        sequenceNumber: UInt32,
        baseDecodeTime: UInt64,
        duration: UInt32
    ) -> Data {
        let mfhd = makeMFHD(sequenceNumber: sequenceNumber)
        let tfhd = makeTFHD(trackID: 1)
        let tfdt = makeTFDT(baseDecodeTime: baseDecodeTime)

        // trun size is fixed for 1 sample with flags 0x000701:
        // 8 (box header) + 4 (ver/flags) + 4 (sample_count) + 4 (data_offset) + 12 (dur+size+flags) = 32
        let trunSize = 32
        let trafSize = 8 + tfhd.count + tfdt.count + trunSize
        let moofSize = 8 + mfhd.count + trafSize
        // data_offset is relative to the start of moof (default-base-is-moof flag) and points to mdat payload (+8)
        let dataOffset = Int32(moofSize + 8)

        let sampleFlags: UInt32 = isKeyframe ? 0x0200_0000 : 0x0101_0000
        let trun = makeTRUN(
            dataOffset: dataOffset,
            duration: duration,
            size: UInt32(avccData.count),
            flags: sampleFlags
        )

        var trafPayload = Data()
        trafPayload.append(tfhd)
        trafPayload.append(tfdt)
        trafPayload.append(trun)
        let traf = makeBox("traf", payload: trafPayload)

        var moofPayload = Data()
        moofPayload.append(mfhd)
        moofPayload.append(traf)
        let moof = makeBox("moof", payload: moofPayload)

        let mdat = makeBox("mdat", payload: avccData)

        var segment = Data(capacity: moof.count + mdat.count)
        segment.append(moof)
        segment.append(mdat)
        return segment
    }

    // MARK: - avcC extraction

    private static func extractAVCC(from formatDescription: CMVideoFormatDescription) -> Data? {
        if let extensions = CMFormatDescriptionGetExtensions(formatDescription) as? [String: Any],
           let atoms = extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any],
           let avcC = atoms["avcC"] as? Data,
           avcC.count >= 4 {
            return avcC
        }

        // Fallback: construct avcC manually from SPS & PPS parameter sets
        var spsPtr: UnsafePointer<UInt8>?
        var spsSize: Int = 0
        var ppsPtr: UnsafePointer<UInt8>?
        var ppsSize: Int = 0

        let spsStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: 0,
            parameterSetPointerOut: &spsPtr,
            parameterSetSizeOut: &spsSize,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: nil
        )
        let ppsStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: 1,
            parameterSetPointerOut: &ppsPtr,
            parameterSetSizeOut: &ppsSize,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: nil
        )

        guard spsStatus == noErr, ppsStatus == noErr,
              let sps = spsPtr, spsSize >= 4,
              let pps = ppsPtr, ppsSize >= 1 else {
            return nil
        }

        let spsData = Data(bytes: sps, count: spsSize)
        let ppsData = Data(bytes: pps, count: ppsSize)

        var avcC = Data()
        avcC.append(1)              // configurationVersion
        avcC.append(spsData[1])     // AVCProfileIndication
        avcC.append(spsData[2])     // profile_compatibility
        avcC.append(spsData[3])     // AVCLevelIndication
        avcC.append(0xFF)           // lengthSizeMinusOne = 3 (4-byte NALU lengths)
        avcC.append(0xE1)           // numOfSequenceParameterSets = 1
        avcC.appendBE16(UInt16(spsData.count))
        avcC.append(spsData)
        avcC.append(0x01)           // numOfPictureParameterSets = 1
        avcC.appendBE16(UInt16(ppsData.count))
        avcC.append(ppsData)
        return avcC
    }

    // MARK: - Init Segment Boxes

    private static func makeFTYP() -> Data {
        var payload = Data()
        payload.appendFourCC("isom")
        payload.appendBE32(0x0000_0200)
        payload.appendFourCC("isom")
        payload.appendFourCC("iso2")
        payload.appendFourCC("avc1")
        payload.appendFourCC("mp41")
        return makeBox("ftyp", payload: payload)
    }

    private static func makeMOOV(width: UInt32, height: UInt32, avcC: Data) -> Data {
        var payload = Data()
        payload.append(makeMVHD())
        payload.append(makeTRAK(width: width, height: height, avcC: avcC))
        payload.append(makeMVEX())
        return makeBox("moov", payload: payload)
    }

    private static func makeMVHD() -> Data {
        var p = Data()
        p.appendBE32(0)                 // version 0 + flags
        p.appendBE32(0)                 // creation_time
        p.appendBE32(0)                 // modification_time
        p.appendBE32(timescale)         // timescale
        p.appendBE32(0)                 // duration (fragmented)
        p.appendBE32(0x0001_0000)       // rate 1.0
        p.appendBE16(0x0100)            // volume 1.0
        p.append(Data(count: 10))       // reserved
        appendUnityMatrix(to: &p)       // 36 bytes
        p.append(Data(count: 24))       // pre_defined
        p.appendBE32(2)                 // next_track_ID
        return makeBox("mvhd", payload: p)
    }

    private static func makeTRAK(width: UInt32, height: UInt32, avcC: Data) -> Data {
        var p = Data()
        p.append(makeTKHD(width: width, height: height))
        p.append(makeMDIA(width: UInt16(width), height: UInt16(height), avcC: avcC))
        return makeBox("trak", payload: p)
    }

    private static func makeTKHD(width: UInt32, height: UInt32) -> Data {
        var p = Data()
        p.appendBE32(0x0000_0003)       // version 0, flags: enabled | in_movie
        p.appendBE32(0)                 // creation_time
        p.appendBE32(0)                 // modification_time
        p.appendBE32(1)                 // track_ID
        p.appendBE32(0)                 // reserved
        p.appendBE32(0)                 // duration
        p.append(Data(count: 8))        // reserved
        p.appendBE16(0)                 // layer
        p.appendBE16(0)                 // alternate_group
        p.appendBE16(0)                 // volume (0 for video)
        p.appendBE16(0)                 // reserved
        appendUnityMatrix(to: &p)       // 36 bytes
        p.appendBE32(width << 16)       // fixed-point 16.16 width
        p.appendBE32(height << 16)      // fixed-point 16.16 height
        return makeBox("tkhd", payload: p)
    }

    private static func makeMDIA(width: UInt16, height: UInt16, avcC: Data) -> Data {
        var p = Data()
        p.append(makeMDHD())
        p.append(makeHDLR())
        p.append(makeMINF(width: width, height: height, avcC: avcC))
        return makeBox("mdia", payload: p)
    }

    private static func makeMDHD() -> Data {
        var p = Data()
        p.appendBE32(0)                 // version 0 + flags
        p.appendBE32(0)                 // creation_time
        p.appendBE32(0)                 // modification_time
        p.appendBE32(timescale)         // timescale
        p.appendBE32(0)                 // duration
        p.appendBE16(0x55C4)            // language: und
        p.appendBE16(0)                 // pre_defined
        return makeBox("mdhd", payload: p)
    }

    private static func makeHDLR() -> Data {
        var p = Data()
        p.appendBE32(0)                 // version 0 + flags
        p.appendBE32(0)                 // pre_defined
        p.appendFourCC("vide")          // handler_type
        p.append(Data(count: 12))       // reserved
        p.append(Data("VideoHandler\0".utf8))
        return makeBox("hdlr", payload: p)
    }

    private static func makeMINF(width: UInt16, height: UInt16, avcC: Data) -> Data {
        var p = Data()
        p.append(makeVMHD())
        p.append(makeDINF())
        p.append(makeSTBL(width: width, height: height, avcC: avcC))
        return makeBox("minf", payload: p)
    }

    private static func makeVMHD() -> Data {
        var p = Data()
        p.appendBE32(0x0000_0001)       // version 0, flags = 1
        p.appendBE16(0)                 // graphicsmode
        p.append(Data(count: 6))        // opcolor
        return makeBox("vmhd", payload: p)
    }

    private static func makeDINF() -> Data {
        var urlPayload = Data()
        urlPayload.appendBE32(0x0000_0001) // self-contained flag
        let urlBox = makeBox("url ", payload: urlPayload)

        var drefPayload = Data()
        drefPayload.appendBE32(0)       // version 0 + flags
        drefPayload.appendBE32(1)       // entry_count
        drefPayload.append(urlBox)
        let drefBox = makeBox("dref", payload: drefPayload)

        return makeBox("dinf", payload: drefBox)
    }

    private static func makeSTBL(width: UInt16, height: UInt16, avcC: Data) -> Data {
        var p = Data()
        p.append(makeSTSD(width: width, height: height, avcC: avcC))
        p.append(makeEmptyFullBox("stts", extraZeroFields: 1))
        p.append(makeEmptyFullBox("stsc", extraZeroFields: 1))
        p.append(makeEmptyFullBox("stsz", extraZeroFields: 2))
        p.append(makeEmptyFullBox("stco", extraZeroFields: 1))
        return makeBox("stbl", payload: p)
    }

    private static func makeSTSD(width: UInt16, height: UInt16, avcC: Data) -> Data {
        var avc1 = Data()
        avc1.append(Data(count: 6))     // reserved
        avc1.appendBE16(1)              // data_reference_index
        avc1.append(Data(count: 16))    // pre_defined + reserved + pre_defined[3]
        avc1.appendBE16(width)
        avc1.appendBE16(height)
        avc1.appendBE32(0x0048_0000)    // horizresolution 72 dpi
        avc1.appendBE32(0x0048_0000)    // vertresolution 72 dpi
        avc1.appendBE32(0)              // reserved
        avc1.appendBE16(1)              // frame_count
        avc1.append(Data(count: 32))    // compressorname
        avc1.appendBE16(0x0018)         // depth 24-bit
        avc1.appendBE16(0xFFFF)         // pre_defined = -1
        avc1.append(makeBox("avcC", payload: avcC))

        var stsd = Data()
        stsd.appendBE32(0)              // version 0 + flags
        stsd.appendBE32(1)              // entry_count
        stsd.append(makeBox("avc1", payload: avc1))
        return makeBox("stsd", payload: stsd)
    }

    private static func makeMVEX() -> Data {
        var trex = Data()
        trex.appendBE32(0)              // version 0 + flags
        trex.appendBE32(1)              // track_ID
        trex.appendBE32(1)              // default_sample_description_index
        trex.appendBE32(1500)           // default_sample_duration (1/60s at 90kHz)
        trex.appendBE32(0)              // default_sample_size
        trex.appendBE32(0x0101_0000)    // default_sample_flags
        return makeBox("mvex", payload: makeBox("trex", payload: trex))
    }

    // MARK: - Media Segment Boxes

    private static func makeMFHD(sequenceNumber: UInt32) -> Data {
        var p = Data()
        p.appendBE32(0)                 // version 0 + flags
        p.appendBE32(sequenceNumber)
        return makeBox("mfhd", payload: p)
    }

    private static func makeTFHD(trackID: UInt32) -> Data {
        var p = Data()
        p.appendBE32(0x0002_0000)       // flags: default-base-is-moof
        p.appendBE32(trackID)
        return makeBox("tfhd", payload: p)
    }

    private static func makeTFDT(baseDecodeTime: UInt64) -> Data {
        var p = Data()
        p.appendBE32(0x0100_0000)       // version 1, flags 0
        p.appendBE64(baseDecodeTime)
        return makeBox("tfdt", payload: p)
    }

    private static func makeTRUN(
        dataOffset: Int32,
        duration: UInt32,
        size: UInt32,
        flags: UInt32
    ) -> Data {
        var p = Data()
        p.appendBE32(0x0000_0701)       // flags: data-offset | duration | size | sample-flags
        p.appendBE32(1)                 // sample_count
        p.appendBE32(UInt32(bitPattern: dataOffset))
        p.appendBE32(duration)
        p.appendBE32(size)
        p.appendBE32(flags)
        return makeBox("trun", payload: p)
    }

    // MARK: - Helpers

    private static func makeEmptyFullBox(_ type: String, extraZeroFields: Int) -> Data {
        var p = Data()
        p.appendBE32(0)
        for _ in 0..<extraZeroFields {
            p.appendBE32(0)
        }
        return makeBox(type, payload: p)
    }

    private static func makeBox(_ type: String, payload: Data) -> Data {
        var out = Data(capacity: 8 + payload.count)
        out.appendBE32(UInt32(8 + payload.count))
        out.appendFourCC(type)
        out.append(payload)
        return out
    }

    private static func appendUnityMatrix(to data: inout Data) {
        data.appendBE32(0x0001_0000)
        data.appendBE32(0)
        data.appendBE32(0)
        data.appendBE32(0)
        data.appendBE32(0x0001_0000)
        data.appendBE32(0)
        data.appendBE32(0)
        data.appendBE32(0)
        data.appendBE32(0x4000_0000)
    }
}

private extension Data {
    mutating func appendFourCC(_ string: String) {
        let bytes = Array(string.utf8.prefix(4))
        append(contentsOf: bytes)
        if bytes.count < 4 {
            append(Data(count: 4 - bytes.count))
        }
    }

    mutating func appendBE16(_ value: UInt16) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendBE32(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendBE64(_ value: UInt64) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}
