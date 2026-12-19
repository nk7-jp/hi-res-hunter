import AVFoundation
import Foundation

/// What we know about a file before analysing its samples.
struct SourceInfo {
    var url: URL
    var formatName: String          // "FLAC", "WAV", "MP3", "DSD64 (DSF)" …
    var sampleRate: Double          // rate of the PCM we analyse
    var fileSampleRate: Double      // rate stored in the file (2.8224 MHz for DSD64)
    var bitsPerSample: Int?         // nil for lossy and DSD
    var isLossy: Bool
    var isDSD: Bool
    var channels: Int
    var frames: Int64               // PCM frames at `sampleRate`
    var fileSize: Int64

    var duration: Double { Double(frames) / sampleRate }
    var bitrateKbps: Double { duration > 0 ? Double(fileSize) * 8 / duration / 1000 : 0 }
}

/// Streams a file as deinterleaved Float32 stereo PCM.
protocol AudioSource: AnyObject {
    var info: SourceInfo { get }
    /// Reads up to `maxFrames`. Returns false at the end of the file.
    func read(maxFrames: Int, left: inout [Float], right: inout [Float]) throws -> Bool
}

enum AudioSourceError: LocalizedError {
    case unsupported(String)
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case let .unsupported(s): "対応していない形式です：\(s)"
        case let .corrupt(s): "ファイルを読めませんでした：\(s)"
        }
    }
}

func openAudioSource(_ url: URL) throws -> AudioSource {
    switch url.pathExtension.lowercased() {
    case "dsf": return try DSDSource(url: url, container: .dsf)
    case "dff", "dsdiff": return try DSDSource(url: url, container: .dff)
    case "ogg", "opus", "oga":
        throw AudioSourceError.unsupported("Ogg / Opus（次の更新で対応予定）")
    default: return try AVFileSource(url: url)
    }
}

/// WAV, AIFF, FLAC, ALAC, MP3, AAC/M4A and anything else Core Audio can decode.
final class AVFileSource: AudioSource {
    let info: SourceInfo
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer

    init(url: URL) throws {
        do {
            file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw AudioSourceError.unsupported(url.pathExtension.uppercased())
        }
        let asbd = file.fileFormat.streamDescription.pointee
        let lossy = Self.lossyFormats.contains(asbd.mFormatID)
        var bits: Int? = nil
        if !lossy {
            if asbd.mBitsPerChannel > 0 {
                bits = Int(asbd.mBitsPerChannel)
            } else if asbd.mFormatID == kAudioFormatFLAC || asbd.mFormatID == kAudioFormatAppleLossless {
                // Lossless codecs keep the source depth in the format flags.
                switch asbd.mFormatFlags {
                case kAppleLosslessFormatFlag_16BitSourceData: bits = 16
                case kAppleLosslessFormatFlag_20BitSourceData: bits = 20
                case kAppleLosslessFormatFlag_24BitSourceData: bits = 24
                case kAppleLosslessFormatFlag_32BitSourceData: bits = 32
                default: bits = nil
                }
            }
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
        info = SourceInfo(
            url: url,
            formatName: Self.name(for: asbd.mFormatID, ext: url.pathExtension),
            sampleRate: file.processingFormat.sampleRate,
            fileSampleRate: asbd.mSampleRate,
            bitsPerSample: bits,
            isLossy: lossy,
            isDSD: false,
            channels: Int(file.processingFormat.channelCount),
            frames: file.length,
            fileSize: size ?? 0
        )
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65536) else {
            throw AudioSourceError.corrupt("バッファを確保できません")
        }
        buffer = buf
    }

    func read(maxFrames: Int, left: inout [Float], right: inout [Float]) throws -> Bool {
        // AVAudioFile throws eofErr instead of returning zero frames at the end.
        guard file.framePosition < file.length else { return false }
        buffer.frameLength = 0
        let count = AVAudioFrameCount(min(maxFrames, Int(buffer.frameCapacity)))
        try file.read(into: buffer, frameCount: count)
        let n = Int(buffer.frameLength)
        guard n > 0, let data = buffer.floatChannelData else { return false }
        left.removeAll(keepingCapacity: true)
        right.removeAll(keepingCapacity: true)
        left.append(contentsOf: UnsafeBufferPointer(start: data[0], count: n))
        let r = buffer.format.channelCount > 1 ? data[1] : data[0]
        right.append(contentsOf: UnsafeBufferPointer(start: r, count: n))
        return true
    }

    private static let lossyFormats: Set<AudioFormatID> = [
        kAudioFormatMPEGLayer1, kAudioFormatMPEGLayer2, kAudioFormatMPEGLayer3,
        kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
        kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD, kAudioFormatOpus, kAudioFormatAC3,
        kAudioFormatEnhancedAC3,
    ]

    private static func name(for id: AudioFormatID, ext: String) -> String {
        switch id {
        case kAudioFormatLinearPCM:
            switch ext.lowercased() {
            case "aif", "aiff", "aifc": return "AIFF"
            case "caf": return "CAF (PCM)"
            default: return "WAV"
            }
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "AAC"
        case kAudioFormatOpus: return "Opus"
        default: return ext.uppercased()
        }
    }
}
