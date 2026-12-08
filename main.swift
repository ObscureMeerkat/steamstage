// SteamStage: a small menu-bar helper that makes Steam's window behave better with
// Stage Manager and Show Desktop on macOS.
//
// Why it's needed: Steam draws its window from a background-style helper process, so macOS
// doesn't treat the window as part of the Steam app. When you switch to another app (or click
// the desktop, which activates Finder) Steam's window just stays put, and when you pick Steam
// from the Stage Manager strip it joins the stage you are in instead of replacing it.
//
// What this does:
//  * When another regular app comes to the front, it hides Steam using the Accessibility API
//    (minimising its windows only if that fails); when Steam comes forward again it shows it.
//  * "Stage Manager mode" (default; a stand-in window): SteamStage keeps a plain window titled
//    "Steam" that Stage Manager CAN manage. Bringing Steam forward first brings that window forward (so
//    Stage Manager swaps stages normally), then puts Steam's real window on top of it,
//    lined up to the same frame. If anything misbehaves, Steam's window is still restored.
//    The stand-in shows art from your last played game (ArtCard.swift; no permission needed),
//    or, if you turn on "Live preview", snapshots of Steam's window, so the Stage Manager
//    strip shows the real thing. Only that option uses the Screen Recording permission.
//  * Optional "Open and close with Steam": a launch agent opens SteamStage when Steam starts,
//    and SteamStage quits shortly after Steam does.
// It never injects anything into Steam.
//
// The controls live in a popover rather than an NSMenu: while Steam is in front its two
// processes hand activation back and forth many times a second, and every handoff closes a
// normal menu. An application-defined popover ignores activation changes.
import AppKit
import ApplicationServices
import ScreenCaptureKit
import ServiceManagement

let steamUIBundleID = "com.valvesoftware.steam.helper"
let steamMainBundleID = "com.valvesoftware.steam"

/// True for any of Steam's own processes (main app, window helper, and so on). Matching the
/// whole bundle-ID family rather than two exact names survives Valve renaming a helper.
func isSteamID(_ id: String?) -> Bool {
    guard let id = id else { return false }
    return id == steamMainBundleID || id.hasPrefix(steamMainBundleID + ".")
}

func log(_ s: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/SteamStage.log")
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        h.write(data)
        try? h.close()
    } else {
        try? data.write(to: url)
    }
}

/// Big enough to be Steam's real window rather than its sign-in or updater window.
func isMainSized(_ f: CGRect) -> Bool { f.width >= 800 && f.height >= 500 }

// MARK: - Open and close with Steam

let followAgentLabel = "dev.local.steamstage.follow-steam"
let followAgentPlist = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/\(followAgentLabel).plist")
/// Steam writes to this file as it starts (and now and then while it runs).
let steamLogFile = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Steam/logs/bootstrap_log.txt")

func followAgentInstalled() -> Bool { FileManager.default.fileExists(atPath: followAgentPlist.path) }

@discardableResult
func launchctl(_ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

/// A per-user launch agent: when Steam's log changes, run this app with --steam-check.
func installFollowAgent() -> Bool {
    guard let exe = Bundle.main.executablePath else { return false }
    let plist: [String: Any] = [
        "Label": followAgentLabel,
        "ProgramArguments": [exe, "--steam-check"],
        "WatchPaths": [steamLogFile.path],
        "RunAtLoad": true,
        "AssociatedBundleIdentifiers": [Bundle.main.bundleIdentifier ?? "dev.local.steamstage"],
    ]
    do {
        try FileManager.default.createDirectory(at: followAgentPlist.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: followAgentPlist)
    } catch {
        log("follow agent: could not write plist: \(error)")
        return false
    }
    let domain = "gui/\(getuid())"
    launchctl(["bootout", "\(domain)/\(followAgentLabel)"]) // fails harmlessly if not loaded
    usleep(300_000)
    let r = launchctl(["bootstrap", domain, followAgentPlist.path])
    log("follow agent installed; launchctl bootstrap -> \(r)")
    return r == 0
}

func removeFollowAgent() {
    launchctl(["bootout", "gui/\(getuid())/\(followAgentLabel)"])
    try? FileManager.default.removeItem(at: followAgentPlist)
    log("follow agent removed")
}

/// What the launch agent runs (no UI): open SteamStage if Steam has just started. It remembers
/// which Steam it already handled, so quitting SteamStage by hand sticks until Steam next starts.
func runSteamCheck() {
    var steam: NSRunningApplication?
    for _ in 0..<15 {
        sleep(1)
        steam = NSRunningApplication.runningApplications(withBundleIdentifier: steamMainBundleID).first
        if steam != nil { break }
    }
    guard let s = steam else { return }
    let session = "\(s.processIdentifier) \(Int(s.launchDate?.timeIntervalSince1970 ?? 0))"
    let mark = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/SteamStage.steam-session")
    if (try? String(contentsOf: mark, encoding: .utf8)) == session { return }
    try? session.write(to: mark, atomically: true, encoding: .utf8)
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        .filter { $0.processIdentifier != getpid() }
    guard others.isEmpty else { return }
    log("follow agent: Steam started, opening SteamStage")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-g", "-n", Bundle.main.bundlePath]
    try? p.run()
    p.waitUntilExit()
}

// MARK: - Accessibility helpers

func axString(_ el: AXUIElement, _ attr: String) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
    return v as? String
}

func axBool(_ el: AXUIElement, _ attr: String) -> Bool? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
    return (v as? NSNumber)?.boolValue
}

/// A window's frame in Accessibility coordinates (origin top-left of the primary screen).
func axFrame(_ el: AXUIElement) -> CGRect? {
    var pv: CFTypeRef?
    var sv: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success,
          AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success,
          let pvv = pv, let svv = sv else { return nil }
    var p = CGPoint.zero
    var s = CGSize.zero
    guard AXValueGetValue(pvv as! AXValue, .cgPoint, &p),
          AXValueGetValue(svv as! AXValue, .cgSize, &s) else { return nil }
    return CGRect(origin: p, size: s)
}

func setAXFrame(_ el: AXUIElement, _ r: CGRect) {
    var p = r.origin
    var s = r.size
    if let pv = AXValueCreate(.cgPoint, &p) {
        _ = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, pv)
    }
    if let sv = AXValueCreate(.cgSize, &s) {
        _ = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sv)
    }
}

/// Accessibility coordinates (top-left origin) -> AppKit window coordinates (bottom-left origin).
func nsRect(fromAX r: CGRect) -> NSRect {
    let h = NSScreen.screens.first?.frame.height ?? 0
    return NSRect(x: r.origin.x, y: h - r.origin.y - r.size.height, width: r.size.width, height: r.size.height)
}

func axRect(fromNS r: NSRect) -> CGRect {
    let h = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: r.origin.x, y: h - r.origin.y - r.size.height, width: r.size.width, height: r.size.height)
}

/// Buttons in a popover belonging to an inactive app should react to the very first click.
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var statusItem: NSStatusItem!
    let popover = NSPopover()
    var contentView: NSView!
    var outsideClickMonitor: Any?
    var keyMonitor: Any?
    var termSource: DispatchSourceSignal?

    var statusLabel: NSTextField!
    var enabledCheck: FirstMouseButton!
    var proxyCheck: FirstMouseButton!
    var liveCheck: FirstMouseButton!
    var liveNote: NSTextField!
    var followCheck: FirstMouseButton!
    var loginCheck: FirstMouseButton!
    var loginNote: NSTextField!
    var screenNote: NSTextField!
    var screenBtn: FirstMouseButton!

    var enabled = UserDefaults.standard.object(forKey: "enabled") as? Bool ?? true
    /// Stand-in window so Steam is a real Stage Manager citizen (own stage, replaces the current
    /// one, shows in the strip). Costs a Dock icon for SteamStage while Steam is running. Turn it
    /// off for hide-only mode: no Dock icon, but Steam just overlays whatever you are in.
    var proxyMode = UserDefaults.standard.object(forKey: "proxyMode") as? Bool ?? true
    var trusted = false
    var minimisedByUs: [AXUIElement] = []
    var pendingHide: DispatchWorkItem?

    // Stand-in window state
    var proxy: NSWindow?
    var steamRevealed = false
    var revealing = false
    /// Where Steam's window last was. Remembered across restarts of Steam and of SteamStage.
    var lastSteamFrame: CGRect? = {
        guard let str = UserDefaults.standard.string(forKey: "lastFrame") else { return nil }
        let r = NSRectFromString(str)
        return (r.width > 200 && r.height > 150) ? r : nil
    }()
    var iconRepairLogged = false
    var followSteam = followAgentInstalled()
    var steamGoneSince: Date?
    var revealTimes: [Date] = []
    var usrSource: DispatchSourceSignal?

    // What the stand-in shows: art from your last played game, or with live preview on,
    // snapshots of Steam's window (the only thing that needs Screen Recording).
    var livePreview = UserDefaults.standard.bool(forKey: "livePreview")
    var proxyArtView: ArtView?
    var screenOK = false
    var capturing = false
    var lastSnapshot: NSImage?
    var proxyImageView: NSImageView?
    var proxyFallback: NSView?
    var lastCaptureError = ""

    // MARK: lifecycle

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMainMenu()
        buildStatusItem()
        buildPopover()
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(opts)
        steamRevealed = hasVisibleSteamWindow()
        screenOK = CGPreflightScreenCaptureAccess()
        // Live preview is off until ticked. Installs from before the setting existed that had
        // already allowed Screen Recording keep it on.
        if UserDefaults.standard.object(forKey: "livePreview") == nil {
            livePreview = screenOK
            UserDefaults.standard.set(livePreview, forKey: "livePreview")
        }
        if proxyMode && livePreview && !screenOK { _ = CGRequestScreenCaptureAccess() }
        log("started; accessibility trusted=\(trusted); screenRecording=\(screenOK); livePreview=\(livePreview); enabled=\(enabled); standIn=\(proxyMode); steamVisible=\(steamRevealed)")
        refreshUI()

        // `SteamStage --follow-steam` turns on "Open and close with Steam" (from a permanent location).
        if CommandLine.arguments.contains("--follow-steam") && inPermanentLocation {
            enableFollowSteam()
            refreshUI()
        }

        // `SteamStage --enable-login` registers the Start-at-login item (from a permanent location).
        if CommandLine.arguments.contains("--enable-login") {
            if inPermanentLocation {
                do {
                    try SMAppService.mainApp.register()
                    log("login item registered; status \(SMAppService.mainApp.status.rawValue)")
                } catch {
                    log("login item registration failed: \(error)")
                }
                refreshUI()
            } else {
                log("--enable-login ignored: app is not in a permanent location")
            }
        }

        // Quit cleanly (restoring Steam's windows) when asked to terminate, e.g. at logout.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { NSApp.terminate(nil) }
        src.resume()
        termSource = src

        // `kill -USR1 <pid>` writes the current window state to the log (diagnostics).
        signal(SIGUSR1, SIG_IGN)
        let usr = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        usr.setEventHandler { [weak self] in self?.dumpState("signal") }
        usr.resume()
        usrSource = usr

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appActivated(_:)),
                       name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appTerminated(_:)),
                       name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  isSteamID(app.bundleIdentifier) else { return }
            // Steam (re)started, possibly after an update: make sure its icon is still ours.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.ensureSteamIcon() }
        }
        // Check at start-up and once a minute (cheap: two file checks while Steam runs).
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.ensureSteamIcon() }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.ensureSteamIcon()
            self?.updateArtCard()
        }

        // Pick up the permission being granted without needing a relaunch.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let now = AXIsProcessTrusted()
            if now != self.trusted {
                self.trusted = now
                log("accessibility trusted changed to \(now)")
                if now { self.steamRevealed = self.hasVisibleSteamWindow() }
            }
            let scr = CGPreflightScreenCaptureAccess()
            if scr != self.screenOK {
                self.screenOK = scr
                log("screen recording access changed to \(scr)")
            }
            self.adoptOpenSteam()
            self.quitIfSteamClosed()
            if self.popover.isShown { self.refreshUI() }
        }

        // While Steam is showing, keep the stand-in window's frame in step with it.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.syncProxyToSteam()
        }

        // While Steam is in front, keep a fresh snapshot of its window for the stand-in.
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.captureSteamSnapshot()
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        closePopover("terminate")
        // Never leave Steam's windows minimised behind us.
        restoreWindows()
    }

    /// Clicking SteamStage's Dock icon (it has one while the stand-in window exists).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if enabled, trusted, proxyMode, !steamRevealed, !revealing { beginReveal(activateSelf: true) }
        return false
    }

    func buildMainMenu() {
        // A regular app needs a main menu while it is in front (e.g. when the stand-in window is).
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide SteamStage", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit SteamStage", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = main
    }

    // MARK: status item and popover

    func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = statusItem.button else { return }
        if let img = NSImage(systemSymbolName: "gamecontroller", accessibilityDescription: "SteamStage") {
            img.isTemplate = true
            button.image = img
        } else {
            button.title = "S"
        }
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp])
    }

    func makeLabel(_ s: String, bold: Bool = false, secondary: Bool = false, wrap: Bool = false) -> NSTextField {
        let f = wrap ? NSTextField(wrappingLabelWithString: s) : NSTextField(labelWithString: s)
        f.font = bold ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: secondary ? 11 : 13)
        f.textColor = secondary ? .secondaryLabelColor : .labelColor
        if wrap { f.preferredMaxLayoutWidth = 268 }
        return f
    }

    func makeButton(_ title: String, _ action: Selector, checkbox: Bool = false) -> FirstMouseButton {
        let b = FirstMouseButton()
        b.title = title
        b.target = self
        b.action = action
        if checkbox {
            b.setButtonType(.switch)
        } else {
            b.setButtonType(.momentaryPushIn)
            b.bezelStyle = .rounded
        }
        return b
    }

    func buildPopover() {
        let title = makeLabel("SteamStage", bold: true)
        statusLabel = makeLabel("", secondary: true)
        enabledCheck = makeButton("Hide Steam when I switch to another app",
                                  #selector(toggleEnabled), checkbox: true)
        proxyCheck = makeButton("Stage Manager mode (adds a Dock icon)",
                                #selector(toggleProxy), checkbox: true)
        liveCheck = makeButton("Live preview (uses Screen Recording)", #selector(toggleLive), checkbox: true)
        liveNote = makeLabel("", secondary: true, wrap: true)
        followCheck = makeButton("Open and close with Steam", #selector(toggleFollow), checkbox: true)
        loginCheck = makeButton("Start at login", #selector(toggleLogin), checkbox: true)
        loginNote = makeLabel("", secondary: true, wrap: true)
        screenNote = makeLabel("Live preview needs Screen Recording. Allow it, or untick Live preview.",
                               secondary: true, wrap: true)
        screenBtn = makeButton("Screen Recording Settings…", #selector(openScreenRecording))

        let hideBtn = makeButton("Hide Steam now", #selector(hideNow))
        let showBtn = makeButton("Show Steam now", #selector(showNow))
        let row = NSStackView(views: [hideBtn, showBtn])
        row.orientation = .horizontal
        row.spacing = 8

        let axBtn = makeButton("Accessibility Settings…", #selector(openAccessibility))
        let quitBtn = makeButton("Quit SteamStage", #selector(quit))

        let stack = NSStackView(views: [title, statusLabel, enabledCheck, proxyCheck, liveCheck, liveNote,
                                        screenNote, screenBtn, followCheck, loginCheck, loginNote,
                                        row, axBtn, quitBtn])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 296),
        ])
        contentView = content

        let vc = NSViewController()
        vc.view = content
        popover.contentViewController = vc
        // Not .transient: a transient popover closes whenever the active app changes, which is
        // exactly what Steam does constantly. We close it ourselves on an outside click.
        popover.behavior = .applicationDefined
        popover.animates = false
    }

    /// A login item registered from a temporary folder would break when that folder goes away.
    var inPermanentLocation: Bool {
        let p = Bundle.main.bundlePath
        return !(p.contains("/scratch-workspaces/") || p.hasPrefix("/tmp") || p.hasPrefix("/private/tmp"))
    }

    func refreshUI() {
        let steamMainRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: steamMainBundleID).isEmpty
        let steamRunning = steamHelper() != nil
        if !trusted {
            statusLabel.stringValue = "Needs Accessibility access (see below)"
        } else if !enabled {
            statusLabel.stringValue = "Paused"
        } else if steamMainRunning && !steamRunning {
            statusLabel.stringValue = "Steam is open but I can't find its window (it may have changed)"
        } else {
            statusLabel.stringValue = steamRunning ? "Active (Steam is running)" : "Active (Steam not running)"
        }
        enabledCheck.state = enabled ? .on : .off
        proxyCheck.state = proxyMode ? .on : .off

        let status = SMAppService.mainApp.status
        loginCheck.state = (status == .enabled) ? .on : .off
        loginCheck.isEnabled = inPermanentLocation
        followCheck.state = followSteam ? .on : .off
        followCheck.isEnabled = inPermanentLocation
        if !inPermanentLocation {
            loginNote.stringValue = "Move the app to a permanent folder to enable these."
            loginNote.isHidden = false
        } else if followSteam {
            loginNote.stringValue = "Opens when Steam starts and quits shortly after Steam does."
            loginNote.isHidden = false
        } else if status == .requiresApproval {
            loginNote.stringValue = "Approve SteamStage in System Settings, under Login Items."
            loginNote.isHidden = false
        } else {
            loginNote.isHidden = true
        }

        liveCheck.state = livePreview ? .on : .off
        liveCheck.isEnabled = proxyMode
        liveNote.isHidden = !proxyMode
        liveNote.stringValue = livePreview
            ? "Takes pictures of Steam's window only, while Steam is in front. Nothing is saved or sent."
            : "Off: the strip shows art from your last played game. Nothing on screen is captured."

        let needScreen = proxyMode && livePreview && !screenOK
        screenNote.isHidden = !needScreen
        screenBtn.isHidden = !needScreen

        contentView.layoutSubtreeIfNeeded()
        popover.contentSize = contentView.fittingSize
    }

    @objc func togglePopover(_ sender: Any?) {
        if popover.isShown { closePopover("icon click") } else { showPopover() }
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        refreshUI()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        log("popover shown; front app = \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.closePopover("click elsewhere")
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.closePopover("escape")
                return nil
            }
            return event
        }
    }

    func closePopover(_ why: String) {
        guard popover.isShown else { return }
        popover.performClose(nil)
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        log("popover closed (\(why))")
    }

    // MARK: actions

    @objc func toggleEnabled() {
        enabled.toggle()
        UserDefaults.standard.set(enabled, forKey: "enabled")
        if !enabled { restoreWindows(); steamRevealed = true }
        log("enabled=\(enabled)")
        refreshUI()
    }

    @objc func toggleProxy() {
        proxyMode.toggle()
        UserDefaults.standard.set(proxyMode, forKey: "proxyMode")
        if !proxyMode {
            teardownProxy()
            restoreWindows()
            steamRevealed = true
        }
        log("standIn=\(proxyMode)")
        refreshUI()
    }

    @objc func toggleLive() {
        livePreview.toggle()
        UserDefaults.standard.set(livePreview, forKey: "livePreview")
        if livePreview {
            if !screenOK { _ = CGRequestScreenCaptureAccess() }
        } else {
            // Drop the picture we have at once.
            lastSnapshot = nil
            proxyImageView?.image = nil
        }
        updateArtCard()
        log("livePreview=\(livePreview)")
        refreshUI()
    }

    func enableFollowSteam() {
        guard installFollowAgent() else { return }
        followSteam = true
        steamGoneSince = nil
        if SMAppService.mainApp.status == .enabled {
            do {
                try SMAppService.mainApp.unregister()
                log("start-at-login item removed (replaced by opening with Steam)")
            } catch {
                log("could not remove the start-at-login item: \(error)")
            }
        }
    }

    @objc func toggleFollow() {
        if followSteam {
            removeFollowAgent()
            followSteam = false
        } else {
            enableFollowSteam()
        }
        refreshUI()
    }

    /// In "open and close with Steam" mode, quit once Steam has been gone for a while (it briefly
    /// disappears when it restarts itself, for example to update).
    func quitIfSteamClosed() {
        guard followSteam else { return }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: steamMainBundleID).isEmpty
            || steamHelper() != nil
        if running {
            steamGoneSince = nil
            return
        }
        guard let since = steamGoneSince else {
            steamGoneSince = Date()
            return
        }
        if Date().timeIntervalSince(since) >= 20 && !popover.isShown {
            log("Steam is closed; quitting")
            NSApp.terminate(nil)
        }
    }

    /// SteamStage may start after Steam, with Steam's window already in front and no activation
    /// event to react to: give it its stand-in now.
    func adoptOpenSteam() {
        guard proxyMode, enabled, trusted, proxy == nil, !revealing,
              isSteamID(NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
              let main = mainSteamWindow(), axBool(main, kAXMinimizedAttribute as String) != true,
              let f = axFrame(main), isMainSized(f) else { return }
        lastSteamFrame = f
        beginReveal(activateSelf: true)
    }

    @objc func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                // The two ways of starting up are alternatives.
                if followSteam { removeFollowAgent(); followSteam = false }
            }
            log("login item status now \(service.status.rawValue)")
        } catch {
            log("login item change failed: \(error)")
        }
        refreshUI()
    }

    @objc func hideNow() { hideSteam() }

    /// Emergency "bring Steam back right now": no stage swap, just un-minimise.
    @objc func showNow() {
        restoreWindows()
        steamRevealed = true
    }

    @objc func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func quit() { NSApp.terminate(nil) }

    // MARK: behaviour

    @objc func appActivated(_ note: Notification) {
        guard enabled, trusted else { return }
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let bid = app.bundleIdentifier ?? ""
        let isSteam = isSteamID(bid)
        let isUs = (bid == Bundle.main.bundleIdentifier)

        if isSteam {
            pendingHide?.cancel()
            if proxyMode {
                if !steamRevealed && !revealing { beginReveal(activateSelf: true) }
            } else {
                restoreWindows()
            }
            return
        }
        if isUs {
            // Stage Manager may have just brought our stand-in window forward (a click on its
            // thumbnail in the strip): show Steam on top of it. Clicking the status icon or the
            // popover must not do this, so only react if the stand-in window is the key window.
            guard proxyMode else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self = self, let p = self.proxy, p.isKeyWindow,
                      !self.steamRevealed, !self.revealing else { return }
                self.beginReveal(activateSelf: false)
            }
            return
        }
        // Ignore system UI like Spotlight, the Dock and the login window: only normal apps count.
        guard app.activationPolicy == .regular else { return }

        pendingHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
            if isSteamID(front) { return }
            self.hideSteam()
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @objc func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == steamMainBundleID else { return }
        log("Steam quit; removing stand-in window")
        minimisedByUs.removeAll()
        steamRevealed = false
        lastSnapshot = nil
        teardownProxy()
    }

    // MARK: stand-in window

    func defaultFrame() -> NSRect {
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w: CGFloat = 1100, h: CGFloat = 720
        return NSRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)
    }

    func makeProxyContent() -> NSView {
        let root = NSView()
        // Plain card, for when there is no game art and no snapshot.
        let fb = NSView()
        fb.wantsLayer = true
        fb.layer?.backgroundColor = NSColor(calibratedRed: 0.09, green: 0.14, blue: 0.22, alpha: 1).cgColor
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 160).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 160).isActive = true
        let label = NSTextField(labelWithString: "Steam")
        label.font = .systemFont(ofSize: 30, weight: .semibold)
        label.textColor = .white
        let stack = NSStackView(views: [icon, label])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        fb.addSubview(stack)
        stack.centerXAnchor.constraint(equalTo: fb.centerXAnchor).isActive = true
        stack.centerYAnchor.constraint(equalTo: fb.centerYAnchor).isActive = true

        let art = ArtView(frame: .zero)

        let iv = NSImageView()
        iv.imageScaling = .scaleAxesIndependently
        iv.imageAlignment = .alignCenter
        iv.image = lastSnapshot

        for v in [fb, art, iv] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                v.topAnchor.constraint(equalTo: root.topAnchor),
                v.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            ])
        }
        proxyImageView = iv
        proxyArtView = art
        proxyFallback = fb
        updateArtCard()
        return root
    }

    /// Keep the card under the snapshot showing whatever you played last.
    func updateArtCard() {
        guard let view = proxyArtView else { return }
        let art = lastPlayedArt()
        if art != view.art {
            view.show(art)
            log(art.map { "art card: showing game \($0.appID)" } ?? "art card: no game art found")
        }
        view.isHidden = (view.art == nil || lastSnapshot != nil)
        proxyFallback?.isHidden = (lastSnapshot != nil)
    }

    /// Paint the latest snapshot of Steam's window onto the stand-in.
    func applySnapshot(_ img: NSImage) {
        lastSnapshot = img
        proxyImageView?.image = img
        proxyArtView?.isHidden = true
        proxyFallback?.isHidden = true
    }

    /// Grab Steam's real window (only while Steam is in front and showing) so the Stage Manager
    /// strip, which draws the stand-in, shows Steam's actual window instead of a placeholder.
    func captureSteamSnapshot() {
        guard #available(macOS 14.0, *) else { return }
        guard proxyMode, livePreview, enabled, trusted, screenOK, steamRevealed, !revealing, !capturing,
              proxy != nil else { return }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        guard isSteamID(front) else { return }
        capturing = true
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer { self.capturing = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                let candidates = content.windows.filter {
                    isSteamID($0.owningApplication?.bundleIdentifier) && $0.windowLayer == 0
                        && $0.frame.width > 300 && $0.frame.height > 200
                }
                guard let w = candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
                else { return }
                let filter = SCContentFilter(desktopIndependentWindow: w)
                let cfg = SCStreamConfiguration()
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                cfg.width = Int(w.frame.width * scale)
                cfg.height = Int(w.frame.height * scale)
                cfg.showsCursor = false
                cfg.ignoreShadowsSingleWindow = true
                let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                guard self.livePreview else { return } // unticked while this was in flight
                let first = (self.lastSnapshot == nil)
                self.applySnapshot(NSImage(cgImage: img, size: w.frame.size))
                if first { log("first Steam snapshot captured (\(img.width)x\(img.height))") }
                self.lastCaptureError = ""
            } catch {
                let msg = "\(error)"
                if msg != self.lastCaptureError {
                    self.lastCaptureError = msg
                    log("snapshot failed: \(msg)")
                }
            }
        }
    }

    func ensureProxy() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if proxy == nil {
            let w = NSWindow(contentRect: defaultFrame(),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Steam"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                w.standardWindowButton(b)?.isHidden = true
            }
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = makeProxyContent()
            proxy = w
            log("created stand-in window")
        }
        updateArtCard()
        if lastSteamFrame == nil, let main = mainSteamWindow(), let f = axFrame(main), isMainSized(f) {
            lastSteamFrame = f
        }
        if let f = lastSteamFrame, let p = proxy {
            p.setFrame(nsRect(fromAX: f), display: false)
        }
    }

    func teardownProxy() {
        proxy?.orderOut(nil)
        proxy = nil
        proxyImageView = nil
        proxyArtView = nil
        proxyFallback = nil
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Closing the stand-in window just hides it; it comes back at the next reveal.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func activateSelf() {
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if !NSApp.isActive {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, err in
                    if let err = err { log("openApplication fallback failed: \(err)") }
                }
                log("direct activation was refused; used openApplication instead")
            }
        }
    }

    /// Bring the stand-in window forward (Stage Manager swaps stages), then put Steam on top.
    func beginReveal(activateSelf doActivate: Bool) {
        if proxy == nil {
            // Steam's main window isn't up yet (starting, sign-in, updating): no stand-in behind it.
            guard let main = mainSteamWindow(), let f = axFrame(main), isMainSized(f) else {
                restoreWindows()
                return
            }
            lastSteamFrame = f
        }
        // Safety net: if this keeps firing, something is fighting us. Give up and go back to
        // the plain behaviour rather than keep pulling focus.
        let now = Date()
        revealTimes = revealTimes.filter { now.timeIntervalSince($0) < 8 } + [now]
        if revealTimes.count > 4 {
            log("too many reveals in a short time; turning the stand-in window off")
            proxyMode = false
            UserDefaults.standard.set(false, forKey: "proxyMode")
            teardownProxy()
            restoreWindows()
            steamRevealed = true
            revealing = false
            refreshUI()
            return
        }

        revealing = true
        ensureProxy()
        if doActivate {
            activateSelf()
            proxy?.makeKeyAndOrderFront(nil)
        }
        log("reveal started (activateSelf=\(doActivate)); proxy frame=\(proxy?.frame ?? .zero)")

        // Give Stage Manager half a second to swap stages, then bring Steam's own window back
        // (unhide / un-minimise), and a moment later line it up over the stand-in and raise it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { return }
            self.restoreWindows()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self = self else { return }
                if let p = self.proxy, let main = self.mainSteamWindow() {
                    if let f = axFrame(main), isMainSized(f) { setAXFrame(main, axRect(fromNS: p.frame)) }
                    _ = AXUIElementPerformAction(main, kAXRaiseAction as CFString)
                }
                self.steamRevealed = true
                self.revealing = false
                self.steamHelper()?.activate(options: [])
                log("reveal finished; front app = \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.dumpState("after reveal")
                }
            }
        }
    }

    // MARK: Steam Helper icon

    /// Steam Helper's custom icon is a Finder-style marker inside Steam's own bundle, which
    /// Steam's updater can replace. Is it there: an "Icon\r" file plus the custom-icon flag?
    func helperIconApplied(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("Icon\r").path) else { return false }
        var buf = [UInt8](repeating: 0, count: 32)
        let n = getxattr(url.path, "com.apple.FinderInfo", &buf, 32, 0, 0)
        guard n >= 10 else { return false }
        return ((UInt16(buf[8]) << 8) | UInt16(buf[9])) & 0x0400 != 0
    }

    func steamIconSource() -> NSImage? {
        var dirs = [URL(fileURLWithPath: "/Applications/Steam.app")]
        if let m = NSRunningApplication.runningApplications(withBundleIdentifier: steamMainBundleID).first?.bundleURL {
            dirs.append(m)
        }
        for d in dirs {
            if let img = NSImage(contentsOf: d.appendingPathComponent("Contents/Resources/Steam.icns")) { return img }
        }
        return nil
    }

    /// Put the Steam icon back on Steam Helper if an update wiped it.
    func ensureSteamIcon() {
        guard let helperURL = steamHelper()?.bundleURL, !helperIconApplied(helperURL) else { return }
        guard let img = steamIconSource() else {
            if !iconRepairLogged { log("Steam icon: no source image found"); iconRepairLogged = true }
            return
        }
        let ok = NSWorkspace.shared.setIcon(img, forFile: helperURL.path, options: [])
        if ok {
            log("Steam icon: reapplied to \(helperURL.lastPathComponent)")
            iconRepairLogged = false
        } else if !iconRepairLogged {
            log("Steam icon: could not reapply (macOS may be blocking changes to Steam; check App Management in Privacy & Security)")
            iconRepairLogged = true
        }
    }

    /// Steam's window-drawing process: the known helper, or failing that any background-style
    /// app in Steam's bundle family that has windows (in case Valve renames or reshuffles it).
    func steamHelper() -> NSRunningApplication? {
        if let h = NSRunningApplication.runningApplications(withBundleIdentifier: steamUIBundleID).first { return h }
        return NSWorkspace.shared.runningApplications.first { app in
            guard isSteamID(app.bundleIdentifier), app.bundleIdentifier != steamMainBundleID,
                  app.activationPolicy == .accessory else { return false }
            let el = AXUIElementCreateApplication(app.processIdentifier)
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &v) == .success
                && !((v as? [AXUIElement]) ?? []).isEmpty
        }
    }

    /// Writes what Steam's windows and our stand-in window look like right now to the log.
    func dumpState(_ why: String) {
        var lines = ["state [\(why)] front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") revealed=\(steamRevealed) revealing=\(revealing)"]
        if let h = steamHelper() { lines.append("  Steam Helper hidden(AX)=\(steamAppHidden()) active=\(h.isActive)") }
        for w in steamWindows() {
            let f = axFrame(w).map { "\(Int($0.origin.x)),\(Int($0.origin.y)) \(Int($0.size.width))x\(Int($0.size.height))" } ?? "?"
            let mini = axBool(w, kAXMinimizedAttribute as String).map { String($0) } ?? "?"
            lines.append("  window '\(axString(w, kAXTitleAttribute as String) ?? "")' subrole=\(axString(w, kAXSubroleAttribute as String) ?? "?") minimised=\(mini) frame=\(f)")
        }
        if let p = proxy {
            lines.append("  stand-in visible=\(p.isVisible) key=\(p.isKeyWindow) minimised=\(p.isMiniaturized)")
        } else {
            lines.append("  stand-in: none")
        }
        log(lines.joined(separator: "\n"))
    }

    func syncProxyToSteam() {
        guard proxyMode, steamRevealed, !revealing, let p = proxy, p.isVisible,
              let main = mainSteamWindow(), axBool(main, kAXMinimizedAttribute as String) != true,
              let f = axFrame(main), isMainSized(f) else { return }
        lastSteamFrame = f
        let t = nsRect(fromAX: f)
        if abs(t.origin.x - p.frame.origin.x) > 2 || abs(t.origin.y - p.frame.origin.y) > 2
            || abs(t.size.width - p.frame.size.width) > 2 || abs(t.size.height - p.frame.size.height) > 2 {
            p.setFrame(t, display: false)
        }
    }

    // MARK: Steam windows

    func steamWindows() -> [AXUIElement] {
        var out: [AXUIElement] = []
        for app in NSWorkspace.shared.runningApplications where isSteamID(app.bundleIdentifier) {
            let el = AXUIElementCreateApplication(app.processIdentifier)
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &v) == .success,
               let arr = v as? [AXUIElement] {
                out += arr
            }
        }
        return out
    }

    func standardSteamWindows() -> [AXUIElement] {
        steamWindows().filter { axString($0, kAXSubroleAttribute as String) == kAXStandardWindowSubrole as String }
    }

    /// Steam's normal windows; if Steam ever stops reporting the standard subrole, any reasonably
    /// large window instead.
    func mainCandidateWindows() -> [AXUIElement] {
        let std = standardSteamWindows()
        if !std.isEmpty { return std }
        return steamWindows().filter {
            guard let f = axFrame($0) else { return false }
            return f.size.width > 300 && f.size.height > 200
        }
    }

    /// Steam's biggest window: the main one.
    func mainSteamWindow() -> AXUIElement? {
        func area(_ w: AXUIElement) -> CGFloat {
            guard let f = axFrame(w) else { return 0 }
            return f.size.width * f.size.height
        }
        return mainCandidateWindows().max(by: { area($0) < area($1) })
    }

    func hasVisibleSteamWindow() -> Bool {
        if steamAppHidden() { return false }
        return mainCandidateWindows().contains { axBool($0, kAXMinimizedAttribute as String) == false }
    }

    func hideSteam() {
        guard trusted else { return }
        // Remember where the main window is, so the stand-in window and the next reveal match it.
        if let main = mainSteamWindow(), axBool(main, kAXMinimizedAttribute as String) != true,
           let f = axFrame(main), isMainSized(f) {
            lastSteamFrame = f
            UserDefaults.standard.set(NSStringFromRect(f), forKey: "lastFrame")
        }
        steamRevealed = false
        updateArtCard()

        // Hide Steam's app outright (like Cmd+H). A merely minimised window still shows up as a
        // Steam entry in the Stage Manager strip; a hidden app does not show up there at all.
        // (With the stand-in window on, that leaves only the stand-in in the strip.)
        // NSRunningApplication.hide() is refused for Steam Helper (it is a background-style app),
        // but the Accessibility "hidden" attribute on the app works.
        if steamHelper() != nil {
            if steamAppHidden() { return }
            if setSteamAppHidden(true) {
                log("hide: Steam Helper hidden")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.dumpState("after hide") }
            } else {
                log("hide: could not hide Steam Helper; minimising its windows instead")
                minimiseSteamWindows()
            }
            return
        }
        minimiseSteamWindows()
    }

    /// Steam Helper's application element, for the Accessibility hidden attribute.
    func steamAppElement() -> AXUIElement? {
        guard let h = steamHelper() else { return nil }
        return AXUIElementCreateApplication(h.processIdentifier)
    }

    /// NSRunningApplication.isHidden does not reflect this app, so ask Accessibility.
    func steamAppHidden() -> Bool {
        guard let el = steamAppElement() else { return false }
        return axBool(el, kAXHiddenAttribute as String) ?? false
    }

    @discardableResult
    func setSteamAppHidden(_ hidden: Bool) -> Bool {
        guard let el = steamAppElement() else { return false }
        let v: CFBoolean = hidden ? kCFBooleanTrue : kCFBooleanFalse
        return AXUIElementSetAttributeValue(el, kAXHiddenAttribute as CFString, v) == .success
    }

    func minimiseSteamWindows() {
        // Forget windows that were restored by hand (e.g. from the Dock) or have closed,
        // so the list never holds stale or duplicate entries.
        minimisedByUs.removeAll { axBool($0, kAXMinimizedAttribute as String) != true }
        let wins = steamWindows()
        var done = 0
        var skipped: [String] = []
        for w in wins {
            let sub = axString(w, kAXSubroleAttribute as String) ?? "?"
            guard sub == kAXStandardWindowSubrole as String else { skipped.append(sub); continue }
            if axBool(w, kAXMinimizedAttribute as String) == true { continue }
            let r = AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            if r == .success {
                if !minimisedByUs.contains(where: { CFEqual($0, w) }) { minimisedByUs.append(w) }
                done += 1
            } else {
                log("minimise failed (code \(r.rawValue)) for window '\(axString(w, kAXTitleAttribute as String) ?? "")'")
            }
        }
        steamRevealed = false
        if done > 0 || !skipped.isEmpty {
            log("hide: minimised \(done) of \(wins.count) Steam window(s); skipped subroles: \(skipped)")
        }
    }

    func restoreWindows() {
        if steamAppHidden() {
            setSteamAppHidden(false)
            log("restored: unhid Steam Helper")
        }
        guard !minimisedByUs.isEmpty else { return }
        for w in minimisedByUs {
            _ = AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        log("restored \(minimisedByUs.count) Steam window(s)")
        minimisedByUs.removeAll()
    }
}

// Run by the launch agent: just check for Steam, with no UI.
if CommandLine.arguments.contains("--steam-check") {
    runSteamCheck()
    exit(0)
}

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
