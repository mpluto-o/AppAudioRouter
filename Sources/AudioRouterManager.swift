import AppKit
import CoreAudio
import Foundation

final class AudioRouterManager {
    static let shared = AudioRouterManager()

    /// bundleID -> targetDeviceUID
    private(set) var routes: [String: String] = [:]
    /// bundleID -> volume (0.0...1.0)
    private(set) var volumes: [String: Float] = [:]
    private var activeSessions: [String: AudioRouteSession] = [:]
    private var reconcileWorkItem: DispatchWorkItem?

    var onStateChanged: (() -> Void)?

    private var appSupportDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("AppAudioRouter", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var configURL: URL {
        appSupportDir.appendingPathComponent("routes.json")
    }

    private var volumesURL: URL {
        appSupportDir.appendingPathComponent("volumes.json")
    }

    private init() {
        loadRoutes()
        loadVolumes()
        setupListeners()
        reconcileRoutes()
    }

    func setRoute(bundleID: String, targetDeviceUID: String?) {
        if let uid = targetDeviceUID {
            routes[bundleID] = uid
        } else {
            routes.removeValue(forKey: bundleID)
        }
        saveRoutes()
        reconcileRoutes()
    }

    func getVolume(bundleID: String) -> Float {
        volumes[bundleID] ?? 1.0
    }

    func setVolume(bundleID: String, volume: Float, persist: Bool = true) {
        let clamped = max(0.0, min(1.0, volume))
        volumes[bundleID] = clamped
        activeSessions[bundleID]?.volume = clamped
        if persist {
            saveVolumes()
        }
    }

    func clearAllRoutes() {
        routes.removeAll()
        saveRoutes()
        reconcileRoutes()
    }

    func activeSessionCount() -> Int {
        activeSessions.count
    }

    func isSessionActive(bundleID: String) -> Bool {
        activeSessions[bundleID] != nil
    }

    func stopAllSessions() {
        for session in activeSessions.values {
            session.stop()
        }
        activeSessions.removeAll()
    }

    private func loadRoutes() {
        guard let data = try? Data(contentsOf: configURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        routes = decoded
    }

    private func saveRoutes() {
        guard let data = try? JSONEncoder().encode(routes) else { return }
        try? data.write(to: configURL, options: .atomic)
    }

    private func loadVolumes() {
        guard let data = try? Data(contentsOf: volumesURL),
              let decoded = try? JSONDecoder().decode([String: Float].self, from: data) else {
            return
        }
        volumes = decoded
    }

    private func saveVolumes() {
        guard let data = try? JSONEncoder().encode(volumes) else { return }
        try? data.write(to: volumesURL, options: .atomic)
    }

    private func scheduleReconcile() {
        reconcileWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.reconcileRoutes()
        }
        reconcileWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    func reconcileRoutes() {
        let devices = CoreAudioHelpers.getOutputDevices()
        let deviceUIDs = Set(devices.map { $0.uid })
        let apps = CoreAudioHelpers.getRoutableApps(savedRoutes: routes)
        let appsByBundle = Dictionary(uniqueKeysWithValues: apps.map { ($0.bundleID, $0) })

        for (bundleID, session) in activeSessions {
            guard let desiredUID = routes[bundleID],
                  deviceUIDs.contains(desiredUID),
                  let appInfo = appsByBundle[bundleID],
                  !appInfo.processObjectIDs.isEmpty else {
                session.stop()
                activeSessions.removeValue(forKey: bundleID)
                continue
            }

            if session.targetDeviceUID != desiredUID || session.processObjectIDs != appInfo.processObjectIDs {
                session.stop()
                activeSessions.removeValue(forKey: bundleID)
            }
        }

        for (bundleID, desiredUID) in routes {
            guard activeSessions[bundleID] == nil,
                  deviceUIDs.contains(desiredUID),
                  let appInfo = appsByBundle[bundleID],
                  !appInfo.processObjectIDs.isEmpty else {
                continue
            }

            let session = AudioRouteSession(
                bundleID: bundleID,
                targetDeviceUID: desiredUID,
                processObjectIDs: appInfo.processObjectIDs,
                volume: getVolume(bundleID: bundleID)
            )
            if session.start() {
                activeSessions[bundleID] = session
            }
        }

        onStateChanged?()
    }

    private func setupListeners() {
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddr,
            DispatchQueue.main
        ) { [weak self] _, _ in
            self?.scheduleReconcile()
        }

        var procsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &procsAddr,
            DispatchQueue.main
        ) { [weak self] _, _ in
            self?.scheduleReconcile()
        }

        var defaultOutAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultOutAddr,
            DispatchQueue.main
        ) { [weak self] _, _ in
            self?.scheduleReconcile()
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleReconcile()
        }
        wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleReconcile()
        }
    }
}
