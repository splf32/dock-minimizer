import Cocoa
import ApplicationServices
import ServiceManagement

// Log to /tmp/dockminimizer.log for debugging.
// All I/O is dispatched to a serial queue so it never blocks the caller —
// especially critical when called from the event-tap thread.
private let logQueue = DispatchQueue(label: "com.dockminimizer.log")
private let logFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    return f
}()

func log(_ msg: String) {
    let ts = logFormatter.string(from: Date())
    let entry = "[\(ts)] \(msg)\n"
    print(entry, terminator: "")
    logQueue.async {
        if let h = FileHandle(forWritingAtPath: "/tmp/dockminimizer.log") {
            h.seekToEndOfFile()
            h.write(entry.data(using: .utf8)!)
        } else {
            try? entry.data(using: .utf8)?.write(to: URL(fileURLWithPath: "/tmp/dockminimizer.log"))
        }
    }
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var eventTap: CFMachPort?
    private var accessibilityPollTimer: Timer?

    // Cached dock rect — refreshed on main thread periodically
    private var dockRect: CGRect = .zero

    // Track consecutive tap disable count to avoid fight with macOS
    private var tapDisableCount = 0

    // Track when each PID was last minimized (prevents re-trigger during animation)
    private var lastMinimizeTime: [pid_t: Date] = [:]
    private let minimizeTimeLock = NSLock()

    /// Check if a PID is still within its animation/cooldown window.
    private func isInCooldown(pid: pid_t) -> Bool {
        minimizeTimeLock.lock()
        defer { minimizeTimeLock.unlock() }
        guard let t = lastMinimizeTime[pid] else { return false }
        return Date().timeIntervalSince(t) < 1.0
    }

    private func markMinimized(pid: pid_t) {
        minimizeTimeLock.lock()
        lastMinimizeTime[pid] = Date()
        minimizeTimeLock.unlock()
    }

    func applicationDidFinishLaunching(_: Notification) {
        log("=== DockMinimizer starting ===")
        log("AXIsProcessTrusted: \(AXIsProcessTrusted())")
        if let s = NSScreen.screens.first {
            log("Screen frame: \(NSStringFromRect(s.frame))")
            log("Screen visibleFrame: \(NSStringFromRect(s.visibleFrame))")
        }

        // Register for auto-launch on login
        do {
            try SMAppService.mainApp.register()
            log("Registered as login item")
        } catch {
            log("Failed to register login item: \(error.localizedDescription)")
        }

        refreshDockRect()
        setupMenuBar()
        requestAndStart()
        startMaintenanceTimers()
    }
}

// MARK: - Maintenance Timers

extension AppDelegate {
    /// Periodic lightweight tasks on the main thread:
    ///   1. Refresh dock bounds (in case user moves/resizes the dock)
    ///   2. Health-check the event tap and re-enable if macOS disabled it
    private func startMaintenanceTimers() {
        Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refreshDockRect()
            self?.checkTapHealth()
        }
    }

    private func refreshDockRect() {
        dockRect = computeDockRect()
    }

    /// macOS disables event taps whose callback is unresponsive.
    /// Re-enable with backoff — if macOS disables us repeatedly,
    /// there is a real problem and we should not keep fighting.
    private func checkTapHealth() {
        guard let tap = eventTap else { return }
        if !CGEvent.tapIsEnabled(tap: tap) {
            tapDisableCount += 1
            log("⚠️ Event tap disabled by system (count: \(tapDisableCount))")
            guard tapDisableCount <= 3 else {
                log("⛔ Tap disabled \(tapDisableCount) times — not re-enabling. Restart the app.")
                refreshStatusIcon()
                return
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            let nowEnabled = CGEvent.tapIsEnabled(tap: tap)
            log("Tap re-enabled: \(nowEnabled)")
            refreshStatusIcon()
        } else {
            tapDisableCount = 0  // reset on healthy check
        }
    }
}

// MARK: - Menu Bar

extension AppDelegate {
    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        refreshStatusIcon()

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "About", action: #selector(showAbout), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func refreshStatusIcon() {
        DispatchQueue.main.async {
            let running = self.eventTap != nil
            self.statusItem.button?.title = running ? "⬇️" : "❌"
            self.statusItem.button?.toolTip = running
                ? "Dock Minimizer — active"
                : "Dock Minimizer — check /tmp/dockminimizer.log"
        }
    }

    @objc private func showAbout() {
        let a = NSAlert()
        a.messageText = "Dock Minimizer"
        a.informativeText = "Click a running app's dock icon to minimize it.\n\nDebug: /tmp/dockminimizer.log"
        a.runModal()
    }
}

// MARK: - Permission & Start

extension AppDelegate {
    private func requestAndStart() {
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeRetainedValue(): true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
            log("Accessibility permission needed — prompt shown. Polling every 3s until granted.")
            showAccessibilityAlert()
            refreshStatusIcon()
            startAccessibilityPolling()
            return
        }

        startEventTap()

        if eventTap == nil {
            log("Event tap creation failed — check Input Monitoring permission.")
            refreshStatusIcon()
        }
    }

    private func showAccessibilityAlert() {
        DispatchQueue.main.async {
            let a = NSAlert()
            a.messageText = "Accessibility Permission Required"
            a.informativeText = """
DockMinimizer needs Accessibility permission to work.

The system prompt should have appeared — please grant permission.
The app will auto-activate once permission is granted.

Debug: /tmp/dockminimizer.log
"""
            a.alertStyle = .critical
            a.runModal()
        }
    }

    private func startAccessibilityPolling() {
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.checkAccessibility()
        }
        log("Accessibility polling started (every 3s)")
    }

    private func checkAccessibility() {
        guard eventTap == nil else {
            // Already running — stop polling
            accessibilityPollTimer?.invalidate()
            accessibilityPollTimer = nil
            log("Accessibility polling stopped (event tap already running)")
            return
        }

        if AXIsProcessTrusted() {
            log("Accessibility permission granted — auto-starting")
            accessibilityPollTimer?.invalidate()
            accessibilityPollTimer = nil
            startEventTap()
            if eventTap != nil {
                log("Event tap started successfully after accessibility grant")
            }
        }
    }
}

// MARK: - Event Tap

extension AppDelegate {
    private func startEventTap() {
        log("Creating event tap...")

        let eventMask = (1 << CGEventType.leftMouseDown.rawValue)

        // IMPORTANT: The callback runs on the event-tap thread.
        // It must be FAST and must NOT touch AppKit/NSScreen/AX API.
        // We only check the dock rect (cached, value-type) and
        // dispatch work to the main thread.
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard type == .leftMouseDown, let refcon = refcon else {
                return Unmanaged.passUnretained(event)
            }
            let d = Unmanaged<AppDelegate>.fromOpaque(refcon).takeUnretainedValue()
            d.onMouseDown(location: event.location)
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            log("ERROR: CGEvent.tapCreate returned nil")
            log("Check System Settings > Privacy & Security > Input Monitoring, add DockMinimizer.")
            showInputMonitoringAlert()
            refreshStatusIcon()
            return
        }

        eventTap = tap
        let rls = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), rls, .commonModes)

        log("Event tap running. Enabled: \(CGEvent.tapIsEnabled(tap: tap))")
        refreshStatusIcon()
    }

    private func showInputMonitoringAlert() {
        DispatchQueue.main.async {
            let a = NSAlert()
            a.messageText = "Missing Input Monitoring Permission"
            a.informativeText = """
DockMinimizer needs BOTH:
1. Accessibility permission
2. Input Monitoring permission

Go to System Settings:
  Privacy & Security > Input Monitoring
  → Add DockMinimizer, then restart.

Debug: /tmp/dockminimizer.log
"""
            a.alertStyle = .critical
            a.runModal()
        }
    }

    /// Called on the event-tap thread. Must be FAST — only reads cached
    /// dock rect, then dispatches ALL work to the main thread.
    private func onMouseDown(location: CGPoint) {
        guard dockRect.contains(location) else { return }

        // Phase 1 (main thread, ~0ms): check app state right now.
        // If the app was just launched or restored, it won't have visible
        // windows yet — macOS needs 200-500ms+ to create/restore them.
        // If it already had windows → this is a minimize click.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let cur = NSWorkspace.shared.frontmostApplication
            guard let pid = cur?.processIdentifier else { return }

            // Cooldown check
            guard !self.isInCooldown(pid: pid) else { return }

            // Real-time AX query (just this one app): does it have windows NOW?
            // At ~0ms after a dock click:
            //   - Launch: no windows yet (app hasn't even started) → skip
            //   - Restore: no windows yet (animation not begun) → skip
            //   - Already open: windows visible → proceed to minimize
            guard self.hasNonMinimizedWindowsAX(pid: pid) else {
                log("Dock click — pid=\(pid), no windows now → launch/restore, skip")
                return
            }

            log("Dock click — pid=\(pid), app=\(cur?.localizedName ?? "?"), has windows now")

            // Phase 2 (main thread, +200ms): double-check then minimize.
            // Wait to ensure the app state is stable and let any animation
            // from this click complete first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self else { return }
                let cur2 = NSWorkspace.shared.frontmostApplication
                guard let pid2 = cur2?.processIdentifier, pid2 == pid else {
                    log("  → app changed, skip")
                    return
                }
                guard !self.isInCooldown(pid: pid2) else {
                    log("  → in cooldown, skip")
                    return
                }
                guard self.hasNonMinimizedWindowsAX(pid: pid2) else {
                    log("  → no visible windows now, skip")
                    return
                }
                log("  → minimize")
                let ok = self.minimizeWindows(of: pid2)
                if ok {
                    self.markMinimized(pid: pid2)
                }
            }
        }
    }
}

// MARK: - Dock Detection

extension AppDelegate {
    /// Compute dock rect in Quartz display coords (0,0 = top-left, y down).
    /// Must be called on the main thread (accesses NSScreen).
    private func computeDockRect() -> CGRect {
        guard let screen = NSScreen.screens.first else {
            return CGRect(x: 0, y: 0, width: 9999, height: 80)
        }
        let sh = screen.frame.height
        let sw = screen.frame.width
        let vf = screen.visibleFrame

        // Bottom dock
        if vf.origin.y > 0 {
            let dockH = vf.origin.y
            return CGRect(x: 0, y: sh - dockH, width: sw, height: dockH)
        }

        // Left dock
        if vf.origin.x > 0 {
            let dockW = vf.origin.x
            return CGRect(x: 0, y: 0, width: dockW, height: sh)
        }

        // Right dock
        if vf.maxX < screen.frame.maxX {
            let dockW = screen.frame.maxX - vf.maxX
            return CGRect(x: sw - dockW, y: 0, width: dockW, height: sh)
        }

        // Fallback
        return CGRect(x: 0, y: sh - 80, width: sw, height: 80)
    }
}

// MARK: - Window State (AX — main thread only)

extension AppDelegate {
    /// Query AX for visible (non-minimized) windows. Main thread only.
    private func hasNonMinimizedWindowsAX(pid: pid_t) -> Bool {
        let el = AXUIElementCreateApplication(pid)
        var wins: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &wins) == .success,
              let list = wins as? [AXUIElement] else {
            return false
        }
        for w in list {
            var isMin: CFTypeRef?
            if AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &isMin) == .success,
               let m = isMin as? Bool, !m {
                return true
            }
        }
        return false
    }
}

// MARK: - Minimize (AX — main thread only)

extension AppDelegate {
    /// Returns `true` if any window was successfully minimized.
    @discardableResult
    private func minimizeWindows(of pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid),
              let bid = app.bundleIdentifier else {
            log("  minimize failed: no app for pid \(pid)")
            return false
        }

        log("  minimize: \(app.localizedName ?? "?") (\(bid))")

        // Only exclude the Dock itself (Trash is a dock element) and ourselves
        if bid == "com.apple.dock" || bid == (Bundle.main.bundleIdentifier ?? "") {
            log("  excluded (dock or self), skip")
            return false
        }

        let el = AXUIElementCreateApplication(pid)

        // Strategy 1: Focused window
        var fw: CFTypeRef?
        let r1 = AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &fw)
        if r1 == .success {
            let w = fw as! AXUIElement
            let s = AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, true as CFTypeRef)
            log("  focused minimize: \(s == .success ? "OK" : "failed(\(s.rawValue))")")
            if s == .success { return true }
        }

        // Strategy 2: Main window
        var mw: CFTypeRef?
        let r2 = AXUIElementCopyAttributeValue(el, kAXMainWindowAttribute as CFString, &mw)
        if r2 == .success {
            let w = mw as! AXUIElement
            let s = AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, true as CFTypeRef)
            log("  main minimize: \(s == .success ? "OK" : "failed(\(s.rawValue))")")
            if s == .success { return true }
        }

        // Strategy 3: Minimize ALL non-minimized windows
        var wins: CFTypeRef?
        let r3 = AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &wins)
        if r3 == .success, let list = wins as? [AXUIElement] {
            var count = 0
            for w in list {
                let s = AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, true as CFTypeRef)
                if s == .success { count += 1 }
            }
            log("  all-windows minimize: \(count)/\(list.count)")
            if count > 0 { return true }
        }

        // Strategy 4: Simulate Cmd+M (last resort, e.g. for WeChat)
        log("  trying Cmd+M fallback")
        return postCommandM(pid: pid)
    }

    /// Simulate pressing Cmd+M (the standard macOS minimize shortcut).
    /// This handles apps like WeChat that don't support AXMinimized attribute.
    private func postCommandM(pid: pid_t) -> Bool {
        // Bring the app to front so it receives the keystroke
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        let activated = app.activate()
        log("  activate: \(activated)")

        // Wait briefly for the app to come frontmost, then post keystroke.
        // Use async dispatch instead of Thread.sleep to avoid blocking main thread.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: 0x2E, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: 0x2E, keyDown: false) else {
                return
            }
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand

            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)

            log("  Cmd+M posted")
        }
        return true
    }
}

// MARK: - Entry

let app = NSApplication.shared
let del = AppDelegate()
app.delegate = del
app.run()
