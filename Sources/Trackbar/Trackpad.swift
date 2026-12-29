import AppKit

// apple's private multitouch framework, loaded by hand
enum MT {
    typealias Ref = UnsafeMutableRawPointer
    typealias Frame = @convention(c) (Ref?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private static let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)

    static func sym<T>(_ name: String, _: T.Type) -> T? {
        guard let lib, let p = dlsym(lib, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
}

func now() -> Double { ProcessInfo.processInfo.systemUptime }

// touches come in ~121 times a sec on the framework's own thread. only strip ones reach the ui
final class Trackpad {
    static let shared = Trackpad()
    let lock = Lock()
    var strip = Strip()                          // behind the lock
    var onEvent: ((Strip.Event, Double, UInt64?) -> Void)?  // called on main, in routing order
    private var router = PadRouter()             // behind lock
    private var handles: [MT.Ref: PadDevice] = [:] // behind lock; only started devices
    private var lastDevice: UInt64?
    private var deviceList: CFArray?             // owns the borrowed handles
    private(set) var devices: [PadDevice] = []   // main thread

    private static func enumerate() -> (CFArray, [(PadDevice, MT.Ref)])? {
        guard let create = MT.sym("MTDeviceCreateList", (@convention(c) () -> Unmanaged<CFArray>?).self),
              let builtIn = MT.sym("MTDeviceIsBuiltIn", (@convention(c) (MT.Ref) -> Bool).self),
              let family = MT.sym("MTDeviceGetFamilyID", (@convention(c) (MT.Ref, UnsafeMutablePointer<Int32>) -> Int32).self),
              let dimensions = MT.sym("MTDeviceGetSensorDimensions", (@convention(c) (MT.Ref, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32).self),
              let getID = MT.sym("MTDeviceGetDeviceID", (@convention(c) (MT.Ref, UnsafeMutablePointer<UInt64>) -> Int32).self),
              let list = create()?.takeRetainedValue() else { return nil }
        var devices: [(PadDevice, MT.Ref)] = []
        for i in 0..<CFArrayGetCount(list) {
            guard let pointer = CFArrayGetValueAtIndex(list, i) else { continue }
            let handle = MT.Ref(mutating: pointer)
            var id: UInt64 = 0, f: Int32 = -1
            var rows: Int32 = 0, columns: Int32 = 0
            guard getID(handle, &id) == 0, dimensions(handle, &rows, &columns) == 0 else { continue }
            _ = family(handle, &f)
            devices.append((PadDevice(id: id, builtIn: builtIn(handle), family: f, rows: rows), handle))
        }
        return (list, devices)
    }

    static func reportDevices() -> Bool {
        guard let (list, devices) = enumerate() else { return false }
        return withExtendedLifetime(list) {
            let supported = devices.map { $0.0 }.filter(\.supported)
            for d in supported { print("\(d.title), family \(d.family)") }
            return !supported.isEmpty
        }
    }

    func open(disabled: Set<String>) -> Bool {
        guard let (list, found) = Self.enumerate(),
              let register = MT.sym("MTRegisterContactFrameCallback", (@convention(c) (MT.Ref, MT.Frame) -> Void).self),
              let unregister = MT.sym("MTUnregisterContactFrameCallback", (@convention(c) (MT.Ref, MT.Frame) -> Void).self),
              let start = MT.sym("MTDeviceStart", (@convention(c) (MT.Ref, Int32) -> Int32).self) else { return false }
        let callback: MT.Frame = { device, data, n, _, _ in
            Trackpad.shared.frame(device, data, Int(n)); return 0
        }
        deviceList = list
        for (device, handle) in found where device.supported {
            // No routing until capture has started on every supported device.
            lock.with { handles[handle] = device }
            register(handle, callback)
            if start(handle, 0) == 0 { devices.append(device) }
            else { lock.with { handles.removeValue(forKey: handle) }; unregister(handle, callback) }
        }
        guard !devices.isEmpty else { deviceList = nil; return false }
        setDisabled(disabled)
        // Refresh the existing connections on wake; restart app for newly connected hardware.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.restartCapture() }
        }
        return true
    }

    func setDisabled(_ disabled: Set<String>) {
        lock.with {
            let ids = Set(devices.filter { !disabled.contains(String($0.id)) }.map(\.id))
            if router.setEnabled(ids) || (lastDevice.map { !ids.contains($0) } ?? false) { cancel(at: now()) }
        }
    }

    private func restartCapture() {
        guard let stop = MT.sym("MTDeviceStop", (@convention(c) (MT.Ref) -> Int32).self),
              let start = MT.sym("MTDeviceStart", (@convention(c) (MT.Ref, Int32) -> Int32).self) else { return }
        let old = lock.with { () -> [MT.Ref: PadDevice] in
            let copy = handles; handles.removeAll(); router.reset(); cancel(at: now()); return copy
        }
        for (handle, device) in old {
            _ = stop(handle)
            lock.with { handles[handle] = device }
            if start(handle, 0) != 0 { lock.with { handles.removeValue(forKey: handle) } }
        }
    }

    // Called with lock held. Clear stale state, but keep the user's edge preferences.
    private func resetStrip() {
        let edge = strip.edge, bottom = strip.bottom
        strip = Strip(); strip.edge = edge; strip.bottom = bottom
    }
    private func cancel(at t: Double) {
        resetStrip(); lastDevice = nil
        DispatchQueue.main.async { self.onEvent?(.cancel, t, nil) }
    }

    private func frame(_ pointer: MT.Ref?, _ data: UnsafeMutableRawPointer?, _ n: Int) {
        guard let pointer, n >= 0, n <= 32 else { return }
        let fingers = UnsafeBufferPointer(start: data?.assumingMemoryBound(to: Finger.self), count: data == nil ? 0 : n)
        let t = now()
        lock.with {
            guard let device = handles[pointer] else { return }
            // Disabled pads only contribute a transient down/not-down bit for collision prevention.
            let route = router.frame(id: device.id, down: fingers.contains(where: \.down), at: t)
            switch route {
            case .ignore: return
            case .cancel: cancel(at: t); return
            case .begin:
                if lastDevice != device.id { resetStrip(); lastDevice = device.id }
            case .deliver: break
            }
            let typing = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 0.3
            guard let event = strip.frame(Array(fingers), at: t, typing: typing) else { return }
            // Enqueue while locked, preserving order across independent callback threads.
            DispatchQueue.main.async { self.onEvent?(event, t, device.id) }
        }
    }
}
