import AppKit
import CoreAudio
import Foundation

final class VolumeSliderMenuView: NSView {
    private let bundleID: String
    private let slider: NSSlider
    private let percentLabel: NSTextField
    private let iconView: NSImageView
    private let manager = AudioRouterManager.shared

    init(bundleID: String, initialVolume: Float) {
        self.bundleID = bundleID
        self.slider = NSSlider(value: Double(initialVolume), minValue: 0.0, maxValue: 1.0, target: nil, action: nil)
        self.percentLabel = NSTextField(labelWithString: "\(Int(round(initialVolume * 100)))%")
        self.iconView = NSImageView()
        super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 28))

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        updateSpeakerIcon(for: initialVolume)

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(sliderChanged(_:))

        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        percentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        percentLabel.textColor = .secondaryLabelColor
        percentLabel.alignment = .right

        addSubview(iconView)
        addSubview(slider)
        addSubview(percentLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            slider.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            slider.centerYAnchor.constraint(equalTo: centerYAnchor),

            percentLabel.leadingAnchor.constraint(equalTo: slider.trailingAnchor, constant: 8),
            percentLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            percentLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            percentLabel.widthAnchor.constraint(equalToConstant: 36)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateSpeakerIcon(for volume: Float) {
        let name: String
        if volume <= 0.001 {
            name = "speaker.slash.fill"
        } else if volume < 0.35 {
            name = "speaker.wave.1.fill"
        } else if volume < 0.7 {
            name = "speaker.wave.2.fill"
        } else {
            name = "speaker.wave.3.fill"
        }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Volume")
        img?.isTemplate = true
        iconView.image = img
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        let val = Float(sender.doubleValue)
        let isMouseUp = NSApp.currentEvent?.type == .leftMouseUp
        manager.setVolume(bundleID: bundleID, volume: val, persist: isMouseUp)
        percentLabel.stringValue = "\(Int(round(val * 100)))%"
        updateSpeakerIcon(for: val)
    }
}

final class MenuBarController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let manager = AudioRouterManager.shared

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.user.app-audio-router.plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon()

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        manager.onStateChanged = { [weak self] in
            self?.updateStatusIcon()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        manager.stopAllSessions()
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let activeCount = manager.activeSessionCount()
        let symbolName = activeCount > 0 ? "headphones.circle.fill" : "headphones"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "AppAudioRouter")
        image?.isTemplate = true
        button.image = image
        button.title = activeCount > 0 ? " \(activeCount)" : ""
        button.toolTip = activeCount > 0
            ? "AppAudioRouter (\(activeCount) active route\(activeCount == 1 ? "" : "s"))"
            : "AppAudioRouter (No custom routes)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let activeCount = manager.activeSessionCount()
        let savedCount = manager.routes.count
        let headerTitle: String
        if activeCount > 0 {
            headerTitle = "AppAudioRouter — \(activeCount) active route\(activeCount == 1 ? "" : "s")"
        } else if savedCount > 0 {
            headerTitle = "AppAudioRouter — \(savedCount) saved (waiting for app/device)"
        } else {
            headerTitle = "AppAudioRouter — Select an app to route"
        }

        let headerItem = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let devices = CoreAudioHelpers.getOutputDevices()
        let devicesByUID = Dictionary(uniqueKeysWithValues: devices.map { ($0.uid, $0) })
        let apps = CoreAudioHelpers.getRoutableApps(savedRoutes: manager.routes)

        if apps.isEmpty {
            let emptyItem = NSMenuItem(title: "No running apps found", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for app in apps {
                let routedUID = manager.routes[app.bundleID]
                let targetName = routedUID.flatMap { devicesByUID[$0]?.name }
                    ?? (routedUID != nil ? "Disconnected Device" : nil)

                var title = app.name
                if app.isPlayingAudio {
                    title = "🔊 \(title)"
                }
                if let target = targetName {
                    title += "  →  \(target)"
                }

                let appItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                if let icon = app.icon {
                    let resized = NSImage(size: NSSize(width: 18, height: 18))
                    resized.lockFocus()
                    icon.draw(
                        in: NSRect(x: 0, y: 0, width: 18, height: 18),
                        from: NSRect(origin: .zero, size: icon.size),
                        operation: .copy,
                        fraction: 1.0
                    )
                    resized.unlockFocus()
                    appItem.image = resized
                }

                let submenu = NSMenu()
                let defaultItem = NSMenuItem(
                    title: "System Default",
                    action: #selector(selectRoute(_:)),
                    keyEquivalent: ""
                )
                defaultItem.target = self
                defaultItem.representedObject = RouteSelection(bundleID: app.bundleID, deviceUID: nil)
                defaultItem.state = routedUID == nil ? .on : .off
                submenu.addItem(defaultItem)
                submenu.addItem(.separator())

                for dev in devices {
                    let devTitle = dev.isDefault ? "\(dev.name) (Default)" : dev.name
                    let devItem = NSMenuItem(
                        title: devTitle,
                        action: #selector(selectRoute(_:)),
                        keyEquivalent: ""
                    )
                    devItem.target = self
                    devItem.representedObject = RouteSelection(bundleID: app.bundleID, deviceUID: dev.uid)
                    devItem.state = routedUID == dev.uid ? .on : .off
                    submenu.addItem(devItem)
                }

                if let rUID = routedUID, devicesByUID[rUID] == nil {
                    submenu.addItem(.separator())
                    let missingItem = NSMenuItem(
                        title: "Saved Device (Currently Disconnected)",
                        action: nil,
                        keyEquivalent: ""
                    )
                    missingItem.isEnabled = false
                    missingItem.state = .on
                    submenu.addItem(missingItem)
                }

                appItem.submenu = submenu
                menu.addItem(appItem)

                // Show inline volume slider right below any routed app for quick access
                if routedUID != nil {
                    let sliderItem = NSMenuItem()
                    sliderItem.view = VolumeSliderMenuView(
                        bundleID: app.bundleID,
                        initialVolume: manager.getVolume(bundleID: app.bundleID)
                    )
                    menu.addItem(sliderItem)
                }
            }
        }

        menu.addItem(.separator())

        let clearItem = NSMenuItem(
            title: "Clear All Routes",
            action: #selector(clearAllRoutes),
            keyEquivalent: ""
        )
        clearItem.target = self
        clearItem.isEnabled = !manager.routes.isEmpty
        menu.addItem(clearItem)

        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = FileManager.default.fileExists(atPath: launchAgentURL.path) ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit AppAudioRouter",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func selectRoute(_ sender: NSMenuItem) {
        guard let sel = sender.representedObject as? RouteSelection else { return }
        manager.setRoute(bundleID: sel.bundleID, targetDeviceUID: sel.deviceUID)
    }

    @objc private func clearAllRoutes() {
        manager.clearAllRoutes()
    }

    @objc private func toggleLaunchAtLogin() {
        let fm = FileManager.default
        if fm.fileExists(atPath: launchAgentURL.path) {
            try? fm.removeItem(at: launchAgentURL)
        } else {
            let exePath = Bundle.main.executablePath ?? "/Applications/AppAudioRouter.app/Contents/MacOS/AppAudioRouter"
            let plist: [String: Any] = [
                "Label": "com.user.app-audio-router",
                "ProgramArguments": [exePath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: launchAgentURL)
            }
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

private final class RouteSelection: NSObject {
    let bundleID: String
    let deviceUID: String?

    init(bundleID: String, deviceUID: String?) {
        self.bundleID = bundleID
        self.deviceUID = deviceUID
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MenuBarController()
app.delegate = delegate
app.run()
