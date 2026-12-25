import AVFoundation
import CoreAudio
import Foundation

/// Captures the Mac's system output with a Core Audio process tap (macOS 14.2+).
/// The tap receives a copy of what is being played; it never sits in the output path,
/// so the user's audio is not processed or delayed by this app.
final class SystemAudioTap {
    enum TapError: LocalizedError {
        case coreAudio(String, OSStatus)
        case unsupportedFormat

        var errorDescription: String? {
            switch self {
            case let .coreAudio(step, status):
                return "\(step) に失敗しました（OSStatus \(status)）"
            case .unsupportedFormat:
                return "タップの音声フォーマットに対応していません"
            }
        }
    }

    /// Called on the tap's I/O queue with deinterleaved left/right samples.
    typealias SampleHandler = (_ left: UnsafeBufferPointer<Float>, _ right: UnsafeBufferPointer<Float>) -> Void

    private(set) var sampleRate: Double = 48_000
    private(set) var isRunning = false
    /// The output device the tap follows.
    private(set) var outputDeviceID = AudioObjectID(kAudioObjectUnknown)

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "jp.nk7.HiResHunter.tap", qos: .userInteractive)
    private var scratchL = [Float](repeating: 0, count: 8192)
    private var scratchR = [Float](repeating: 0, count: 8192)

    deinit { stop() }

    /// - Parameter excludeSelf: leave this app's own playback out (used when sending to the LAN,
    ///   so audio received from the LAN is not sent straight back).
    func start(excludeSelf: Bool = false, handler: @escaping SampleHandler) throws {
        guard !isRunning else { return }

        // 1. A tap of everything playing to the default output device, left audible (unmuted).
        //    A device-specific tap runs at the device's own rate (e.g. 96 kHz); the global
        //    stereo tap was always delivered at 48 kHz.
        let (outputID, outputUID) = try Self.defaultOutputDevice()
        outputDeviceID = outputID
        let excluded = excludeSelf ? Self.ownProcessObject().map { [$0] } ?? [] : []
        let description = CATapDescription(excludingProcesses: excluded, deviceUID: outputUID, stream: 0)
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        description.name = "Hi-Res Hunter"

        var newTap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &newTap), "プロセスタップの作成")
        tapID = newTap

        do {
            // 2. Tap format.
            var asbd = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioTapPropertyFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd), "タップのフォーマット取得")
            guard asbd.mFormatID == kAudioFormatLinearPCM,
                  asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  asbd.mBitsPerChannel == 32 else {
                throw TapError.unsupportedFormat
            }
            sampleRate = asbd.mSampleRate
            let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
            let channels = Int(asbd.mChannelsPerFrame)

            // 3. A private aggregate device that carries the tap.
            let aggregateDescription: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Hi-Res Hunter Tap",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                ]],
            ]
            var newAggregate = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &newAggregate), "集約デバイスの作成")
            aggregateID = newAggregate

            // 4. I/O proc. The first start triggers the "System Audio Recording" permission prompt.
            var procID: AudioDeviceIOProcID?
            let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { [weak self] _, inputData, _, _, _ in
                self?.deliver(inputData, interleaved: interleaved, channels: channels, handler: handler)
            }
            try check(status, "I/O コールバックの作成")
            ioProcID = procID
            try check(AudioDeviceStart(aggregateID, procID), "取得の開始")
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        outputDeviceID = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
    }

    // MARK: - Private

    private func deliver(_ data: UnsafePointer<AudioBufferList>, interleaved: Bool, channels: Int, handler: SampleHandler) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
        guard let first = buffers.first, let firstData = first.mData else { return }

        if interleaved {
            let stride = max(channels, 1)
            let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * stride)
            ensureScratch(frames)
            let src = firstData.assumingMemoryBound(to: Float.self)
            for i in 0..<frames {
                scratchL[i] = src[i * stride]
                scratchR[i] = stride > 1 ? src[i * stride + 1] : src[i * stride]
            }
            scratchL.withUnsafeBufferPointer { l in
                scratchR.withUnsafeBufferPointer { r in
                    handler(UnsafeBufferPointer(rebasing: l[0..<frames]), UnsafeBufferPointer(rebasing: r[0..<frames]))
                }
            }
        } else {
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let left = UnsafeBufferPointer(start: firstData.assumingMemoryBound(to: Float.self), count: frames)
            var right = left
            if buffers.count > 1, let rData = buffers[1].mData {
                right = UnsafeBufferPointer(start: rData.assumingMemoryBound(to: Float.self), count: frames)
            }
            handler(left, right)
        }
    }

    private func ensureScratch(_ frames: Int) {
        if scratchL.count < frames {
            scratchL = [Float](repeating: 0, count: frames)
            scratchR = [Float](repeating: 0, count: frames)
        }
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw TapError.coreAudio(step, status) }
    }

    /// This process as a Core Audio process object (nil until it has played something).
    private static func ownProcessObject() -> AudioObjectID? {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static func defaultOutputDevice() throws -> (AudioObjectID, String) {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr else { throw TapError.coreAudio("出力デバイスの取得", status) }

        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid)
        guard status == noErr, let uid else { throw TapError.coreAudio("出力デバイス UID の取得", status) }
        return (deviceID, uid.takeRetainedValue() as String)
    }
}
