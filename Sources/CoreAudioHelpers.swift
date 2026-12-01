import AppKit
import CoreAudio
import Foundation

struct OutputDeviceInfo: Equatable {
    let deviceID: AudioDeviceID
    let uid: String
    let name: String
    let transportType: UInt32
    let isDefault: Bool
}

struct AudioAppInfo {
    let bundleID: String
    let name: String
    let icon: NSImage?
    let processObjectIDs: [AudioObjectID]
    let isPlayingAudio: Bool
}

enum CoreAudioHelpers {
    static func getStringProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanaged) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }

    static func getUInt32Property(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    static func getStreamFormat(
        _ deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &format)
        return status == noErr ? format : nil
    }

    static func hasOutputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
        return status == noErr && size > 0
    }

    static func getDefaultOutputDeviceID() -> AudioDeviceID {
        getUInt32Property(
            AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice
        ) ?? kAudioObjectUnknown
    }

    static func getOutputDevices() -> [OutputDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs) == noErr else {
            return []
        }

        let defaultID = getDefaultOutputDeviceID()
        var results: [OutputDeviceInfo] = []

        for id in deviceIDs {
            guard hasOutputStreams(id),
                  let uid = getStringProperty(id, selector: kAudioDevicePropertyDeviceUID),
                  let name = getStringProperty(id, selector: kAudioDevicePropertyDeviceNameCFString) else {
                continue
            }
            // Skip any private or AppAudioRouter aggregate devices
            if name.hasPrefix("AppAudioRouter-") || uid.hasPrefix("AppAudioRouter-") {
                continue
            }
            let transport = getUInt32Property(id, selector: kAudioDevicePropertyTransportType) ?? 0
            results.append(OutputDeviceInfo(
                deviceID: id,
                uid: uid,
                name: name,
                transportType: transport,
                isDefault: id == defaultID
            ))
        }
        return results
    }

    static func getAudioProcessObjectIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var procs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &procs) == noErr else {
            return []
        }
        return procs
    }

    /// Maps helper/WebKit audio process bundle IDs and names to their user-facing parent app bundle ID.
    private static func resolveParentBundleID(pid: pid_t, rawBundleID: String) -> String {
        if let app = NSRunningApplication(processIdentifier: pid) {
            let locName = app.localizedName ?? ""
            if rawBundleID.hasPrefix("com.apple.WebKit.") {
                if locName.hasPrefix("Safari") {
                    return "com.apple.Safari"
                }
            }
            if rawBundleID.hasSuffix(".helper") || rawBundleID.hasSuffix(".Helper") {
                let trimmed = rawBundleID
                    .replacingOccurrences(of: ".helper", with: "")
                    .replacingOccurrences(of: ".Helper", with: "")
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return rawBundleID
    }

    /// Returns user-facing apps that either currently have CoreAudio process objects or are regular GUI apps.
    static func getRoutableApps(savedRoutes: [String: String]) -> [AudioAppInfo] {
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil
        }

        var guiAppsByBundle: [String: NSRunningApplication] = [:]
        for app in runningApps {
            if let bid = app.bundleIdentifier {
                guiAppsByBundle[bid] = app
            }
        }

        var procObjectsByBundle: [String: [AudioObjectID]] = [:]
        var playingByBundle: [String: Bool] = [:]

        for procObj in getAudioProcessObjectIDs() {
            guard let rawBundle = getStringProperty(procObj, selector: kAudioProcessPropertyBundleID),
                  !rawBundle.isEmpty,
                  let pidVal = getUInt32Property(procObj, selector: kAudioProcessPropertyPID) else {
                continue
            }
            let pid = pid_t(pidVal)
            let parentBundle = resolveParentBundleID(pid: pid, rawBundleID: rawBundle)

            // Only surface processes that belong to a regular GUI app or have a saved route
            if guiAppsByBundle[parentBundle] != nil || savedRoutes[parentBundle] != nil {
                procObjectsByBundle[parentBundle, default: []].append(procObj)
                let isOut = (getUInt32Property(procObj, selector: kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
                if isOut {
                    playingByBundle[parentBundle] = true
                }
            }
        }

        var items: [AudioAppInfo] = []
        var seenBundles = Set<String>()

        // 1. Currently playing or CoreAudio-registered GUI apps
        for (bundleID, app) in guiAppsByBundle {
            if bundleID == Bundle.main.bundleIdentifier { continue }
            seenBundles.insert(bundleID)
            items.append(AudioAppInfo(
                bundleID: bundleID,
                name: app.localizedName ?? bundleID,
                icon: app.icon,
                processObjectIDs: procObjectsByBundle[bundleID] ?? [],
                isPlayingAudio: playingByBundle[bundleID] ?? false
            ))
        }

        // 2. Saved routes for apps not currently running
        for bundleID in savedRoutes.keys where !seenBundles.contains(bundleID) {
            let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            let name = appURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleName") as? String }
                ?? appURL?.deletingPathExtension().lastPathComponent
                ?? bundleID
            let icon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            items.append(AudioAppInfo(
                bundleID: bundleID,
                name: name,
                icon: icon,
                processObjectIDs: [],
                isPlayingAudio: false
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.isPlayingAudio != rhs.isPlayingAudio {
                return lhs.isPlayingAudio && !rhs.isPlayingAudio
            }
            let lhsHasRoute = savedRoutes[lhs.bundleID] != nil
            let rhsHasRoute = savedRoutes[rhs.bundleID] != nil
            if lhsHasRoute != rhsHasRoute {
                return lhsHasRoute && !rhsHasRoute
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}
