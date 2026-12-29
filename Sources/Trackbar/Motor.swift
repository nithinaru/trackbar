import AppKit

enum Tick { case edge, notch, firm }

// One native actuator per enumerated pad; use the ID on the routed gesture, never the default pad.
final class Motor {
    static let shared = Motor()
    var strength: Float = 0.7
    var onTick: ((Tick) -> Void)?
    private struct Actuator {
        let ref: CFTypeRef
        let shapes: [Tick: MT.Ref]
    }
    private let q = DispatchQueue(label: "ticks", qos: .userInteractive)
    private var motors: [UInt64: Actuator] = [:]
    private var activeID: UInt64?
    private var last: [UInt64: Double] = [:]
    private var fallbackID: UInt64?
    private var enabled: Set<UInt64> = []
    private let play = MT.sym("MTActuationActuate", (@convention(c) (MT.Ref, MT.Ref, UInt32, Float, Float) -> Int32).self)

    func open(_ devices: [PadDevice], disabled: Set<String>) -> Set<UInt64> {
        setEnabled(Set(devices.filter { !disabled.contains(String($0.id)) }.map(\.id)))
        // Public fallback addresses the default motor, so only use it if one built-in pad exists.
        fallbackID = devices.count == 1 && devices.first?.builtIn == true ? devices.first?.id : nil
        guard let create = MT.sym("MTActuatorCreateFromDeviceID", (@convention(c) (UInt64) -> Unmanaged<CFTypeRef>?).self),
              let open = MT.sym("MTActuatorOpen", (@convention(c) (CFTypeRef) -> Int32).self),
              let make = MT.sym("MTActuationCreateFromDictionary", (@convention(c) (CFDictionary, Int32) -> MT.Ref?).self), play != nil else { return [] }
        // Shapes are immutable after construction and shared across motors.
        var shapes: [Tick: MT.Ref] = [:]
        for (tick, amp, ms) in [(Tick.edge, 0.35, 3.0), (.notch, 0.6, 4.0), (.firm, 1.0, 6.0)] {
            let shape: [String: Any] = ["BaseWaveform": ["Type": "Gaussian", "Amplitude": amp, "DurationMS": ms], "Tones": [Any]()]
            shapes[tick] = make(shape as CFDictionary, 0)
        }
        guard shapes.count == 3 else { return [] }
        for device in devices {
            guard let ref = create(device.id)?.takeRetainedValue(), open(ref) == 0 else { continue }
            motors[device.id] = Actuator(ref: ref, shapes: shapes)
        }
        if devices.count == 1 { activeID = devices.first?.id }
        return Set(motors.keys)
    }

    func setEnabled(_ ids: Set<UInt64>) {
        enabled = ids
        if let id = activeID, !ids.contains(id) { activeID = nil }
    }

    func select(_ id: UInt64) { activeID = enabled.contains(id) ? id : nil }

    func tick(_ kind: Tick) {
        let t = now()
        guard let id = activeID, enabled.contains(id), kind == .firm || t - (last[id] ?? 0) > 0.014 else { return }
        last[id] = t
        onTick?(kind)
        guard strength > 0.01 else { return }
        guard let motor = motors[id], let shape = motor.shapes[kind], let play else {
            if fallbackID == id { NSHapticFeedbackManager.defaultPerformer.perform(kind == .firm ? .levelChange : .alignment, performanceTime: .now) }
            return
        }
        let level = strength
        q.async { _ = play(shape, Unmanaged.passUnretained(motor.ref).toOpaque(), 0, level, 0) }
    }
}
