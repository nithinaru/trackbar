import AppKit
import Observation

// everything the bar draws. main thread only
@Observable final class Model {
    private(set) var bar: AppBar = .everywhere
    private(set) var zones = AppBar.everywhere.zones
    var visible = false
    var x = 0.5
    var hover: Int?
    var touching = false                // finger's down. hover sticks around a bit longer so you can tap it
    var grabbed: Int?
    var readings: [String: Reading] = [:]
    var pulses: [String: Int] = [:]     // bumps when pressed, drives the bounce
    var wheel = 0.0                     // how far the jog wheel has spun, for drawing
    @ObservationIgnored var posed = false   // --shot and --demo. draws, but never touches anything real

    @ObservationIgnored private var hand = Hand()
    @ObservationIgnored private var hiding: DispatchWorkItem?
    @ObservationIgnored private var polling: Timer?
    @ObservationIgnored private var linger = 0.8
    @ObservationIgnored private var spun = 0.0
    @ObservationIgnored private var lastNotch = 0
    @ObservationIgnored private var atEnd = false
    @ObservationIgnored private var heard = 0.0   // last time the trackpad said anything
    @ObservationIgnored private var pending: [String: Double] = [:]   // newest slider value not sent yet
    @ObservationIgnored var onShow: (Bool) -> Void = { _ in }

    func use(_ b: AppBar) {
        guard b.id != bar.id else { return }
        if grabbed != nil { drop(cancel: true) }
        bar = b
        zones = b.zones
        hover = hand.swap(zones)
        if visible { refresh() }
    }

    func handle(_ e: Strip.Event, _ t: Double) {
        heard = now()
        switch e {
        case .down(let nx):
            x = nx
            linger = 0.8   // long enough to lift and tap
            touching = true
            hiding?.cancel()
            if visible, !posed { Cursor.hide(true) }
            run(hand.down(nx, t, shown: visible, zones))
        case .move(let nx):
            if nx != x { x = nx }
            run(hand.move(nx, t, zones))
        case .up: run(hand.up(t, cancelled: false, zones))
        case .cancel: letGo()
        }
    }

    func press() { run(hand.press(zones)) }

    // sleep, lock, or anything else that means your finger's not really there anymore
    func letGo() {
        if touching { run(hand.up(now(), cancelled: true, zones)) }
        if visible { hide(after: 0) }
    }

    private func run(_ outs: [Hand.Out]) {
        for o in outs {
            switch o {
            case .show: show()
            case .hover(let h): hover = h
            case .tick: tick(.edge)
            case .press(let i, let tapped):
                let c = bar.controls[i]
                pulses[c.id, default: 0] += 1
                if tapped { tick(.firm) } else if !posed { Motor.shared.onTick?(.firm) }   // a real press already clicks by itself
                if c.onIcon != nil { readings[c.id, default: Reading()].on.toggle() }   // flip now, the refresh corrects it
                if !posed { Do.q.async(execute: c.run) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.refresh() }
                linger = 1.1   // you might want to press again
            case .grab(let i): grab(i)
            case .drag(let i, let dx): drag(i, dx)
            case .drop(_, let cancelled): drop(cancel: cancelled)
            case .lift:
                touching = false
                hide(after: linger)
            }
        }
    }

    private func tick(_ k: Tick) { if !posed { Motor.shared.tick(k) } }

    // --- show + hide ---
    private func show() {
        hiding?.cancel(); hiding = nil
        guard !visible else { return }
        onShow(true)
        visible = true
        if !posed { Cursor.hide(true); Trackpad.shared.lock.with { Trackpad.shared.strip.open = true } }
        refresh()
        polling?.invalidate()
        polling = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.touching, !self.posed, now() - self.heard > 1 { self.letGo() } else { self.refresh() }
        }
    }

    private func hide(after s: Double) {
        hiding?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hiding = nil
            self.polling?.invalidate()
            self.visible = false
            self.hover = nil
            if !self.posed { Cursor.hide(false); Trackpad.shared.lock.with { Trackpad.shared.strip.open = false } }
            self.onShow(false)
        }
        hiding = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    // --- values ---
    func refresh() {
        guard !posed else { return }
        let id = bar.id
        for c in bar.controls {
            guard let read = c.read else { continue }
            Do.q.async { [weak self] in
                let r = read()
                DispatchQueue.main.async {
                    guard let self, self.bar.id == id else { return }
                    // don't yank a slider out from under your finger
                    if let g = self.grabbed, self.bar.controls[g].id == c.id { return }
                    if self.readings[c.id] != r { self.readings[c.id] = r }
                }
            }
        }
    }

    private func grab(_ i: Int) {
        grabbed = i
        Trackpad.shared.lock.with { Trackpad.shared.strip.grabbed = true }
        tick(.notch)
        let r = readings[bar.controls[i].id] ?? Reading()
        atEnd = false
        switch bar.controls[i].kind {
        case .slider(let n): spun = r.value; lastNotch = Int((spun * Double(n)).rounded())
        case .song: spun = r.value; lastNotch = Int((spun * 40).rounded())
        case .picker: spun = Double(r.index) + 0.5; lastNotch = r.index
        case .jog: spun = 0; lastNotch = 0
        case .button: break
        }
    }

    private func drag(_ i: Int, _ dx: Double) {
        guard grabbed == i else { return }
        let c = bar.controls[i], w = zones[i].range.upperBound - zones[i].range.lowerBound
        var r = readings[c.id] ?? Reading()
        // relative, so grabbing it never makes the volume jump
        switch c.kind {
        case .slider(let n):
            slide(to: spun + dx / w, notches: n)
            r.value = spun
            send(c, spun)
        case .song:
            guard r.seconds > 0 else { return }
            slide(to: spun + dx / w, notches: 40)
            r.value = spun
        case .picker:
            guard !r.items.isEmpty else { return }
            let per = min(max(w / Double(r.items.count), 0.012), 0.05)
            spun = min(max(spun + dx / per, 0), Double(r.items.count) - 0.001)
            notch(Int(spun))
            r.index = lastNotch
        case .jog(let every):
            spun += dx / every
            wheel += dx
            let was = lastNotch
            notch(Int(spun.rounded()))
            let d = lastNotch - was
            if d != 0, !posed { Do.q.async { for _ in 0..<abs(d) { c.step(d.signum()) } } }
        case .button: return
        }
        if readings[c.id] != r { readings[c.id] = r }
    }

    private func slide(to v: Double, notches n: Int) {
        spun = min(max(v, 0), 1)
        // a proper thud when you hit the end, once
        let end = v <= 0 || v >= 1
        if end, !atEnd { tick(.firm); lastNotch = Int((spun * Double(n)).rounded()) }
        atEnd = end
        if !end { notch(Int((spun * Double(n)).rounded()), at: spun * Double(n)) }
    }

    private func notch(_ n: Int, at pos: Double? = nil) {
        guard n != lastNotch else { return }
        if let pos, abs(pos - Double(lastNotch)) < 0.6 { return }   // resting on an edge shouldn't rattle
        lastNotch = n
        tick(.notch)
    }

    private func drop(cancel: Bool) {
        guard let g = grabbed else { return }
        let c = bar.controls[g], r = readings[c.id] ?? Reading()
        grabbed = nil
        Trackpad.shared.lock.with { Trackpad.shared.strip.grabbed = false }
        guard !cancel, !posed else { return }
        if c.kind == .song, r.seconds > 0 { let v = r.value; Do.q.async { c.write(v) } }
        if c.kind == .picker, !r.items.isEmpty { tick(.firm); let i = r.index; Do.q.async { c.step(i) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.refresh() }
    }

    // only ever send the newest value, so a fast slide doesn't queue up
    private func send(_ c: Control, _ v: Double) {
        guard !posed else { return }
        let busy = pending[c.id] != nil
        pending[c.id] = v
        guard !busy else { return }
        flush(c)
    }
    private func flush(_ c: Control) {
        guard let v = pending[c.id] else { return }
        Do.q.async { [weak self] in
            c.write(v)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.pending[c.id] == v { self.pending[c.id] = nil } else { self.flush(c) }
            }
        }
    }

    // for --shot
    func pose(_ b: AppBar, _ r: [String: Reading], x: Double, hover: Int?, grabbed: Int?) {
        posed = true
        bar = b; zones = b.zones; readings = r
        self.x = x; self.hover = hover; self.grabbed = grabbed
        touching = hover != nil
    }
}
