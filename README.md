# AppAudioRouter

A lightweight, native macOS menu bar utility for routing individual applications to different audio output devices simultaneously.

Unlike traditional solutions that require installing third-party virtual audio drivers or kernel extensions, AppAudioRouter uses Apple's native **CoreAudio Process Tap API** (`AudioHardwareCreateProcessTap`) and private Aggregate Devices introduced in macOS 14.2+.

## Features

- **Per-App Output Routing:** Send Apple Music to wired headphones, Safari to Bluetooth headphones, and system sounds to built-in speakers at the same time.
- **Per-App Volume Control:** Independent, real-time volume sliders for each routed application directly in the menu bar, with a perceptual volume curve.
- **Zero Virtual Drivers:** Built purely on CoreAudio (`CATapDescription` + private `AggregateDevice`). Leaves no virtual devices cluttering Sound Settings.
- **Helper Process Grouping:** Automatically maps helper audio processes (such as `Safari Graphics and Media` / `WebKit.GPU`) back to their parent application.
- **Persistent Routes & Hot-Plug Support:** Saves your per-app routes and volume levels in `~/Library/Application Support/AppAudioRouter/`. Automatically activates routes when target devices connect or apps launch, and safely falls back when devices disconnect.
- **Low Overhead:** Event-driven CoreAudio listeners (0.0% CPU when idle, direct buffer copy in the real-time audio callback when active).

## Requirements

- macOS 14.2 (Sonoma) or later
- Swift Command Line Tools (`xcode-select --install`) to build from source

## Build & Install

```bash
git clone https://github.com/mpluto-o/AppAudioRouter.git
cd AppAudioRouter
./build.sh
```

The build script compiles the Swift sources, generates/embeds `AppIcon.icns`, packages `AppAudioRouter.app`, ad-hoc signs the bundle, and installs it to `/Applications/AppAudioRouter.app`.

To launch it:

```bash
open -a AppAudioRouter
```

## Permissions

On first use of a custom route, macOS will prompt for **System Audio Recording** permission (`NSAudioCaptureUsageDescription`). This is required by macOS for any application that captures and redirects another process's audio stream. When at least one route is active, macOS displays the purple audio-capture indicator dot in the menu bar.

AppAudioRouter operates entirely locally with no network access and does not record or store audio data.

## Architecture

- `Sources/CoreAudioHelpers.swift` — Enumerates output devices, CoreAudio process objects, and maps WebKit/helper processes to parent GUI applications.
- `Sources/AudioRouteSession.swift` — Manages a single app's `CATapDescription` (`mutedWhenTapped`), private Aggregate Device (`kAudioSubTapDriftCompensationKey`), and real-time `AudioDeviceIOProcID` with lock-free per-app gain scaling.
- `Sources/AudioRouterManager.swift` — Persists routes/volumes and reconciles active sessions on CoreAudio hardware, process, and workspace events.
- `Sources/main.swift` — Menu bar UI (`NSStatusBar`, dynamic app/device submenus, inline `NSSlider` volume controls, and Launch at Login toggle).

## License

MIT
