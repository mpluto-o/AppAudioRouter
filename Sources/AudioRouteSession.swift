import AudioToolbox
import CoreAudio
import Foundation

/// Routes audio from a specific app's CoreAudio process objects to a target output device,
/// with real-time per-app volume scaling.
final class AudioRouteSession {
    let bundleID: String
    let targetDeviceUID: String
    private(set) var processObjectIDs: [AudioObjectID]

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var isRunning = false

    /// Linear slider value in 0.0...1.0, backed by a pointer for lock-free real-time IOProc reads.
    private let gainPtr: UnsafeMutablePointer<Float> = {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        p.initialize(to: 1.0)
        return p
    }()

    var volume: Float = 1.0 {
        didSet {
            let clamped = max(0.0, min(1.0, volume))
            // Perceptual volume curve: x^2 feels natural to human hearing while keeping 1.0 exact
            let gain: Float = clamped <= 0.001 ? 0.0 : (clamped >= 0.999 ? 1.0 : clamped * clamped)
            gainPtr.pointee = gain
        }
    }

    init(bundleID: String, targetDeviceUID: String, processObjectIDs: [AudioObjectID], volume: Float = 1.0) {
        self.bundleID = bundleID
        self.targetDeviceUID = targetDeviceUID
        self.processObjectIDs = processObjectIDs
        self.volume = volume
        let clamped = max(0.0, min(1.0, volume))
        self.gainPtr.pointee = clamped <= 0.001 ? 0.0 : (clamped >= 0.999 ? 1.0 : clamped * clamped)
    }

    deinit {
        stop()
        gainPtr.deinitialize(count: 1)
        gainPtr.deallocate()
    }

    func start() -> Bool {
        stop()

        guard !processObjectIDs.isEmpty else {
            return false
        }

        let tapDesc = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        tapDesc.name = "AppAudioRouter-\(bundleID)"
        tapDesc.uuid = UUID()
        tapDesc.muteBehavior = .mutedWhenTapped
        tapDesc.isPrivate = true

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown,
              let tapUID = CoreAudioHelpers.getStringProperty(createdTapID, selector: kAudioTapPropertyUID) else {
            if createdTapID != kAudioObjectUnknown {
                AudioHardwareDestroyProcessTap(createdTapID)
            }
            return false
        }
        self.tapID = createdTapID

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AppAudioRouter-\(bundleID)",
            kAudioAggregateDeviceUIDKey: "AppAudioRouter-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: targetDeviceUID,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: targetDeviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ],
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceIsPrivateKey: true
        ]

        var createdAggID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(createdTapID)
            self.tapID = kAudioObjectUnknown
            return false
        }
        self.aggregateDeviceID = createdAggID

        let gainPointer = self.gainPtr
        var createdIOProc: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&createdIOProc, createdAggID, nil) { _, inInputData, _, outOutputData, _ in
            let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            let outList = UnsafeMutableAudioBufferListPointer(outOutputData)
            let gain = gainPointer.pointee

            if gain <= 0.0 {
                for i in 0..<outList.count {
                    if let outPtr = outList[i].mData {
                        memset(outPtr, 0, Int(outList[i].mDataByteSize))
                    }
                }
                return
            }

            if inList.count == outList.count {
                for i in 0..<outList.count {
                    guard let outPtr = outList[i].mData else { continue }
                    let outBytes = Int(outList[i].mDataByteSize)
                    if let inPtr = inList[i].mData {
                        let inBytes = Int(inList[i].mDataByteSize)
                        let copyBytes = min(inBytes, outBytes)
                        if gain >= 0.999 {
                            memcpy(outPtr, inPtr, copyBytes)
                        } else {
                            let sampleCount = copyBytes / MemoryLayout<Float>.size
                            let src = inPtr.assumingMemoryBound(to: Float.self)
                            let dst = outPtr.assumingMemoryBound(to: Float.self)
                            for s in 0..<sampleCount {
                                dst[s] = src[s] * gain
                            }
                        }
                        if outBytes > copyBytes {
                            memset(outPtr.advanced(by: copyBytes), 0, outBytes - copyBytes)
                        }
                    } else {
                        memset(outPtr, 0, outBytes)
                    }
                }
            } else if inList.count == 1 && outList.count >= 2,
                      let inPtr = inList[0].mData {
                let inCh = Int(inList[0].mNumberChannels)
                let frames = Int(inList[0].mDataByteSize) / (MemoryLayout<Float>.size * max(inCh, 1))
                let src = inPtr.assumingMemoryBound(to: Float.self)
                for ch in 0..<outList.count {
                    guard let outPtr = outList[ch].mData else { continue }
                    let dst = outPtr.assumingMemoryBound(to: Float.self)
                    let outFrames = Int(outList[ch].mDataByteSize) / MemoryLayout<Float>.size
                    let count = min(frames, outFrames)
                    let srcCh = min(ch, max(inCh - 1, 0))
                    for f in 0..<count {
                        dst[f] = src[f * inCh + srcCh] * gain
                    }
                    if outFrames > count {
                        memset(outPtr.advanced(by: count * MemoryLayout<Float>.size), 0, (outFrames - count) * MemoryLayout<Float>.size)
                    }
                }
            } else if inList.count >= 2 && outList.count == 1,
                      let outPtr = outList[0].mData {
                let outCh = Int(outList[0].mNumberChannels)
                let outFrames = Int(outList[0].mDataByteSize) / (MemoryLayout<Float>.size * max(outCh, 1))
                let dst = outPtr.assumingMemoryBound(to: Float.self)
                let inFrames = Int(inList[0].mDataByteSize) / MemoryLayout<Float>.size
                let count = min(inFrames, outFrames)
                for ch in 0..<outCh {
                    let srcCh = min(ch, inList.count - 1)
                    if let inPtr = inList[srcCh].mData {
                        let src = inPtr.assumingMemoryBound(to: Float.self)
                        for f in 0..<count {
                            dst[f * outCh + ch] = src[f] * gain
                        }
                    }
                }
            }
        }

        guard ioStatus == noErr, let proc = createdIOProc else {
            stop()
            return false
        }
        self.ioProcID = proc

        let startStatus = AudioDeviceStart(createdAggID, proc)
        guard startStatus == noErr else {
            stop()
            return false
        }

        self.isRunning = true
        return true
    }

    func stop() {
        if isRunning, aggregateDeviceID != kAudioObjectUnknown, let proc = ioProcID {
            AudioDeviceStop(aggregateDeviceID, proc)
        }
        isRunning = false

        if aggregateDeviceID != kAudioObjectUnknown, let proc = ioProcID {
            AudioDeviceDestroyIOProcID(aggregateDeviceID, proc)
        }
        ioProcID = nil

        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }
}
