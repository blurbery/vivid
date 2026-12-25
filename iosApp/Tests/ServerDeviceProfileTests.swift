import CoreMedia
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Emby and Jellyfin PlaybackInfo requests carry the device's decode limits.
/// Apple TV HD only direct plays what its attestation covers, up to 1080p;
/// Apple TV 4K, iPhone and iPad keep the profile they had before, plus MP2
/// audio and bounded MPEG-4 Part 2.
final class ServerDeviceProfileTests: XCTestCase {

    /// Apple TV HD's A8 decodes H.264 in hardware and nothing else, so its
    /// attestation is that entry plus the shared software envelopes.
    private var appleTVHD: DeviceProfileVideoLimits {
        let hardwareH264 = AppleVideoDecodeCapability(
            codec: "h264", decoderName: "VideoToolbox", profiles: [], levels: [], bitDepths: [8],
            maxWidth: 1_920, maxHeight: 1_080, maxFrameRate: 60, maxBitrateKbps: 25_000, hardware: true)
        let mode = AppleDecodeCapabilities.streamingVideoCapabilityModeForDevice(
            isTVOS: true, isSimulator: false, machineIdentifier: "AppleTV5,3", usesLucid: true)
        XCTAssertEqual(mode, .platformAttested)
        return .make(mode: mode,
                     attestation: [hardwareH264] + AppleDecodeCapabilities.videoDecodeAttestation().filter { !$0.hardware },
                     declaredSoftwareLimits: AppleDecodeCapabilities.declaredSoftwareLimits { _ in false },
                     maxWidth: 1_920, maxHeight: 1_080)
    }

    private let uhdHEVC: [String: Any] = ["MediaStreams": [["Type": "Video", "Codec": "hevc", "Width": 3_840,
                                                             "Height": 2_160, "BitDepth": 10, "VideoRange": "HDR"]]]
    private let fullHDH264: [String: Any] = ["MediaStreams": [["Type": "Video", "Codec": "h264", "Width": 1_920,
                                                                "Height": 1_080, "BitDepth": 8, "VideoRange": "SDR"]]]

    func testAppleTVHDRequestExcludesUHDDirectPlayAndUnattestedCodecs() throws {
        for (core, body) in bodies(source: uhdHEVC, quality: nil, device: appleTVHD) {
            XCTAssertEqual(body["EnableDirectPlay"] as? Bool, false, core)
            XCTAssertEqual(body["EnableDirectStream"] as? Bool, false, core)
            XCTAssertEqual(body["AllowVideoStreamCopy"] as? Bool, false, core)
            let profile = try XCTUnwrap(body["DeviceProfile"] as? [String: Any], core)
            let codecs = try directPlayCodecs(profile)
            XCTAssertEqual(codecs, ["h264", "av1", "mpeg2video", "vp9"], core)
            XCTAssertTrue(Set(codecs).isDisjoint(with: ["hevc", "vc1", "vp8", "mpeg4", "msmpeg4v3"]), core)
            XCTAssertFalse(try directPlayAudioCodecs(profile).contains("mp2"), core)
            let codecProfiles = try XCTUnwrap(profile["CodecProfiles"] as? [[String: Any]], core)
            XCTAssertEqual(limits(codecProfiles, codec: nil), ["Width": "1920", "Height": "1080"], core)
            XCTAssertEqual(limits(codecProfiles, codec: "h264"),
                           ["Width": "1920", "Height": "1080", "VideoFramerate": "60", "VideoBitDepth": "8"], core)
            XCTAssertEqual(limits(codecProfiles, codec: "av1"),
                           ["Width": "1920", "Height": "1080", "VideoFramerate": "30", "VideoBitDepth": "10",
                            "VideoBitrate": "3000000", "VideoProfile": "main"], core)
            XCTAssertEqual(limits(codecProfiles, codec: "vp9")?["VideoBitDepth"], "8", core)
            XCTAssertEqual(limits(codecProfiles, codec: "vp9")?["VideoProfile"], "profile 0", core)
            XCTAssertEqual(limits(codecProfiles, codec: "mpeg2video")?["Height"], "480", core)
            XCTAssertEqual(limits(codecProfiles, codec: "mpeg2video")?["VideoProfile"], "main", core)
            XCTAssertNil(limits(codecProfiles, codec: "hevc"), core)
            let transcode = try XCTUnwrap((profile["TranscodingProfiles"] as? [[String: Any]])?.first, core)
            XCTAssertEqual(transcode["VideoCodec"] as? String, "h264", core)
            XCTAssertEqual(transcode["MaxHeight"] as? Int, 1_080, core)
            XCTAssertEqual(transcode["MaxWidth"] as? Int, 1_920, core)
        }
    }

    // MARK: - Transcoding profiles

    /// Jellyfin gets fragmented MP4 HLS with HEVC and the route's channels,
    /// then the MPEG-TS H.264 profile it keeps for "most compatible" tuners.
    func testJellyfinTranscodesToFragmentedMP4WithHEVCAndSurround() throws {
        let profiles = surround.profiles(for: .jellyfin, source: fullHDH264)
        XCTAssertEqual(profiles.count, 2)
        XCTAssertEqual(profiles[0]["Container"] as? String, "mp4")
        XCTAssertEqual(profiles[0]["VideoCodec"] as? String, "hevc,h264")
        XCTAssertEqual(profiles[1]["Container"] as? String, "ts")
        XCTAssertEqual(profiles[1]["VideoCodec"] as? String, "h264")
        for profile in profiles {
            XCTAssertEqual(profile["Protocol"] as? String, "hls")
            XCTAssertEqual(profile["Type"] as? String, "Video")
            XCTAssertEqual(profile["Context"] as? String, "Streaming")
            XCTAssertEqual(profile["AudioCodec"] as? String, "aac,ac3,eac3")
            XCTAssertEqual(profile["MaxAudioChannels"] as? String, "6")
            XCTAssertEqual(profile["MinSegments"] as? Int, 2)
            XCTAssertEqual(profile["SegmentLength"] as? Int, 6)
        }
    }

    /// Emby gets its own web client's `m4s,ts` from 4.7.0.16 and MPEG-TS
    /// before that or when the version is unknown, with H.264 first so it
    /// encodes H.264 and copies HEVC.
    func testEmbyTranscodesToM4SFrom4_7_0_16WithH264First() {
        for (version, container) in [("4.7.0.16", "m4s,ts"), ("4.10.3.0", "m4s,ts"), ("4.8", "m4s,ts"),
                                     ("4.7.0.15", "ts"), ("4.6.7.0", "ts")] {
            let profiles = surround.profiles(for: .emby(version: version), source: fullHDH264)
            XCTAssertEqual(profiles.count, 1, version)
            XCTAssertEqual(profiles.first?["Container"] as? String, container, version)
            XCTAssertEqual(profiles.first?["VideoCodec"] as? String, "h264,hevc", version)
            XCTAssertEqual(profiles.first?["AudioCodec"] as? String, "aac,ac3,eac3", version)
            XCTAssertEqual(profiles.first?["MaxAudioChannels"] as? String, "6", version)
        }
    }

    /// Neither server keeps HDR when it encodes, but a copy carries it, so
    /// an HDR source on a display without HDR is offered H.264 only, which
    /// is encoded to SDR as before.
    func testHDRSourcesOnlyCopyHEVCToAnHDRDisplay() {
        let sdrDisplay = ServerHLSTranscode(hevc: true, hdrDisplay: false, audioChannels: 6)
        let hdrSources: [[String: Any]] = [
            uhdHEVC,
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "VideoRangeType": "HDR10Plus"]]],
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "VideoRangeType": "HLG"]]],
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "ExtendedVideoType": "HyperLogGamma"]]],
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "ExtendedVideoType": "Hdr10Plus"]]],
        ]
        for source in hdrSources {
            XCTAssertTrue(ServerHLSTranscode.isHDR(source), "\(source)")
            XCTAssertEqual(sdrDisplay.videoCodecs(for: .jellyfin, source: source), ["h264"])
            XCTAssertEqual(sdrDisplay.videoCodecs(for: .emby(fragmentedMP4: true), source: source), ["h264"])
            XCTAssertEqual(surround.videoCodecs(for: .jellyfin, source: source), ["hevc", "h264"])
            XCTAssertEqual(surround.videoCodecs(for: .emby(fragmentedMP4: true), source: source), ["h264", "hevc"])
        }
        let sdrHEVC: [String: Any] = ["MediaStreams": [["Type": "Video", "Codec": "hevc", "VideoRange": "SDR",
                                                        "VideoRangeType": "SDR", "ExtendedVideoType": "None"]]]
        for source in [sdrHEVC, fullHDH264, [:]] {
            XCTAssertFalse(ServerHLSTranscode.isHDR(source), "\(source)")
            XCTAssertEqual(sdrDisplay.videoCodecs(for: .jellyfin, source: source), ["hevc", "h264"])
            XCTAssertEqual(sdrDisplay.videoCodecs(for: .emby(fragmentedMP4: true), source: source), ["h264", "hevc"])
        }
    }

    /// An HDR copy on Jellyfin opens the variant playlist, so FFmpeg doesn't
    /// open the SDR versions Jellyfin's master playlist adds beside it.
    func testJellyfinHDRCopiesOpenTheVariantPlaylist() throws {
        let master = try XCTUnwrap(URL(string:
            "https://media.example.test/jellyfin/videos/ab%20c/master.m3u8?VideoCodec=hevc,h264&PlaySessionId=p%2F1"))
        let variant = ServerHLSTranscode.variantPlaylistURL(master)
        XCTAssertEqual(variant.absoluteString,
                       "https://media.example.test/jellyfin/videos/ab%20c/main.m3u8?VideoCodec=hevc,h264&PlaySessionId=p%2F1")
        let upper = try XCTUnwrap(URL(string: "https://media.example.test/Videos/1/Master.M3U8?A=1"))
        XCTAssertEqual(ServerHLSTranscode.variantPlaylistURL(upper).absoluteString,
                       "https://media.example.test/Videos/1/main.m3u8?A=1")
        let other = try XCTUnwrap(URL(string: "https://media.example.test/videos/1/stream?Static=true"))
        XCTAssertEqual(ServerHLSTranscode.variantPlaylistURL(other), other)

        let sdrDisplay = ServerHLSTranscode(hevc: true, hdrDisplay: false, audioChannels: 6)
        let noHEVC = ServerHLSTranscode(hevc: false, hdrDisplay: true, audioChannels: 6)
        XCTAssertTrue(surround.mayCopyHDR(to: .jellyfin, source: uhdHEVC))
        XCTAssertFalse(surround.mayCopyHDR(to: .jellyfin, source: fullHDH264), "An SDR source keeps the master")
        XCTAssertFalse(sdrDisplay.mayCopyHDR(to: .jellyfin, source: uhdHEVC), "H.264 only, so nothing is copied")
        XCTAssertFalse(noHEVC.mayCopyHDR(to: .jellyfin, source: uhdHEVC))
    }

    /// Emby spells its ranges differently from Jellyfin.
    func testEmbyRangeNamesCountAsHDR() {
        for range in ["HDR 10", "HDR", "Dolby Vision", "HLG"] {
            XCTAssertTrue(ServerHLSTranscode.isHDR(["MediaStreams": [["Type": "Video", "VideoRange": range]]]), range)
        }
        XCTAssertFalse(ServerHLSTranscode.isHDR(["MediaStreams": [["Type": "Video", "VideoRange": "SDR"],
                                                                   ["Type": "Audio", "VideoRange": "HDR"]]]))
    }

    /// Each core confirms the server from its version: Emby is 4.x and
    /// Jellyfin 10 or later. A Jellyfin server saved as an Emby account, an
    /// Emby server saved as a Jellyfin one, or a version that can't be read
    /// keeps the profile Vivid sent before, and never the variant playlist.
    func testAServerTheCoreCantConfirmKeepsTheEarlierProfile() {
        XCTAssertEqual(ServerHLSTranscode.Server.emby(version: "4.9.1.90"), .emby(fragmentedMP4: true))
        XCTAssertEqual(ServerHLSTranscode.Server.jellyfin(version: "10.8.13"), .jellyfin)
        XCTAssertEqual(ServerHLSTranscode.Server.jellyfin(version: "12.4.0"), .jellyfin)
        for version in ["10.10.3", "10.11.11", "", "unknown"] {
            XCTAssertEqual(ServerHLSTranscode.Server.emby(version: version), .unconfirmed, version)
        }
        for version in ["4.9.1.90", "4.7.0.16", "", "unknown"] {
            XCTAssertEqual(ServerHLSTranscode.Server.jellyfin(version: version), .unconfirmed, version)
        }
        let legacy: [String: Any] = ["Type": "Video", "Container": "ts", "Protocol": "hls", "VideoCodec": "h264",
                                     "AudioCodec": "aac", "Context": "Streaming", "MaxAudioChannels": "2",
                                     "MinSegments": 2, "SegmentLength": 6]
        for source in [uhdHEVC, fullHDH264] {
            XCTAssertEqual(surround.profiles(for: .unconfirmed, source: source) as NSArray, [legacy] as NSArray)
            XCTAssertEqual(surround.videoCodecs(for: .unconfirmed, source: source), ["h264"])
        }
        XCTAssertFalse(surround.mayCopyHDR(to: .unconfirmed, source: uhdHEVC))
        for (core, body) in bodies(source: uhdHEVC, quality: nil, device: .declared, transcode: surround,
                                   embyVersion: "10.10.3", jellyfinVersion: "4.9.1.90") {
            XCTAssertEqual(transcodes(body) as NSArray, [legacy] as NSArray, core)
        }
    }

    /// Only an HEVC source can be copied as HEVC, so an HDR source in any
    /// other codec is encoded and keeps the master playlist.
    func testOnlyAnHEVCSourceTakesTheVariantPlaylist() {
        let hdrAV1: [String: Any] = ["MediaStreams": [["Type": "Video", "Codec": "av1", "VideoRangeType": "HDR10"]]]
        let hdrVP9: [String: Any] = ["MediaStreams": [["Type": "Video", "Codec": "vp9", "VideoRange": "HDR"]]]
        let h265: [String: Any] = ["MediaStreams": [["Type": "Video", "Codec": "H265", "VideoRange": "HDR"]]]
        XCTAssertFalse(surround.mayCopyHDR(to: .jellyfin, source: hdrAV1))
        XCTAssertFalse(surround.mayCopyHDR(to: .jellyfin, source: hdrVP9))
        XCTAssertTrue(surround.mayCopyHDR(to: .jellyfin, source: h265))
        XCTAssertTrue(surround.mayCopyHDR(to: .jellyfin, source: uhdHEVC))
    }

    /// A copy without its Dolby Vision configuration record decodes a
    /// profile 5 base layer with the wrong colours, and Jellyfin only keeps
    /// the record for a client declaring `DOVI`, so no Dolby Vision source
    /// is offered HEVC, even on an HDR display.
    func testDolbyVisionSourcesAreNeverOfferedHEVC() {
        let dolbyVision: [[String: Any]] = [
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "DvProfile": 5]]],
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "DvProfile": 8, "VideoRangeType": "DOVIWithHDR10"]]],
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "VideoRangeType": "DOVI"]]],
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "VideoRange": "Dolby Vision"]]],
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "ExtendedVideoType": "DolbyVision"]]],
        ]
        for source in dolbyVision {
            XCTAssertTrue(ServerHLSTranscode.isDolbyVision(source), "\(source)")
            XCTAssertTrue(ServerHLSTranscode.isHDR(source), "\(source)")
            XCTAssertEqual(surround.videoCodecs(for: .jellyfin, source: source), ["h264"], "\(source)")
            XCTAssertEqual(surround.videoCodecs(for: .emby(fragmentedMP4: true), source: source), ["h264"], "\(source)")
            XCTAssertFalse(surround.mayCopyHDR(to: .jellyfin, source: source), "\(source)")
        }
        XCTAssertFalse(ServerHLSTranscode.isDolbyVision(uhdHEVC))
    }

    /// The variant playlist is used only while the URL still allows a copy:
    /// a size or range change, or a subtitle drawn in, is encoded, and its
    /// master playlist has no SDR versions beside it.
    func testOnlyACopyingTranscodeURLUsesTheVariantPlaylist() throws {
        func allows(_ query: String) throws -> Bool {
            try ServerHLSTranscode.urlAllowsVideoCopy(XCTUnwrap(URL(string: "https://media.example.test/videos/1/master.m3u8?" + query)))
        }
        XCTAssertTrue(try allows("VideoCodec=hevc,h264&TranscodeReasons=AudioCodecNotSupported"))
        XCTAssertTrue(try allows("AllowVideoStreamCopy=true&SubtitleMethod=Hls"))
        XCTAssertFalse(try allows("VideoCodec=hevc,h264&AllowVideoStreamCopy=false"))
        XCTAssertFalse(try allows("allowvideostreamcopy=False"))
        XCTAssertFalse(try allows("SubtitleStreamIndex=3&SubtitleMethod=Encode"))
    }

    /// Without a hardware HEVC decoder (Apple TV HD, the simulator) a
    /// transcode stays H.264, whatever the source and display.
    func testNoHardwareHEVCKeepsTranscodesH264() {
        let noHEVC = ServerHLSTranscode(hevc: false, hdrDisplay: true, audioChannels: 8)
        for source in [uhdHEVC, fullHDH264] {
            XCTAssertEqual(noHEVC.videoCodecs(for: .jellyfin, source: source), ["h264"])
            XCTAssertEqual(noHEVC.videoCodecs(for: .emby(fragmentedMP4: true), source: source), ["h264"])
        }
        XCTAssertEqual(noHEVC.profiles(for: .jellyfin, source: uhdHEVC).first?["MaxAudioChannels"] as? String, "8")
    }

    /// The route decides the channels: stereo (and a route reporting none)
    /// stays 2, surround keeps 5.1 or 7.1, and nothing asks for more than 8.
    func testAudioChannelsFollowTheRoute() {
        for (reported, expected) in [(0, 2), (1, 2), (2, 2), (6, 6), (8, 8), (16, 8)] {
            let transcode = ServerHLSTranscode(hevc: true, hdrDisplay: false, audioChannels: reported)
            XCTAssertEqual(transcode.audioChannels, expected, "\(reported)")
            for server in [ServerHLSTranscode.Server.jellyfin, .emby(fragmentedMP4: true)] {
                for profile in transcode.profiles(for: server, source: fullHDH264) {
                    XCTAssertEqual(profile["MaxAudioChannels"] as? String, String(expected), "\(reported)")
                }
            }
        }
    }

    /// A quality cap reaches every transcoding profile, and the request
    /// only changes the profiles, not the direct play decision.
    func testQualityCapReachesEveryTranscodingProfile() throws {
        for (core, body) in bodies(source: uhdHEVC, quality: "1080p", device: .declared, transcode: surround) {
            XCTAssertEqual(body["EnableDirectPlay"] as? Bool, false, core)
            XCTAssertEqual(body["AllowVideoStreamCopy"] as? Bool, false, core)
            let profiles = transcodes(body)
            XCTAssertFalse(profiles.isEmpty, core)
            for profile in profiles { XCTAssertEqual(profile["MaxHeight"] as? Int, 1_080, core) }
        }
        for (core, body) in bodies(source: uhdHEVC, quality: nil, device: .declared, transcode: surround) {
            XCTAssertEqual(body["EnableDirectPlay"] as? Bool, true, core)
            XCTAssertNil(body["AllowVideoStreamCopy"], core)
            for profile in transcodes(body) { XCTAssertNil(profile["MaxHeight"], core) }
        }
    }

    /// An HEVC device with an HDR display on a 5.1 route.
    private let surround = ServerHLSTranscode(hevc: true, hdrDisplay: true, audioChannels: 6)

    private func transcodes(_ body: [String: Any]) -> [[String: Any]] {
        (body["DeviceProfile"] as? [String: Any])?["TranscodingProfiles"] as? [[String: Any]] ?? []
    }

    /// The body with its transcoding profiles left out: everything that
    /// decides direct play and direct stream.
    private static func withoutTranscodingProfiles(_ body: [String: Any]) -> [String: Any] {
        var body = body
        var profile = body["DeviceProfile"] as? [String: Any] ?? [:]
        profile["TranscodingProfiles"] = nil
        body["DeviceProfile"] = profile
        return body
    }

    // MARK: - Device limits

    func testAppleTVHDStillDirectPlaysFullHDH264AndMergesTheQualityCap() throws {
        for (core, body) in bodies(source: fullHDH264, quality: nil, device: appleTVHD) {
            XCTAssertEqual(body["EnableDirectPlay"] as? Bool, true, core)
            XCTAssertNil(body["AllowVideoStreamCopy"], core)
        }
        for (core, body) in bodies(source: fullHDH264, quality: "720p", device: appleTVHD) {
            XCTAssertEqual(body["EnableDirectPlay"] as? Bool, false, core)
            let profile = try XCTUnwrap(body["DeviceProfile"] as? [String: Any], core)
            let codecProfiles = try XCTUnwrap(profile["CodecProfiles"] as? [[String: Any]], core)
            XCTAssertEqual(limits(codecProfiles, codec: nil), ["Width": "1920", "Height": "720"], core)
            XCTAssertEqual(limits(codecProfiles, codec: "h264")?["Height"], "1080", core)
            let transcode = try XCTUnwrap((profile["TranscodingProfiles"] as? [[String: Any]])?.first, core)
            XCTAssertEqual(transcode["MaxHeight"] as? Int, 720, core)
        }
    }

    // MARK: - Trusted devices without AV1 hardware

    private let uhdAV1: [String: Any] = ["MediaStreams": [["Type": "Video", "Codec": "av1", "Width": 3_840,
                                                            "Height": 2_160, "BitDepth": 10, "VideoRange": "HDR"]]]

    /// A trusted device (Apple TV 4K, iPhone or iPad) with or without AV1
    /// hardware. VP9 hardware never changes the request.
    private func trustedDevice(av1Hardware: Bool, vp9Hardware: Bool = false) -> DeviceProfileVideoLimits {
        let mode = AppleDecodeCapabilities.streamingVideoCapabilityModeForDevice(
            isTVOS: true, isSimulator: false, machineIdentifier: "AppleTV14,1", usesLucid: true)
        XCTAssertEqual(mode, .vividDeclared)
        let limits = AppleDecodeCapabilities.declaredSoftwareLimits { type in
            type == kCMVideoCodecType_AV1 ? av1Hardware : type == kCMVideoCodecType_VP9 ? vp9Hardware : true
        }
        return .make(mode: mode, attestation: AppleDecodeCapabilities.videoDecodeAttestation(),
                     declaredSoftwareLimits: limits, maxWidth: 3_840, maxHeight: 2_160)
    }

    func testTrustedDeviceWithoutAV1HardwareKeepsEveryCodecButBoundsAV1() throws {
        let device = trustedDevice(av1Hardware: false)
        XCTAssertNil(device.maxWidth)
        XCTAssertNil(device.maxHeight)
        XCTAssertEqual(device.envelopes.map(\.codec), ["av1", "mpeg4", "msmpeg4v3"])
        for (core, body) in bodies(source: uhdAV1, quality: nil, device: device) {
            // Emby and Jellyfin decide on the codec profile; nothing is forced off.
            XCTAssertEqual(body["EnableDirectPlay"] as? Bool, true, core)
            XCTAssertEqual(body["EnableDirectStream"] as? Bool, true, core)
            XCTAssertNil(body["AllowVideoStreamCopy"], core)
            let profile = try XCTUnwrap(body["DeviceProfile"] as? [String: Any], core)
            XCTAssertEqual(try directPlayCodecs(profile), ["h264", "hevc", "av1", "mpeg2video", "vp9", "mpeg4", "msmpeg4v3"], core)
            let codecProfiles = try XCTUnwrap(profile["CodecProfiles"] as? [[String: Any]], core)
            XCTAssertEqual(codecProfiles.count, 3, core)
            XCTAssertNil(limits(codecProfiles, codec: nil), "no device-wide ceiling: \(core)")
            XCTAssertEqual(limits(codecProfiles, codec: "av1"),
                           ["Width": "1920", "Height": "1080", "VideoFramerate": "30", "VideoBitDepth": "10",
                            "VideoBitrate": "3000000", "VideoProfile": "main"], core)
            for codec in ["h264", "hevc", "mpeg2video", "vp9"] {
                XCTAssertNil(limits(codecProfiles, codec: codec), "\(core) \(codec)")
            }
            let transcode = try XCTUnwrap((profile["TranscodingProfiles"] as? [[String: Any]])?.first, core)
            XCTAssertNil(transcode["MaxHeight"], core)
            XCTAssertNil(transcode["MaxWidth"], core)
        }
    }

    /// XviD, DivX and MP2 files play untouched on trusted devices, as they do
    /// on Silo, with MPEG-4 kept to what software decoding has room for.
    /// VC-1 is still converted.
    func testTrustedDevicesDirectPlayMPEG4AndMP2() throws {
        for av1 in [false, true] {
            for (core, body) in bodies(source: fullHDH264, quality: nil, device: trustedDevice(av1Hardware: av1)) {
                let profile = try XCTUnwrap(body["DeviceProfile"] as? [String: Any], core)
                let codecs = try directPlayCodecs(profile)
                XCTAssertTrue(Set(codecs).isSuperset(of: ["mpeg4", "msmpeg4v3"]), core)
                XCTAssertFalse(codecs.contains("vc1"), core)
                XCTAssertTrue(try directPlayAudioCodecs(profile).contains("mp2"), core)
                let codecProfiles = try XCTUnwrap(profile["CodecProfiles"] as? [[String: Any]], core)
                for codec in ["mpeg4", "msmpeg4v3"] {
                    XCTAssertEqual(limits(codecProfiles, codec: codec),
                                   ["Width": "1920", "Height": "1080", "VideoFramerate": "30", "VideoBitDepth": "8",
                                    "VideoBitrate": "20000000"], "\(core) \(codec)")
                }
            }
        }
    }

    func testOnlyAV1HardwareDecidesTheEnvelope() {
        for vp9 in [false, true] {
            XCTAssertEqual(trustedDevice(av1Hardware: false, vp9Hardware: vp9).envelopes.map(\.codec),
                           ["av1", "mpeg4", "msmpeg4v3"])
            XCTAssertEqual(trustedDevice(av1Hardware: true, vp9Hardware: vp9), .declared)
        }
    }

    /// Apart from the codec profiles (and the transcoding profiles, which
    /// don't decide direct play), the request is the one trusted devices
    /// always sent, and a chosen quality's height still comes first.
    func testTrustedDeviceWithoutHardwareOtherwiseSendsTheSameRequest() throws {
        let device = trustedDevice(av1Hardware: false)
        for quality in [nil, "720p"] as [String?] {
            for source in [uhdAV1, uhdHEVC, fullHDH264] {
                let height = ApplePlaybackQuality.requestOptions.first { $0.id == quality }?.resolution
                for (core, body) in bodies(source: source, quality: quality, device: device) {
                    var legacy = Self.legacyBody(name: "Vivid", start: 0, audioIndex: nil, subtitleIndex: nil,
                                                 bitrateKbps: nil, source: source, quality: quality)
                    var actual = body
                    var legacyProfile = try XCTUnwrap(legacy["DeviceProfile"] as? [String: Any])
                    var actualProfile = try XCTUnwrap(actual["DeviceProfile"] as? [String: Any])
                    let codecProfiles = try XCTUnwrap(actualProfile["CodecProfiles"] as? [[String: Any]], core)
                    let legacyCodecProfiles = legacyProfile["CodecProfiles"] as? [[String: Any]] ?? []
                    XCTAssertEqual(codecProfiles.count, legacyCodecProfiles.count + 1, core)
                    // The device's own AV1 limit goes ahead of the MPEG-4 ones.
                    let withoutAV1 = codecProfiles.filter { $0["Codec"] as? String != "av1" }
                    XCTAssertEqual(withoutAV1 as NSArray, legacyCodecProfiles as NSArray, core)
                    for key in ["CodecProfiles", "TranscodingProfiles"] {
                        legacyProfile[key] = nil
                        actualProfile[key] = nil
                    }
                    legacy["DeviceProfile"] = legacyProfile
                    actual["DeviceProfile"] = actualProfile
                    XCTAssertEqual(actual as NSDictionary, legacy as NSDictionary,
                                   "\(core) quality \(height ?? "nil")")
                }
            }
        }
    }

    /// Apple TV 4K, iPhone and iPad with AV1 hardware must send exactly the
    /// request they sent before Apple TV HD had its own limits, apart from
    /// the MPEG-4 and MP2 formats added since.
    /// Every Apple TV 4K generation and a range of iPhones and iPads are
    /// compared with `legacyBody`, across sources, every quality choice and
    /// both bitrate paths.
    func testAppleTV4KIPhoneAndIPadSendTheSameRequestAsBefore() {
        let machines = [(true, "AppleTV6,2"), (true, "AppleTV11,1"), (true, "AppleTV14,1"),
                        (false, "iPhone11,2"), (false, "iPhone17,1"), (false, "iPad8,1"), (false, "iPad16,3")]
        let sources: [[String: Any]] = [
            uhdHEVC, fullHDH264,
            ["MediaStreams": [["Type": "Video", "Codec": "hevc", "Width": 3_840, "Height": 2_160, "DvProfile": 8,
                               "VideoRangeType": "DOVIWithHDR10"]]],
            ["MediaStreams": [["Type": "Video", "Codec": "av1", "Width": 3_840, "Height": 1_600, "BitDepth": 10]]],
            ["MediaStreams": [["Type": "Video", "Codec": "mpeg2video", "Width": 720, "Height": 576]]],
            ["MediaStreams": [["Type": "Audio", "Codec": "aac"]]],
            [:],
        ]
        let qualities: [String?] = [nil, ApplePlaybackQuality.autoId, ApplePlaybackQuality.originalId]
            + ApplePlaybackQuality.requestOptions.map(\.id)
        for (isTVOS, machine) in machines {
            let mode = AppleDecodeCapabilities.streamingVideoCapabilityModeForDevice(
                isTVOS: isTVOS, isSimulator: false, machineIdentifier: machine, usesLucid: true)
            XCTAssertEqual(mode, .vividDeclared, machine)
            let device = DeviceProfileVideoLimits.make(
                mode: mode, attestation: AppleDecodeCapabilities.videoDecodeAttestation(),
                declaredSoftwareLimits: AppleDecodeCapabilities.declaredSoftwareLimits { $0 == kCMVideoCodecType_AV1 },
                maxWidth: 3_840, maxHeight: 2_160)
            XCTAssertEqual(device, .declared, machine)
            for source in sources {
                for quality in qualities {
                    for bitrate in [nil, 10_000] as [Int?] {
                        let emby = EmbyPlayback.playbackInfoBody(
                            userID: "user", sourceID: "source", start: 754.5, audioIndex: 2, subtitleIndex: 3,
                            bitrateKbps: bitrate, source: source, quality: quality, device: device, transcode: surround,
                            serverVersion: "4.9.1.90")
                        let jellyfin = JellyfinPlayback.playbackInfoBody(
                            userID: "user", sourceID: "source", start: 754.5, audioIndex: 2, subtitleIndex: 3,
                            bitrateKbps: bitrate, source: source, quality: quality, device: device, transcode: surround,
                            serverVersion: "10.11.11")
                        let label = "\(machine) quality \(quality ?? "nil") bitrate \(bitrate.map(String.init) ?? "nil")"
                        let legacy = Self.legacyBody(
                            name: "Vivid", start: 754.5, audioIndex: 2, subtitleIndex: 3, bitrateKbps: bitrate,
                            source: source, quality: quality)
                        for (core, server, body) in [("Emby", ServerHLSTranscode.Server.emby(fragmentedMP4: true), emby),
                                                     ("Jellyfin", .jellyfin, jellyfin)] {
                            XCTAssertEqual(Self.withoutTranscodingProfiles(body) as NSDictionary,
                                           Self.withoutTranscodingProfiles(legacy) as NSDictionary, "\(core) \(label)")
                            let height = (transcodes(legacy).first?["MaxHeight"]) as? Int
                            let expected = surround.profiles(for: server, source: source).map { profile in
                                var profile = profile
                                if let height { profile["MaxHeight"] = height }
                                return profile
                            }
                            XCTAssertEqual(transcodes(body) as NSArray, expected as NSArray, "\(core) \(label)")
                        }
                    }
                }
            }
        }
    }

    /// The Emby and Jellyfin PlaybackInfo body as `main` built it at 07ae0da,
    /// before the device limits, kept verbatim apart from the profile name the
    /// two cores used (and with `connection.userID` and `sourceID` inlined) and
    /// the MPEG-4 and MP2 formats added since.
    private static func legacyBody(name: String, start: Double, audioIndex: Int?, subtitleIndex: Int?,
                                   bitrateKbps: Int?, source: [String: Any], quality: String?) -> [String: Any] {
        var body: [String: Any] = ["UserId":"user", "MediaSourceId":"source", "StartTimeTicks":EmbyPlayback.ticks(start),
            "IsPlayback":true, "AutoOpenLiveStream":false, "EnableDirectPlay":true, "EnableDirectStream":true, "EnableTranscoding":true,
            "SubtitleStreamIndex":subtitleIndex ?? -1,
            "DeviceProfile": ["Name":name, "MaxStreamingBitrate": (bitrateKbps ?? 200_000) * 1000,
                "DirectPlayProfiles":[["Type":"Video", "Container":"mkv,mp4,m4v,mov,avi,ts,m2ts,webm", "VideoCodec":"h264,hevc,av1,mpeg2video,vp9,mpeg4,msmpeg4v3", "AudioCodec":"aac,ac3,eac3,flac,alac,mp3,opus,vorbis,truehd,dts,pcm_s16le,pcm_s24le,mp2"]],
                "TranscodingProfiles":[["Type":"Video", "Container":"ts", "Protocol":"hls", "VideoCodec":"h264", "AudioCodec":"aac", "Context":"Streaming", "MaxAudioChannels":"2", "MinSegments":2, "SegmentLength":6]],
                "SubtitleProfiles":[["Format":"srt", "Method":"External"], ["Format":"ass", "Method":"External"], ["Format":"ssa", "Method":"External"], ["Format":"vtt", "Method":"External"], ["Format":"pgssub", "Method":"Embed"], ["Format":"dvdsub", "Method":"Embed"]]]]
        if let bitrateKbps, bitrateKbps > 0 { body["MaxStreamingBitrate"] = bitrateKbps * 1000 }
        if let audioIndex { body["AudioStreamIndex"] = audioIndex }
        let hdr = true, dolbyVision = true
        let video = (source["MediaStreams"] as? [[String:Any]] ?? []).first { $0["Type"] as? String == "Video" } ?? [:]
        let range = ((video["VideoRangeType"] as? String ?? "") + " " + (video["VideoRange"] as? String ?? "")).lowercased()
        let isDV = (video["DvProfile"] as? Int ?? 0) > 0 || range.contains("dovi") || range.contains("dolby")
        let isHDR = isDV || range.contains("hdr") || range.contains("hlg")
        let height = ApplePlaybackQuality.requestOptions.first { $0.id == quality }?.resolution
            .split(separator:"p").first.flatMap { Int($0) }
        var profile = body["DeviceProfile"] as? [String:Any] ?? [:]
        let mpeg4Limits: [(String, String)] = [("Width", "1920"), ("Height", "1080"), ("VideoFramerate", "30"),
                                               ("VideoBitDepth", "8"), ("VideoBitrate", "20000000")]
        var mpeg4Conditions: [[String:Any]] = []
        for (property, value) in mpeg4Limits {
            mpeg4Conditions.append(["Condition":"LessThanEqual", "Property":property, "Value":value, "IsRequired":false])
        }
        var mpeg4: [[String:Any]] = []
        for codec in ["mpeg4", "msmpeg4v3"] {
            mpeg4.append(["Type":"Video", "Codec":codec, "Conditions":mpeg4Conditions])
        }
        profile["CodecProfiles"] = mpeg4
        if let height {
            let overall: [String:Any] = ["Type":"Video","Conditions":[["Condition":"LessThanEqual","Property":"Height","Value":String(height),"IsRequired":false]]]
            profile["CodecProfiles"] = [overall] + mpeg4
            var transcodes = profile["TranscodingProfiles"] as? [[String:Any]] ?? []
            for index in transcodes.indices { transcodes[index]["MaxHeight"] = height }
            profile["TranscodingProfiles"] = transcodes
        }
        let resize = height.map { (video["Height"] as? Int ?? 0) > $0 } ?? false
        if resize || (!hdr && isHDR) || (!dolbyVision && isDV) {
            body["EnableDirectPlay"] = false
            body["EnableDirectStream"] = false
            body["AllowVideoStreamCopy"] = false
        }
        body["DeviceProfile"] = profile
        return body
    }

    /// Apple TV HD: H.264 only, on a stereo TV.
    private let appleTVHDTranscode = ServerHLSTranscode(hevc: false, hdrDisplay: false, audioChannels: 2)

    private func bodies(source: [String: Any], quality: String?, device: DeviceProfileVideoLimits,
                        transcode: ServerHLSTranscode? = nil, embyVersion: String = "4.9.1.90",
                        jellyfinVersion: String = "10.11.11") -> [(String, [String: Any])] {
        let transcode = transcode ?? appleTVHDTranscode
        return [
            ("Emby", EmbyPlayback.playbackInfoBody(
                userID: "user", sourceID: "source", start: 0, audioIndex: nil, subtitleIndex: nil,
                bitrateKbps: nil, source: source, quality: quality, device: device, transcode: transcode,
                serverVersion: embyVersion)),
            ("Jellyfin", JellyfinPlayback.playbackInfoBody(
                userID: "user", sourceID: "source", start: 0, audioIndex: nil, subtitleIndex: nil,
                bitrateKbps: nil, source: source, quality: quality, device: device, transcode: transcode,
                serverVersion: jellyfinVersion)),
        ]
    }

    private func directPlayCodecs(_ profile: [String: Any]) throws -> [String] {
        let directPlay = try XCTUnwrap((profile["DirectPlayProfiles"] as? [[String: Any]])?.first)
        return (directPlay["VideoCodec"] as? String ?? "").split(separator: ",").map(String.init)
    }

    private func directPlayAudioCodecs(_ profile: [String: Any]) throws -> [String] {
        let directPlay = try XCTUnwrap((profile["DirectPlayProfiles"] as? [[String: Any]])?.first)
        return (directPlay["AudioCodec"] as? String ?? "").split(separator: ",").map(String.init)
    }

    /// Each condition's property and value, for the profile with that codec
    /// (nil for the profile that applies to every codec). Every condition is
    /// optional, and all but the profile list are upper bounds.
    private func limits(_ profiles: [[String: Any]], codec: String?) -> [String: String]? {
        guard let profile = profiles.first(where: { $0["Codec"] as? String == codec }) else { return nil }
        let conditions = profile["Conditions"] as? [[String: Any]] ?? []
        for condition in conditions {
            let isProfile = condition["Property"] as? String == "VideoProfile"
            XCTAssertEqual(condition["Condition"] as? String, isProfile ? "EqualsAny" : "LessThanEqual")
            XCTAssertEqual(condition["IsRequired"] as? Bool, false)
        }
        return Dictionary(uniqueKeysWithValues: conditions.compactMap { condition in
            (condition["Property"] as? String).map { ($0, condition["Value"] as? String ?? "") }
        })
    }
}
