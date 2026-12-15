// SilkRumble native side: two-motor rumble on macOS.
// Xbox controllers get their motor speeds directly (HID output report, like Windows):
// CoreHaptics can't reach the motors' full strength. Other controllers use CoreHaptics.
//
//   int32_t silkrumble_init(void)
//   void    silkrumble_set(float low, float high)   0..1 each (left / right handle)
//   void    silkrumble_stop(void)

import Foundation
import IOKit.hid
import GameController
import CoreHaptics

// Xbox Wireless Controller over Bluetooth: output report 0x03 =
// [0x03, enable, leftTrigger, rightTrigger, leftMotor, rightMotor, duration (10 ms), delay, loops]
// with motor speeds 0...100. Each report lasts 0.5 s and a held rumble is re-sent, so if
// the game dies without stopping, the controller goes quiet on its own within half a second.
// Over Bluetooth the controller can't take reports faster than about one per 50 ms (SDL
// waits the same), so changes in between are held and the latest values sent after the gap.
private final class XboxPad {
    let device: IOHIDDevice
    var sentLeft: UInt8 = 0, sentRight: UInt8 = 0
    var wantLeft: UInt8 = 0, wantRight: UInt8 = 0
    var sentAt = Date.distantPast
    var flushPending = false
    var failed = false
    static let minGap: TimeInterval = 0.05

    init(_ d: IOHIDDevice) { device = d }

    // Called on `queue`.
    func set(low: Float, high: Float, refresh: Bool = false) {
        wantLeft = UInt8(max(0, min(100, (low * 100).rounded())))
        wantRight = UInt8(max(0, min(100, (high * 100).rounded())))
        if !refresh && wantLeft == sentLeft && wantRight == sentRight { return }
        let wait = XboxPad.minGap - Date().timeIntervalSince(sentAt)
        if wait > 0 {
            if !flushPending {
                flushPending = true
                queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self = self else { return }
                    self.flushPending = false
                    if self.wantLeft != self.sentLeft || self.wantRight != self.sentRight { self.send() }
                }
            }
            return
        }
        send()
    }

    private func send() {
        let l = wantLeft, r = wantRight
        var report: [UInt8] = [0x03, 0x03, 0, 0, l, r, 50, 0, 0]  // both main motors, no triggers, 0.5 s
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x03, &report, report.count)
        if result == kIOReturnSuccess {
            sentLeft = l; sentRight = r; sentAt = Date()
        } else {
            print(String(format: "[SilkRumble] Xbox rumble report failed (0x%08x), using CoreHaptics", result))
            failed = true
        }
    }

    var active: Bool { sentLeft > 0 || sentRight > 0 }

    // Stop right now, ignoring the 50 ms gap (used when the game quits).
    func stopNow() {
        wantLeft = 0; wantRight = 0
        send()
    }
}

// Kept alive: releasing the manager closes the devices it opened.
private var hidManager: IOHIDManager?

private func findXboxPads() -> [XboxPad] {
    if let old = hidManager { IOHIDManagerClose(old, IOOptionBits(kIOHIDOptionsTypeNone)) }
    let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    hidManager = m
    IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 0x045E] as CFDictionary)  // Microsoft
    IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
    let devices = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>) ?? []
    return devices.compactMap { d in
        let page = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? 0
        let usage = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int ?? 0
        let transport = IOHIDDeviceGetProperty(d, kIOHIDTransportKey as CFString) as? String ?? ""
        guard page == kHIDPage_GenericDesktop, usage == kHIDUsage_GD_GamePad,
              transport.contains("Bluetooth"),
              IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return nil }
        return XboxPad(d)
    }
}

// One motor = one CoreHaptics engine. Controllers don't support the advanced player
// (makeAdvancedPlayer fails with NSCocoaErrorDomain 4097), so a plain player plays one
// long continuous event and the strength is changed live through intensityControl.
private final class Motor {
    let engine: CHHapticEngine
    var player: CHHapticPatternPlayer?
    var startedAt = Date.distantPast
    var engineStarted = false
    var current: Float = 0
    var failed = false
    static let eventLength: TimeInterval = 30

    init(engine: CHHapticEngine) { self.engine = engine }

    func invalidate() {
        player = nil
        engineStarted = false
        current = 0
    }

    func stop() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        current = 0
    }

    func set(_ value: Float) {
        let v = max(0, min(1, value))
        if v < 0.01 { if player != nil { stop() }; return }

        // Start a fresh event shortly before the current one runs out.
        let expiring = player != nil && Date().timeIntervalSince(startedAt) > Motor.eventLength - 2
        if player != nil && !expiring && abs(v - current) < 0.005 { return }

        do {
            if !engineStarted { try engine.start(); engineStarted = true }
            let intensity = [CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: v, relativeTime: 0)]
            if let p = player, !expiring {
                try p.sendParameters(intensity, atTime: CHHapticTimeImmediate)
            } else {
                try? player?.stop(atTime: CHHapticTimeImmediate)
                let event = CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                                 CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)],
                    relativeTime: 0, duration: Motor.eventLength)
                let p = try engine.makePlayer(with: CHHapticPattern(events: [event], parameters: []))
                try p.sendParameters(intensity, atTime: CHHapticTimeImmediate)
                try p.start(atTime: CHHapticTimeImmediate)
                player = p
                startedAt = Date()
            }
            current = v
        } catch {
            print("[SilkRumble] motor error (will rebuild): \(error)")
            invalidate()
            failed = true
        }
    }
}

// One controller: left/right handle motors, or a single motor if it can't split them.
private final class Rumbler {
    var motors: [Motor] = []
    var split = false

    init?(_ c: GCController) {
        guard let h = c.haptics else { return nil }
        let locs = h.supportedLocalities
        if locs.contains(.leftHandle) && locs.contains(.rightHandle),
           let l = Rumbler.motor(h, .leftHandle), let r = Rumbler.motor(h, .rightHandle) {
            motors = [l, r]
            split = true
        } else if let m = Rumbler.motor(h, .default) {
            motors = [m]
        } else {
            return nil
        }
    }

    private static func motor(_ h: GCDeviceHaptics, _ loc: GCHapticsLocality) -> Motor? {
        guard let engine = h.createEngine(withLocality: loc) else { return nil }
        let m = Motor(engine: engine)
        engine.stoppedHandler = { _ in queue.async { m.invalidate() } }
        engine.resetHandler = { queue.async { m.invalidate() } }
        return m
    }

    func set(low: Float, high: Float) {
        if split { motors[0].set(low); motors[1].set(high) } else { motors[0].set(max(low, high)) }
    }

    var broken: Bool { motors.contains { $0.failed } }
    func stop() { motors.forEach { $0.stop() } }
}

// Shared state, touched only on `queue`.
private let queue = DispatchQueue(label: "silkrumble.haptics")
private var rumblers: [ObjectIdentifier: Rumbler] = [:]
private var pads: [XboxPad] = []
private var refreshTimer: DispatchSourceTimer?
private var observers: [NSObjectProtocol] = []
private var initialized = false
private var lastRebuild = Date.distantPast

// New engines for every controller (after an error, or when the game becomes active:
// macOS only grants controller haptics to the frontmost app).
private func rebuildAll() {
    lastRebuild = Date()
    rumblers.values.forEach { $0.stop() }
    rumblers.removeAll()
    pads = findXboxPads()
    for c in GCController.controllers() where !(directXbox(c)) {
        if let r = Rumbler(c) { rumblers[ObjectIdentifier(c)] = r }
    }
}

// Xbox controllers are driven directly when we could open them.
private func directXbox(_ c: GCController) -> Bool {
    !pads.isEmpty && (c.vendorName ?? "").localizedCaseInsensitiveContains("xbox")
}

@_cdecl("silkrumble_init")
public func silkrumble_init() -> Int32 {
    queue.sync {
        if initialized { return }
        initialized = true
        if #available(macOS 11.3, *) { GCController.shouldMonitorBackgroundEvents = true }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: Notification.Name("NSApplicationDidBecomeActiveNotification"), object: nil, queue: nil) { _ in
            queue.asyncAfter(deadline: .now() + 0.3) { rebuildAll() }
        })
        observers.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: nil) { note in
            guard note.object is GCController else { return }
            queue.async { rebuildAll() }
        })
        observers.append(nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: nil) { note in
            guard let c = note.object as? GCController else { return }
            queue.async { rumblers.removeValue(forKey: ObjectIdentifier(c)) }
        })
        rebuildAll()
        // Stop the motors when the process exits, whatever the plugin managed to do.
        atexit { silkrumble_stop() }
        // Re-send held Xbox rumble before its 0.5 s report runs out.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.1, repeating: 0.1)
        t.setEventHandler {
            for p in pads where p.active && Date().timeIntervalSince(p.sentAt) > 0.3 {
                p.set(low: Float(p.sentLeft) / 100, high: Float(p.sentRight) / 100, refresh: true)
            }
        }
        t.resume()
        refreshTimer = t
    }
    return 1
}

@_cdecl("silkrumble_set")
public func silkrumble_set(_ low: Float, _ high: Float) {
    queue.async {
        // Pick up controllers we missed and rebuild failed engines (at most every 2 s).
        if ((rumblers.isEmpty && pads.isEmpty) || rumblers.values.contains { $0.broken } || pads.contains { $0.failed })
            && Date().timeIntervalSince(lastRebuild) > 2 {
            rebuildAll()
        }
        pads.forEach { $0.set(low: low, high: high) }
        if pads.contains(where: { $0.failed }) {
            // Direct path broke: drive everything through CoreHaptics until the next rebuild.
            pads.removeAll()
            for c in GCController.controllers() where rumblers[ObjectIdentifier(c)] == nil {
                if let r = Rumbler(c) { rumblers[ObjectIdentifier(c)] = r }
            }
        }
        rumblers.values.forEach { $0.set(low: low, high: high) }
    }
}

// Synchronous: when it returns, the stop has been sent (the game may be about to exit).
@_cdecl("silkrumble_stop")
public func silkrumble_stop() {
    queue.sync {
        pads.forEach { $0.stopNow() }
        rumblers.values.forEach { $0.stop() }
    }
}
