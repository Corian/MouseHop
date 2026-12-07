// MouseHop — keyboard shortcuts that move the mouse pointer AND window focus between displays.
// A small replacement for CatchMouse that runs on Apple Silicon and Intel.
//
// Default shortcuts (change them any time from the menu bar: MouseHop › Settings…):
//   ⌃⌥⌘1 … ⌃⌥⌘9     jump to display 1…9 (numbered left to right)
//   ⌃⌥⌘→ / ⌃⌥⌘←     jump to next / previous display
//   ⌃⌥⌘↓            leave a full-screen app for the nearest desktop on the pointer's display
//   ⌃⌥⇧⌘1 … ⌃⌥⇧⌘9   move the focused window to display 1…9
//   ⌃⌥⇧⌘→ / ⌃⌥⇧⌘←   move the focused window to the next / previous display
//
// Behaviour on a jump:
//   1. The pointer moves to the target display: its centre by default, or (in Settings) where
//      it last was on that display, or the centre of the window that gets focus.
//   2. The frontmost window on that display is focused. With no window there, Finder is, so
//      typing doesn't keep going to an app on the other display.
//   3. Optionally, a ring briefly highlights the pointer.
//   4. Optionally ("Click after jumping"), one left click is made there once the
//      shortcut's modifier keys are released.
//
// Moving a window keeps its relative position. A window that fills its display fills the new
// one. A native full-screen window leaves full screen, moves, and goes full screen again.

import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import ServiceManagement

// MARK: - Shortcuts model

struct Shortcut: Codable {
    var keyCode: UInt32
    var modifiers: UInt32      // Carbon modifier mask (cmdKey, optionKey, …)
    var key: String            // label for the key, e.g. "1", "→", "F5"

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey)  != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey)   != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey)     != 0 { s += "⌘" }
        // Keypad digits type the same character as number-row digits, so name them.
        if let digit = keypadDigits.firstIndex(of: Int(keyCode)) { return s + "Keypad \(digit)" }
        return s + key
    }

    func sameCombo(as other: Shortcut) -> Bool {
        digitTwin(keyCode).min()! == digitTwin(other.keyCode).min()! && modifiers == other.modifiers
    }
}

/// Number-row digits and keypad digits are different key codes, and some keyboards (or
/// keyboard remaps) send keypad codes from the number row. Each digit shortcut is registered
/// for both, so ⌘1 works the same on every keyboard. Returns [code] for non-digit keys.
let numberRowDigits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                       kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
let keypadDigits = [kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3,
                    kVK_ANSI_Keypad4, kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7,
                    kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]

func digitTwin(_ code: UInt32) -> [UInt32] {
    if let i = numberRowDigits.firstIndex(of: Int(code)) { return [code, UInt32(keypadDigits[i])] }
    if let i = keypadDigits.firstIndex(of: Int(code)) { return [UInt32(numberRowDigits[i]), code] }
    return [code]
}

enum ActionGroup: CaseIterable {
    case pointer, window

    var title: String {
        switch self {
        case .pointer: return "Jump pointer & focus"
        case .window:  return "Move focused window"
        }
    }
}

struct HotKeyAction {
    let id: String
    let title: String
    let group: ActionGroup
    let perform: () -> Void
}

func displayTitle(_ i: Int) -> String { i == 1 ? "Display 1 (leftmost)" : "Display \(i)" }

let hotKeyActions: [HotKeyAction] =
    (1...9).map { i in
        HotKeyAction(id: "display\(i)", title: displayTitle(i), group: .pointer,
                     perform: { jump(toIndex: i - 1) })
    } + [
        HotKeyAction(id: "next", title: "Next display", group: .pointer, perform: { jump(by: 1) }),
        HotKeyAction(id: "previous", title: "Previous display", group: .pointer, perform: { jump(by: -1) }),
        HotKeyAction(id: "desktop", title: "Desktop on this display", group: .pointer, perform: { goToDesktop() }),
    ] + (1...9).map { i in
        HotKeyAction(id: "moveWindow\(i)", title: displayTitle(i), group: .window,
                     perform: { moveFocusedWindow(toIndex: i - 1) })
    } + [
        HotKeyAction(id: "moveWindowNext", title: "Next display", group: .window,
                     perform: { moveFocusedWindow(by: 1) }),
        HotKeyAction(id: "moveWindowPrevious", title: "Previous display", group: .window,
                     perform: { moveFocusedWindow(by: -1) }),
    ]

// MARK: - Preferences

/// Where the pointer goes when jumping to a display.
enum PointerLanding: String, CaseIterable {
    case center, lastPosition, window

    var title: String {
        switch self {
        case .center:       return "Center of the display"
        case .lastPosition: return "Where it last was on that display"
        case .window:       return "Center of the window that gets focus"
        }
    }
}

enum Prefs {
    private static let clickKey = "clickAfterJump"
    private static let backfillKey = "fullScreenBackfill"
    private static let landingKey = "pointerLanding"
    private static let highlightKey = "highlightPointer"

    /// Where the pointer goes on a jump. Center of the display by default.
    static var pointerLanding: PointerLanding {
        get { UserDefaults.standard.string(forKey: landingKey).flatMap(PointerLanding.init) ?? .center }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: landingKey) }
    }

    /// Briefly draw a ring around the pointer after a jump. Off by default.
    static var highlightPointer: Bool {
        get { UserDefaults.standard.bool(forKey: highlightKey) }
        set { UserDefaults.standard.set(newValue, forKey: highlightKey) }
    }

    /// After a jump, make one left click at the pointer's new position.
    static var clickAfterJump: Bool {
        get { UserDefaults.standard.bool(forKey: clickKey) }
        set { UserDefaults.standard.set(newValue, forKey: clickKey) }
    }

    /// After moving a full-screen window away, show the neighbouring full-screen app on the
    /// display it left instead of that display's desktop. On by default.
    static var fullScreenBackfill: Bool {
        get { UserDefaults.standard.object(forKey: backfillKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: backfillKey) }
    }
}

let functionKeyCodes: Set<Int> = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
                                  kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
                                  kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

func keyName(keyCode: Int, event: NSEvent?) -> String {
    let special: [Int: String] = [
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
    if let name = special[keyCode] { return name }
    let chars = event?.characters(byApplyingModifiers: []) ?? event?.charactersIgnoringModifiers ?? "?"
    return chars.uppercased()
}

func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
    var m: UInt32 = 0
    if flags.contains(.command) { m |= UInt32(cmdKey) }
    if flags.contains(.option)  { m |= UInt32(optionKey) }
    if flags.contains(.control) { m |= UInt32(controlKey) }
    if flags.contains(.shift)   { m |= UInt32(shiftKey) }
    return m
}

final class ShortcutStore {
    static let shared = ShortcutStore()
    private let defaultsKey = "shortcuts.v1"
    private let knownIDsKey = "shortcuts.knownIDs"
    /// Actions that existed before `knownIDsKey` was introduced.
    private static let legacyIDs = (1...9).map { "display\($0)" } + ["next", "previous"]
    private(set) var shortcuts: [String: Shortcut]

    init() {
        let defaults = ShortcutStore.defaults
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([String: Shortcut].self, from: data) {
            shortcuts = saved
            // Give actions added since the last save their default keys, unless the user
            // already put that combo on something else. Cleared shortcuts stay cleared.
            let known = Set(UserDefaults.standard.stringArray(forKey: knownIDsKey) ?? ShortcutStore.legacyIDs)
            for action in hotKeyActions where !known.contains(action.id) {
                if let s = defaults[action.id], !saved.values.contains(where: { $0.sameCombo(as: s) }) {
                    shortcuts[action.id] = s
                }
            }
            save()
        } else {
            shortcuts = defaults
        }
        UserDefaults.standard.set(hotKeyActions.map(\.id), forKey: knownIDsKey)
    }

    static var defaults: [String: Shortcut] {
        let mods = UInt32(controlKey | optionKey | cmdKey)
        let windowMods = mods | UInt32(shiftKey)
        let numberKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                          kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        var d: [String: Shortcut] = [:]
        for (i, code) in numberKeys.enumerated() {
            d["display\(i + 1)"] = Shortcut(keyCode: UInt32(code), modifiers: mods, key: "\(i + 1)")
            d["moveWindow\(i + 1)"] = Shortcut(keyCode: UInt32(code), modifiers: windowMods, key: "\(i + 1)")
        }
        d["next"] = Shortcut(keyCode: UInt32(kVK_RightArrow), modifiers: mods, key: "→")
        d["previous"] = Shortcut(keyCode: UInt32(kVK_LeftArrow), modifiers: mods, key: "←")
        d["desktop"] = Shortcut(keyCode: UInt32(kVK_DownArrow), modifiers: mods, key: "↓")
        d["moveWindowNext"] = Shortcut(keyCode: UInt32(kVK_RightArrow), modifiers: windowMods, key: "→")
        d["moveWindowPrevious"] = Shortcut(keyCode: UInt32(kVK_LeftArrow), modifiers: windowMods, key: "←")
        return d
    }

    /// Assigns a shortcut (nil clears it). A combo can belong to only one action.
    func set(_ shortcut: Shortcut?, for id: String) {
        if let shortcut = shortcut {
            for (otherID, other) in shortcuts where otherID != id && other.sameCombo(as: shortcut) {
                shortcuts[otherID] = nil
            }
        }
        shortcuts[id] = shortcut
        save()
    }

    func resetToDefaults() {
        shortcuts = ShortcutStore.defaults
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(shortcuts) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}

// MARK: - Global hot keys (Carbon; no special permission needed)

final class HotKeyManager {
    static let shared = HotKeyManager()
    private var refs: [EventHotKeyRef] = []
    private var handlers: [UInt32: () -> Void] = [:]
    private(set) var failed: Set<String> = []

    func installHandler() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            HotKeyManager.shared.fire(hotKeyID.id)
            return noErr
        }, 1, &eventType, nil, nil)
    }

    func fire(_ id: UInt32) { handlers[id]?() }

    func registerAll() {
        unregisterAll()
        for (index, action) in hotKeyActions.enumerated() {
            guard let shortcut = ShortcutStore.shared.shortcuts[action.id] else { continue }
            let id = UInt32(index + 1)
            let hotKeyID = EventHotKeyID(signature: OSType(0x4D48_4F50), id: id) // 'MHOP'
            var registered = false
            var status: OSStatus = noErr
            // A digit is registered as both its number-row and keypad key (see digitTwin).
            for code in digitTwin(shortcut.keyCode) {
                var ref: EventHotKeyRef?
                let s = RegisterEventHotKey(code, shortcut.modifiers, hotKeyID,
                                            GetApplicationEventTarget(), 0, &ref)
                if s == noErr, let ref = ref {
                    refs.append(ref)
                    registered = true
                } else if code == shortcut.keyCode {
                    status = s
                }
            }
            if registered {
                handlers[id] = action.perform
            } else {
                failed.insert(action.id)
                NSLog("MouseHop: could not register \(shortcut.display) for \(action.id) (status \(status))")
            }
        }
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        handlers.removeAll()
        failed.removeAll()
    }
}

// MARK: - Displays & windows (all in global top-left-origin coordinates)

func sortedDisplays() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids.prefix(Int(count))
        .filter { CGDisplayMirrorsDisplay($0) == 0 }   // skip mirrored copies
        .sorted {
            let a = CGDisplayBounds($0), b = CGDisplayBounds($1)
            return a.minX != b.minX ? a.minX < b.minX : a.minY < b.minY
        }
}

func cursorLocation() -> CGPoint {
    CGEvent(source: nil)?.location ?? .zero
}

func center(of r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

struct WindowInfo {
    let id: CGWindowID
    let pid: pid_t
    let bounds: CGRect
}

/// Normal app windows currently on screen, frontmost first.
func onScreenWindows() -> [WindowInfo] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] else { return [] }
    let myPID = getpid()
    return list.compactMap { info in
        guard (info[kCGWindowLayer as String] as? Int) == 0,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
              let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              bounds.width > 40, bounds.height > 40 else { return nil }
        if let alpha = info[kCGWindowAlpha as String] as? Double, alpha == 0 { return nil }
        return WindowInfo(id: id, pid: pid, bounds: bounds)
    }
}

// MARK: - Accessibility helpers

func isTrusted(prompt: Bool) -> Bool {
    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
}

func axFrame(_ element: AXUIElement) -> CGRect? {
    var posValue: CFTypeRef?, sizeValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
          let posValue = posValue, let sizeValue = sizeValue else { return nil }
    var origin = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(posValue as! AXValue, .cgPoint, &origin)
    AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    return CGRect(origin: origin, size: size)
}

func roughlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 4 && abs(a.minY - b.minY) < 4 &&
    abs(a.width - b.width) < 4 && abs(a.height - b.height) < 4
}

func focus(_ window: WindowInfo) {
    let appElement = AXUIElementCreateApplication(window.pid)
    var value: CFTypeRef?
    if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
       let axWindows = value as? [AXUIElement],
       // Match by window ID. Two windows of one app can share a frame (stacked windows), so the
       // frame is only a fallback for when the window ID lookup is unavailable.
       let match = axWindows.first(where: { Spaces.windowID(of: $0) == window.id })
           ?? axWindows.first(where: { axFrame($0).map { roughlyEqual($0, window.bounds) } ?? false }) {
        AXUIElementSetAttributeValue(match, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(match, kAXRaiseAction as CFString)
    }
    // Making the app frontmost via AX works even when macOS refuses a plain activate() from a background app.
    AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    NSRunningApplication(processIdentifier: window.pid)?.activate(options: [])
}

func moveCursor(to point: CGPoint) {
    if isTrusted(prompt: false),
       let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                           mouseCursorPosition: point, mouseButton: .left) {
        event.flags = []
        event.post(tap: .cghidEventTap)   // real move event, so hover states update
    } else {
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}

/// Polls `condition` on the main queue until it's true or `timeout` passes, then calls `then`.
func waitUntil(timeout: TimeInterval = 2, _ condition: @escaping () -> Bool, then: @escaping () -> Void) {
    let deadline = Date().addingTimeInterval(timeout)
    func poll() {
        if condition() || Date() >= deadline {
            then()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: poll)
        }
    }
    poll()
}

func modifierKeysHeld() -> Bool {
    let flags = CGEventSource.flagsState(.combinedSessionState)
    return !flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
}

/// One left click at `point`. It waits until the shortcut's modifier keys are released, since
/// ⌘-click or ⌃-click would do something else. If they're still held after 2 s, it doesn't click.
func clickWhenModifiersReleased(at point: CGPoint) {
    guard isTrusted(prompt: false) else { return }   // posting clicks needs Accessibility
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {   // let the focus change land first
        waitUntil({ !modifierKeysHeld() }) {
            guard !modifierKeysHeld() else { return }
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                    mouseCursorPosition: point, mouseButton: .left)
                event?.flags = []
                event?.post(tap: .cghidEventTap)
            }
        }
    }
}

// MARK: - Jumping

/// Makes Finder (the desktop) the active app, so typing no longer goes to an app on another display.
func focusDesktop() {
    guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    else { return }
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(finder.processIdentifier),
                                 kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    finder.activate(options: [])
}

func jump(to target: CGDirectDisplayID) {
    let targetBounds = CGDisplayBounds(target)
    let windows = onScreenWindows()
    // Frontmost window that sits mainly on the target display; else any window touching it.
    let frontmost = windows.first { targetBounds.contains(center(of: $0.bounds)) }
        ?? windows.first { $0.bounds.intersects(targetBounds) }

    PointerMemory.shared.recordCurrentPosition()
    var point = center(of: targetBounds)
    switch Prefs.pointerLanding {
    case .center:
        break
    case .lastPosition:
        if let last = PointerMemory.shared.lastPosition(on: target) { point = last }
    case .window:
        if let w = frontmost, targetBounds.contains(center(of: w.bounds)) { point = center(of: w.bounds) }
    }
    moveCursor(to: point)
    if let w = frontmost {
        focus(w)
    } else {
        focusDesktop()   // nothing to focus there; don't leave typing going to the other display
    }
    if Prefs.highlightPointer { PointerHighlight.show(at: point) }
    if Prefs.clickAfterJump { clickWhenModifiersReleased(at: point) }
}

// MARK: - Pointer position memory

/// Remembers where the pointer last was on each display, for "Where it last was on that display".
final class PointerMemory {
    static let shared = PointerMemory()
    private var positions: [CGDirectDisplayID: CGPoint] = [:]
    private var monitor: Any?

    /// Watches pointer movement only while the option that needs it is on.
    func update() {
        if Prefs.pointerLanding == .lastPosition {
            guard monitor == nil else { return }
            monitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] _ in self?.recordCurrentPosition() }
        } else {
            if let monitor = monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            positions.removeAll()
        }
    }

    func recordCurrentPosition() {
        guard monitor != nil else { return }
        let here = cursorLocation()
        if let display = sortedDisplays().first(where: { CGDisplayBounds($0).contains(here) }) {
            positions[display] = here
        }
    }

    func lastPosition(on display: CGDirectDisplayID) -> CGPoint? {
        guard let p = positions[display], CGDisplayBounds(display).contains(p) else { return nil }
        return p
    }
}

// MARK: - On-screen overlays

/// Converts a point in global top-left-origin coordinates to Cocoa's bottom-left origin.
func cocoaPoint(_ p: CGPoint) -> NSPoint {
    NSPoint(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y)
}

/// A borderless, click-through window that floats above everything, on every Space.
func overlayWindow(frame: NSRect) -> NSWindow {
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    window.isReleasedWhenClosed = false
    return window
}

/// Shows `window`, then fades it out after `duration` seconds.
func flash(_ window: NSWindow, for duration: TimeInterval, fade: TimeInterval = 0.35) {
    window.alphaValue = 1
    window.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fade
            window.animator().alphaValue = 0
        }, completionHandler: { window.orderOut(nil) })
    }
}

/// A ring that shrinks onto the pointer and fades, so it's easy to spot after a jump.
enum PointerHighlight {
    private static var window: NSWindow?

    static func show(at point: CGPoint) {
        let size: CGFloat = 160
        let c = cocoaPoint(point)
        let frame = NSRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
        window?.orderOut(nil)
        let w = overlayWindow(frame: frame)
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let ring = CAShapeLayer()
        ring.frame = view.bounds
        ring.path = CGPath(ellipseIn: view.bounds.insetBy(dx: 6, dy: 6), transform: nil)
        ring.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        ring.strokeColor = NSColor.controlAccentColor.cgColor
        ring.lineWidth = 5
        view.layer?.addSublayer(ring)
        w.contentView = view
        window = w

        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1
        shrink.toValue = 0.25
        shrink.duration = 0.45
        shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
        ring.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        ring.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        ring.transform = CATransform3DMakeScale(0.25, 0.25, 1)
        ring.add(shrink, forKey: "shrink")
        flash(w, for: 0.35, fade: 0.2)
    }
}

/// Shows each display's number (as the shortcuts use it) in the middle of that display.
enum DisplayIdentifier {
    private static var windows: [NSWindow] = []

    static func show() {
        windows.forEach { $0.orderOut(nil) }
        windows = sortedDisplays().enumerated().map { i, display in
            let b = CGDisplayBounds(display)
            let size = NSSize(width: 220, height: 220)
            let c = cocoaPoint(center(of: b))
            let w = overlayWindow(frame: NSRect(x: c.x - size.width / 2, y: c.y - size.height / 2,
                                                width: size.width, height: size.height))
            let box = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
            box.material = .hudWindow
            box.state = .active
            box.wantsLayer = true
            box.layer?.cornerRadius = 28
            box.layer?.masksToBounds = true
            let label = NSTextField(labelWithString: "\(i + 1)")
            label.font = .systemFont(ofSize: 130, weight: .semibold)
            label.textColor = .labelColor
            label.alignment = .center
            label.sizeToFit()
            label.frame.origin = NSPoint(x: (size.width - label.frame.width) / 2,
                                         y: (size.height - label.frame.height) / 2)
            box.addSubview(label)
            w.contentView = box
            flash(w, for: 1.5)
            return w
        }
    }
}

func jump(toIndex index: Int) {
    let displays = sortedDisplays()
    guard displays.indices.contains(index) else { NSSound.beep(); return }
    jump(to: displays[index])
}

func jump(by delta: Int) {
    let displays = sortedDisplays()
    guard displays.count > 1 else { return }
    let here = cursorLocation()
    let current = displays.firstIndex { CGDisplayBounds($0).contains(here) } ?? 0
    jump(to: displays[(current + delta + displays.count) % displays.count])
}

// MARK: - Spaces
//
// macOS has no public Spaces API. These private calls are the ones window managers use. They're
// looked up at runtime, so if a future macOS drops one, this feature turns off and nothing crashes.

enum Spaces {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CopyDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static func lookup<T>(_ name: String, _ type: T.Type) -> T? {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let symbol = dlsym(rtldDefault, name) else {
            NSLog("MouseHop: \(name) unavailable; full-screen backfill is off")
            return nil
        }
        return unsafeBitCast(symbol, to: type)
    }

    private static let mainConnection = lookup("CGSMainConnectionID", MainConnectionFn.self)
    private static let copyDisplaySpaces = lookup("CGSCopyManagedDisplaySpaces", CopyDisplaySpacesFn.self)
    private static let copySpacesForWindows = lookup("CGSCopySpacesForWindows", CopySpacesForWindowsFn.self)
    private static let axGetWindow = lookup("_AXUIElementGetWindow", AXGetWindowFn.self)

    struct Space {
        let id: UInt64
        let isFullScreen: Bool
    }

    private static func number(_ value: Any?) -> UInt64? { (value as? NSNumber)?.uint64Value }

    private static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private static func displaySpaces() -> [[String: Any]]? {
        guard let mainConnection = mainConnection, let copyDisplaySpaces = copyDisplaySpaces else { return nil }
        return copyDisplaySpaces(mainConnection())?.takeRetainedValue() as? [[String: Any]]
    }

    /// The number Mission Control gives a desktop (non-full-screen) Space for its
    /// "Switch to Desktop N" shortcuts. Desktops are counted across all displays in order.
    static func desktopNumber(of spaceID: UInt64) -> Int? {
        var n = 0
        for entry in displaySpaces() ?? [] {
            for s in entry["Spaces"] as? [[String: Any]] ?? [] where number(s["type"]) != 4 {
                n += 1
                if number(s["ManagedSpaceID"]) == spaceID { return n }
            }
        }
        return nil
    }

    /// The display's Spaces in Mission Control order, and the one it's showing.
    static func spaces(on display: CGDirectDisplayID) -> (all: [Space], current: UInt64)? {
        guard let uuid = uuid(of: display),
              let list = displaySpaces(),
              let entry = list.first(where: {
                  ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(uuid) == .orderedSame
              }),
              let current = number((entry["Current Space"] as? [String: Any])?["ManagedSpaceID"]),
              let rawSpaces = entry["Spaces"] as? [[String: Any]] else { return nil }
        let all = rawSpaces.compactMap { s -> Space? in
            guard let id = number(s["ManagedSpaceID"]) else { return nil }
            return Space(id: id, isFullScreen: number(s["type"]) == 4)   // 4 = full-screen app
        }
        return (all, current)
    }

    static func spaceIDs(for window: CGWindowID) -> [UInt64] {
        guard let mainConnection = mainConnection, let copySpacesForWindows = copySpacesForWindows,
              let result = copySpacesForWindows(mainConnection(), 0x7, [window] as CFArray)?
                  .takeRetainedValue() as? [NSNumber] else { return [] }
        return result.map(\.uint64Value)
    }

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let axGetWindow = axGetWindow else { return nil }
        var id: CGWindowID = 0
        return axGetWindow(element, &id) == .success ? id : nil
    }
}

struct SpaceWindow {
    let id: CGWindowID
    let pid: pid_t
}

/// The candidate index closest to `index`, preferring the left one on a tie.
func nearest(_ candidates: [Int], to index: Int) -> Int? {
    candidates.min(by: {
        (abs($0 - index), $0 > index ? 1 : 0) < (abs($1 - index), $1 > index ? 1 : 0)
    })
}

/// When the display is showing a full-screen app, finds the nearest other full-screen app on
/// that display (the left one on a tie) and returns one of its windows.
func neighbouringFullScreenWindow(on display: CGDirectDisplayID) -> SpaceWindow? {
    guard let info = Spaces.spaces(on: display) else { return nil }
    let spaces = info.all
    guard let here = spaces.firstIndex(where: { $0.id == info.current }), spaces[here].isFullScreen,
          let target = nearest(spaces.indices.filter { $0 != here && spaces[$0].isFullScreen }, to: here)
    else { return nil }
    return windows(inSpace: spaces[target].id).first
}

/// Normal app windows on the given Space (visible or not), frontmost first.
func windows(inSpace spaceID: UInt64) -> [SpaceWindow] {
    guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [] }
    let myPID = getpid()
    return list.compactMap { info in
        guard (info[kCGWindowLayer as String] as? Int) == 0,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
              let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              bounds.width > 40, bounds.height > 40,
              (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              Spaces.spaceIDs(for: id).contains(spaceID) else { return nil }
        return SpaceWindow(id: id, pid: pid)
    }
}

/// Raises the window and activates its app, which makes macOS switch to the window's Space.
func bringForward(_ target: SpaceWindow) {
    let appElement = AXUIElementCreateApplication(target.pid)
    var value: CFTypeRef?
    if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
       let axWindows = value as? [AXUIElement],
       let match = axWindows.first(where: { Spaces.windowID(of: $0) == target.id }) {
        AXUIElementSetAttributeValue(match, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(match, kAXRaiseAction as CFString)
    }
    AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    NSRunningApplication(processIdentifier: target.pid)?.activate(options: [])
}

func focus(_ window: AXUIElement) {
    var pid: pid_t = 0
    guard AXUIElementGetPid(window, &pid) == .success else { return }
    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    NSRunningApplication(processIdentifier: pid)?.activate(options: [])
}

// MARK: - Going to the desktop

typealias KeyPress = (code: CGKeyCode, flags: CGEventFlags)

/// Reads one of the user's Mission Control shortcuts from System Settings. `fallback` is used when
/// the setting was never changed. nil if it's turned off (or never turned on, when `onByDefault`
/// is false).
func systemShortcut(_ id: Int, fallback: KeyPress, onByDefault: Bool) -> KeyPress? {
    guard let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"),
          let entry = all[String(id)] as? [String: Any] else { return onByDefault ? fallback : nil }
    let enabled = (entry["enabled"] as? Bool) ?? onByDefault
    guard enabled else { return nil }
    guard let params = (entry["value"] as? [String: Any])?["parameters"] as? [Int], params.count == 3
    else { return fallback }
    return (CGKeyCode(params[1]), CGEventFlags(rawValue: UInt64(params[2])))
}

/// Mission Control's "Move left a space" / "Move right a space" (⌃← / ⌃→, on by default).
func spaceSwitchKey(left: Bool) -> KeyPress? {
    systemShortcut(left ? 79 : 81,
                   fallback: (CGKeyCode(left ? kVK_LeftArrow : kVK_RightArrow), [.maskControl, .maskSecondaryFn]),
                   onByDefault: true)
}

/// Mission Control's "Switch to Desktop N" (⌃1 … ⌃9, off by default).
func switchToDesktopKey(_ n: Int) -> KeyPress? {
    let numberKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                      kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
    guard (1...9).contains(n) else { return nil }
    return systemShortcut(117 + n, fallback: (CGKeyCode(numberKeys[n - 1]), .maskControl), onByDefault: false)
}

func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }
}

/// Fallback: presses Mission Control's Move left/right a space key, one Space at a time, until
/// the display shows `spaceID`. Each press waits for the previous switch to happen.
func stepToward(_ spaceID: UInt64, on display: CGDirectDisplayID) {
    guard let info = Spaces.spaces(on: display),
          let current = info.all.firstIndex(where: { $0.id == info.current }),
          let target = info.all.firstIndex(where: { $0.id == spaceID }),
          current != target else { return }
    guard let key = spaceSwitchKey(left: target < current) else {
        NSLog("MouseHop: Mission Control's Move left/right a space shortcut is turned off")
        NSSound.beep(); return
    }
    postKey(key.code, flags: key.flags)
    waitUntil(timeout: 1.5, { Spaces.spaces(on: display)?.current != info.current }) {
        guard Spaces.spaces(on: display)?.current != info.current else {
            NSLog("MouseHop: Space didn't change; stopping")
            return
        }
        stepToward(spaceID, on: display)
    }
}

/// Leaves a full-screen app for the nearest desktop (normal) Space on the display under the pointer.
func goToDesktop() {
    guard isTrusted(prompt: false) else { _ = isTrusted(prompt: true); NSSound.beep(); return }
    let here = cursorLocation()
    guard let display = sortedDisplays().first(where: { CGDisplayBounds($0).contains(here) }),
          let info = Spaces.spaces(on: display),
          let current = info.all.firstIndex(where: { $0.id == info.current }) else { NSSound.beep(); return }
    guard info.all[current].isFullScreen else { return }   // already on a desktop
    guard let target = nearest(info.all.indices.filter { !info.all[$0].isFullScreen }, to: current)
    else { NSSound.beep(); return }
    let targetSpace = info.all[target].id
    let reached = { Spaces.spaces(on: display)?.current == targetSpace }

    // Ways to get there in one transition, tried in order. Each is checked before the next.
    var attempts: [() -> Void] = []
    // 1. Mission Control's "Switch to Desktop N" shortcut, if the user turned it on.
    if let n = Spaces.desktopNumber(of: targetSpace), let key = switchToDesktopKey(n) {
        attempts.append { postKey(key.code, flags: key.flags) }
    }
    // 2. Bring forward a window that lives on the desktop; macOS switches to its Space. Skip apps
    //    that also have a window in the current full-screen Space, which might just stay put.
    let appsHere = Set(windows(inSpace: info.current).map(\.pid))
    if let window = windows(inSpace: targetSpace).first(where: { !appsHere.contains($0.pid) }) {
        attempts.append { bringForward(window) }
    }

    func run(_ remaining: ArraySlice<() -> Void>) {
        guard let attempt = remaining.first else {
            // 3. Slow path: step there one Space at a time.
            stepToward(targetSpace, on: display)
            return
        }
        attempt()
        waitUntil(timeout: 1, reached) {
            if !reached() { run(remaining.dropFirst()) }
        }
    }

    // Wait for the user to let go of this shortcut's keys so they don't mix with posted keys.
    waitUntil({ !modifierKeysHeld() }) {
        guard !modifierKeysHeld() else { return }
        run(attempts[...])
    }
}

// MARK: - Moving the focused window

private let axFullScreen = "AXFullScreen" as CFString

/// The focused window of the frontmost app.
func focusedWindow() -> AXUIElement? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value) == .success,
          let window = value, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
    return (window as! AXUIElement)
}

func isFullScreen(_ window: AXUIElement) -> Bool {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(window, axFullScreen, &value) == .success else { return false }
    return (value as? Bool) ?? false
}

func setFrame(_ window: AXUIElement, _ frame: CGRect) {
    var origin = frame.origin, size = frame.size
    guard let pos = AXValueCreate(.cgPoint, &origin), let sz = AXValueCreate(.cgSize, &size) else { return }
    // Position, size, position: moving first lets the size fit the new display, and the second
    // move corrects for apps that shift the window while resizing.
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pos)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sz)
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pos)
}

/// The display's usable area (no menu bar or Dock) in global top-left-origin coordinates.
func visibleBounds(of display: CGDirectDisplayID) -> CGRect {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let primary = NSScreen.screens.first,
          let screen = NSScreen.screens.first(where: {
              ($0.deviceDescription[key] as? NSNumber)?.uint32Value == display
          }) else { return CGDisplayBounds(display) }
    let v = screen.visibleFrame   // Cocoa: bottom-left origin
    return CGRect(x: v.minX, y: primary.frame.maxY - v.maxY, width: v.width, height: v.height)
}

/// Where `frame` lands when moved from display area `src` to `dst`. A window that fills `src`
/// fills `dst`. Any other window keeps its size (shrunk if needed) and its relative position.
func translate(_ frame: CGRect, from src: CGRect, to dst: CGRect) -> CGRect {
    if frame.width >= src.width - 8 && frame.height >= src.height - 8 { return dst }
    let w = min(frame.width, dst.width), h = min(frame.height, dst.height)
    func rel(_ offset: CGFloat, _ slack: CGFloat) -> CGFloat {
        slack > 0 ? min(max(offset / slack, 0), 1) : 0
    }
    let rx = rel(frame.minX - src.minX, src.width - frame.width)
    let ry = rel(frame.minY - src.minY, src.height - frame.height)
    return CGRect(x: dst.minX + rx * (dst.width - w), y: dst.minY + ry * (dst.height - h), width: w, height: h)
}

/// Index of the display that holds most of `frame`.
func displayIndex(for frame: CGRect, in displays: [CGDirectDisplayID]) -> Int? {
    let areas = displays.map { id -> CGFloat in
        let r = CGDisplayBounds(id).intersection(frame)
        return r.isNull ? 0 : r.width * r.height
    }
    guard let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 else { return nil }
    return best
}

/// Moves the focused window to the display that `pick(displays, currentIndex)` returns.
func moveFocusedWindow(_ pick: ([CGDirectDisplayID], Int) -> Int?) {
    guard isTrusted(prompt: false) else { _ = isTrusted(prompt: true); NSSound.beep(); return }
    guard let window = focusedWindow(), let frame = axFrame(window) else { NSSound.beep(); return }
    let displays = sortedDisplays()
    let current = displayIndex(for: frame, in: displays) ?? 0
    guard let targetIndex = pick(displays, current), displays.indices.contains(targetIndex) else {
        NSSound.beep(); return
    }
    guard targetIndex != current else { return }
    let target = displays[targetIndex]

    if isFullScreen(window) {
        // A native full-screen window lives in its own Space and can't be moved directly:
        // leave full screen, move it, then go full screen again on the new display.
        // Look up the neighbouring full-screen app now, while this window's Space still exists.
        let backfill = Prefs.fullScreenBackfill ? neighbouringFullScreenWindow(on: displays[current]) : nil
        AXUIElementSetAttributeValue(window, axFullScreen, kCFBooleanFalse)
        waitUntil(timeout: 3, { !isFullScreen(window) }) {
            // The exit animation keeps running briefly after the attribute flips.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                setFrame(window, visibleBounds(of: target))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    AXUIElementSetAttributeValue(window, axFullScreen, kCFBooleanTrue)
                    moveCursor(to: center(of: CGDisplayBounds(target)))
                    guard let backfill = backfill else { return }
                    // Once the window is full screen on the new display, show the neighbouring
                    // full-screen app on the old display, then give focus back to the moved window.
                    waitUntil(timeout: 3, { isFullScreen(window) }) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                            bringForward(backfill)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { focus(window) }
                        }
                    }
                }
            }
        }
    } else {
        let src = visibleBounds(of: displays[current])
        let newFrame = translate(frame, from: src, to: visibleBounds(of: target))
        setFrame(window, newFrame)
        moveCursor(to: center(of: axFrame(window) ?? newFrame))
    }
}

func moveFocusedWindow(toIndex index: Int) {
    moveFocusedWindow { _, _ in index }
}

func moveFocusedWindow(by delta: Int) {
    moveFocusedWindow { displays, current in
        displays.count > 1 ? (current + delta + displays.count) % displays.count : nil
    }
}

// MARK: - Shortcut recorder control

final class ShortcutRecorder: NSButton {
    static weak var active: ShortcutRecorder?

    let actionID: String
    var onChange: (() -> Void)?
    private var monitor: Any?
    private(set) var isRecording = false

    init(actionID: String) {
        self.actionID = actionID
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(clicked)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 170).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func refresh() {
        guard !isRecording else { return }
        if let s = ShortcutStore.shared.shortcuts[actionID] {
            let failed = HotKeyManager.shared.failed.contains(actionID)
            title = failed ? "⚠︎ \(s.display)" : s.display
            toolTip = failed ? "Couldn't register this shortcut. Something else may be using it." : nil
        } else {
            title = "None"
            toolTip = nil
        }
    }

    @objc private func clicked() {
        isRecording ? stop() : start()
    }

    @objc func clear() {
        finish(nil)
    }

    private func start() {
        ShortcutRecorder.active?.stop()
        ShortcutRecorder.active = self
        isRecording = true
        title = "Type shortcut…"
        HotKeyManager.shared.unregisterAll()   // so existing combos can be captured
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.isRecording else { return event }
            self.handle(event)
            return nil
        }
    }

    func stop() {
        if let monitor = monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let wasRecording = isRecording
        isRecording = false
        if ShortcutRecorder.active === self { ShortcutRecorder.active = nil }
        if wasRecording { HotKeyManager.shared.registerAll() }
        refresh()
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        if flags.isEmpty && code == kVK_Escape { stop(); return }
        if flags.isEmpty && (code == kVK_Delete || code == kVK_ForwardDelete) { finish(nil); return }
        let hasRealModifier = !flags.intersection([.command, .option, .control]).isEmpty
        guard hasRealModifier || functionKeyCodes.contains(code) else { NSSound.beep(); return }
        finish(Shortcut(keyCode: UInt32(code), modifiers: carbonModifiers(flags),
                        key: keyName(keyCode: code, event: event)))
    }

    private func finish(_ shortcut: Shortcut?) {
        ShortcutStore.shared.set(shortcut, for: actionID)
        if isRecording { stop() } else { HotKeyManager.shared.registerAll() }
        onChange?()
    }
}

// MARK: - Settings window

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private var recorders: [ShortcutRecorder] = []
    private var clickCheckbox: NSButton!
    private var backfillCheckbox: NSButton!
    private var highlightCheckbox: NSButton!
    private var landingPopup: NSPopUpButton!

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 400),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "MouseHop Settings"
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
        buildContent()
        window.center()
    }

    private func section(for group: ActionGroup) -> NSView {
        var rows: [[NSView]] = []
        for action in hotKeyActions where action.group == group {
            let label = NSTextField(labelWithString: action.title)
            let recorder = ShortcutRecorder(actionID: action.id)
            recorder.onChange = { [weak self] in self?.refreshAll() }
            recorders.append(recorder)
            let clear = NSButton(title: "Clear", target: recorder, action: #selector(ShortcutRecorder.clear))
            clear.bezelStyle = .rounded
            rows.append([label, recorder, clear])
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 6
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        let header = NSTextField(labelWithString: group.title)
        header.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        let stack = NSStackView(views: [header, grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    private func buildContent() {
        let columns = NSStackView(views: ActionGroup.allCases.map { section(for: $0) })
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.spacing = 30

        landingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        landingPopup.addItems(withTitles: PointerLanding.allCases.map(\.title))
        landingPopup.target = self
        landingPopup.action = #selector(changeLanding(_:))
        let landingRow = NSStackView(views: [
            NSTextField(labelWithString: "After a jump, put the pointer at:"), landingPopup,
        ])
        landingRow.spacing = 8
        highlightCheckbox = NSButton(checkboxWithTitle: "Highlight the pointer after a jump",
                                     target: self, action: #selector(toggleHighlight(_:)))
        clickCheckbox = NSButton(checkboxWithTitle: "Click after jumping to a display",
                                 target: self, action: #selector(toggleClick(_:)))
        backfillCheckbox = NSButton(
            checkboxWithTitle: "After moving a full-screen window, show the next full-screen app on the display it left",
            target: self, action: #selector(toggleBackfill(_:)))

        let help = NSTextField(wrappingLabelWithString:
            "Click a shortcut, then press the new keys. It needs ⌘, ⌥ or ⌃ (function keys work alone). " +
            "Esc cancels, Delete clears. Displays are numbered left to right. " +
            "The click happens where the pointer lands, once you let go of the modifier keys. " +
            "Moving a full-screen window takes a moment while it leaves and re-enters full screen.")
        help.textColor = .secondaryLabelColor
        help.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        help.preferredMaxLayoutWidth = 780

        let reset = NSButton(title: "Reset to Defaults", target: self, action: #selector(resetDefaults))
        reset.bezelStyle = .rounded

        let options = NSStackView(views: [landingRow, highlightCheckbox, clickCheckbox, backfillCheckbox])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 8

        let stack = NSStackView(views: [columns, options, help, reset])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            help.widthAnchor.constraint(equalTo: columns.widthAnchor),
        ])
        window?.contentView = container
        window?.setContentSize(container.fittingSize)
    }

    func refreshAll() {
        recorders.forEach { $0.refresh() }
        clickCheckbox.state = Prefs.clickAfterJump ? .on : .off
        backfillCheckbox.state = Prefs.fullScreenBackfill ? .on : .off
        highlightCheckbox.state = Prefs.highlightPointer ? .on : .off
        landingPopup.selectItem(at: PointerLanding.allCases.firstIndex(of: Prefs.pointerLanding) ?? 0)
    }

    @objc private func changeLanding(_ sender: NSPopUpButton) {
        Prefs.pointerLanding = PointerLanding.allCases[max(sender.indexOfSelectedItem, 0)]
        PointerMemory.shared.update()
    }

    @objc private func toggleHighlight(_ sender: NSButton) {
        Prefs.highlightPointer = sender.state == .on
    }

    @objc private func toggleClick(_ sender: NSButton) {
        Prefs.clickAfterJump = sender.state == .on
    }

    @objc private func toggleBackfill(_ sender: NSButton) {
        Prefs.fullScreenBackfill = sender.state == .on
    }

    @objc private func resetDefaults() {
        ShortcutRecorder.active?.stop()
        ShortcutStore.shared.resetToDefaults()
        HotKeyManager.shared.registerAll()
        refreshAll()
    }

    func show() {
        refreshAll()
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        ShortcutRecorder.active?.stop()
    }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    lazy var settings = SettingsWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let image = NSImage(systemSymbolName: "rectangle.on.rectangle",
                                   accessibilityDescription: "MouseHop") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "⇄"
            }
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        HotKeyManager.shared.installHandler()
        HotKeyManager.shared.registerAll()
        PointerMemory.shared.update()

        _ = isTrusted(prompt: true)   // asks for Accessibility access on first launch
    }

    private func shortcutLabel(_ id: String) -> String {
        ShortcutStore.shared.shortcuts[id].map { "   \($0.display)" } ?? ""
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for (i, id) in sortedDisplays().enumerated() where i < 9 {
            let b = CGDisplayBounds(id)
            let name = CGDisplayIsMain(id) != 0 ? "Display \(i + 1) (main)" : "Display \(i + 1)"
            let item = NSMenuItem(title: "\(name) – \(Int(b.width))×\(Int(b.height))\(shortcutLabel("display\(i + 1)"))",
                                  action: #selector(menuJump(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            menu.addItem(item)
        }
        let next = NSMenuItem(title: "Next display\(shortcutLabel("next"))",
                              action: #selector(menuNext), keyEquivalent: "")
        next.target = self
        menu.addItem(next)
        let previous = NSMenuItem(title: "Previous display\(shortcutLabel("previous"))",
                                  action: #selector(menuPrevious), keyEquivalent: "")
        previous.target = self
        menu.addItem(previous)
        let desktop = NSMenuItem(title: "Desktop on this display\(shortcutLabel("desktop"))",
                                 action: #selector(menuDesktop), keyEquivalent: "")
        desktop.target = self
        menu.addItem(desktop)
        menu.addItem(.separator())

        let moveMenu = NSMenu()
        for (i, _) in sortedDisplays().enumerated() where i < 9 {
            let item = NSMenuItem(title: "Display \(i + 1)\(shortcutLabel("moveWindow\(i + 1)"))",
                                  action: #selector(menuMoveWindow(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            moveMenu.addItem(item)
        }
        moveMenu.addItem(.separator())
        let backfill = NSMenuItem(title: "Show next full-screen app on the display left behind",
                                  action: #selector(toggleFullScreenBackfill), keyEquivalent: "")
        backfill.target = self
        backfill.state = Prefs.fullScreenBackfill ? .on : .off
        moveMenu.addItem(backfill)
        let moveItem = NSMenuItem(title: "Move focused window to", action: nil, keyEquivalent: "")
        moveItem.submenu = moveMenu
        menu.addItem(moveItem)
        let identify = NSMenuItem(title: "Identify Displays", action: #selector(identifyDisplays), keyEquivalent: "")
        identify.target = self
        menu.addItem(identify)
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        if !isTrusted(prompt: false) {
            let item = NSMenuItem(title: "Grant Accessibility access (needed to focus windows)…",
                                  action: #selector(openAccessibilitySettings), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        if #available(macOS 13.0, *) {
            let item = NSMenuItem(title: "Launch at login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
            item.target = self
            item.state = SMAppService.mainApp.status == .enabled ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit MouseHop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc func menuJump(_ sender: NSMenuItem) { jump(toIndex: sender.tag) }
    @objc func menuNext() { jump(by: 1) }
    @objc func menuPrevious() { jump(by: -1) }
    @objc func menuDesktop() { goToDesktop() }
    @objc func menuMoveWindow(_ sender: NSMenuItem) { moveFocusedWindow(toIndex: sender.tag) }
    @objc func identifyDisplays() { DisplayIdentifier.show() }
    @objc func toggleFullScreenBackfill() {
        Prefs.fullScreenBackfill.toggle()
        settings.refreshAll()
    }
    @objc func openSettings() { settings.show() }

    @objc func openAccessibilitySettings() {
        _ = isTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func toggleLaunchAtLogin() {
        guard #available(macOS 13.0, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("MouseHop: launch-at-login change failed: \(error)")
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
