import Foundation

// Trackbar --check: fake fingers through the real logic. no trackpad needed
enum Check {
    static func run() -> Bool {
        var ok = true
        func expect(_ yes: Bool, _ what: String) { print(yes ? "ok  " : "FAIL", what); if !yes { ok = false } }
        func f(_ id: Int32, _ x: Float, _ y: Float, vx: Float = 0) -> Finger {
            Finger(id: id, pad: MTReadout(pos: MTPoint(x: x, y: y), vel: MTPoint(x: vx, y: 0)), size: 0.8)
        }
        expect(MemoryLayout<Finger>.stride == 96, "finger is 96 bytes")

        // --- device groups and pure arbitration ---
        expect(PadDevice(id: 1, builtIn: true, family: 105, rows: 22).supported, "built-in supported")
        expect(PadDevice(id: 2, builtIn: false, family: 129, rows: 22).supported, "Magic Trackpad supported")
        expect(!PadDevice(id: 3, builtIn: false, family: 112, rows: 22).supported, "Magic Mouse excluded")
        expect(!PadDevice(id: 4, builtIn: false, family: 999, rows: 22).supported, "unknown external excluded")
        expect(!PadDevice(id: 5, builtIn: true, family: 105, rows: 2).supported, "built-in Touch Bar sensor excluded")
        var r = PadRouter(); _ = r.setEnabled([1, 2])
        expect(r.frame(id: 1, down: true, at: 1) == .begin, "start on internal")
        expect(r.frame(id: 2, down: false, at: 1.01) == .ignore, "idle other pad doesn't cancel")
        expect(r.frame(id: 1, down: true, at: 1.02) == .deliver, "continuation")
        expect(r.frame(id: 1, down: false, at: 1.03) == .deliver, "release")
        expect(r.frame(id: 2, down: true, at: 1.04) == .begin, "start on external")
        expect(r.frame(id: 1, down: true, at: 1.05) == .cancel, "simultaneous pads cancel")
        expect(r.owner == nil, "no ambiguous owner")
        expect(r.frame(id: 2, down: false, at: 1.06) == .ignore, "one pad lifting doesn't reactivate")
        expect(r.frame(id: 1, down: true, at: 1.07) == .ignore, "held second doesn't reactivate")
        expect(r.frame(id: 1, down: false, at: 1.08) == .ignore, "all lifted")
        expect(r.frame(id: 1, down: true, at: 1.09) == .begin, "new gesture after both lifted")
        expect(r.setEnabled([2]), "disabling active pad cancels")
        expect(r.frame(id: 1, down: true, at: 1.1) == .ignore, "disabled pad untouched")
        expect(r.frame(id: 2, down: true, at: 1.11) == .ignore, "disabled pad concurrent blocks capture")
        _ = r.frame(id: 1, down: false, at: 1.12); _ = r.frame(id: 2, down: false, at: 1.13)
        expect(r.frame(id: 2, down: true, at: 1.14) == .begin, "enabled external after lift")
        expect(r.frame(id: 1, down: true, at: 2.0) == .cancel, "stale active frames cancel")
        _ = r.frame(id: 1, down: false, at: 2.01)
        expect(r.frame(id: 2, down: true, at: 2.02) == .begin, "recover after stale capture and lift")

        // --- who owns the touch ---
        var s = Strip()
        expect(s.frame([f(1, 0.5, 0.9)], at: 1) == .down(0.5), "landing in the strip starts a touch")
        expect(s.holdsMoves(1) && s.holdsClicks(1), "and holds the cursor and clicks")
        _ = s.frame([f(1, 0.5, 0.9), f(2, 0.4, 0.4, vx: 1)], at: 1.4)
        expect(s.holdsMoves(1.4) && s.holdsClicks(1.4), "once you're in, a second finger can't move the cursor")
        _ = s.frame([f(1, 0.6, 0.9), f(2, 0.4, 0.4)], at: 1.6)
        expect(!s.holdsMoves(2.4), "lets go if frames stop")
        s = Strip(); _ = s.frame([f(1, 0.5, 0.9)], at: 1)
        expect(s.frame([f(1, 0.5, 0.6)], at: 1.1) == .cancel && !s.holdsMoves(1.3), "dragging down out of the strip gives the cursor back")
        s = Strip(); _ = s.frame([f(1, 0.5, 0.9)], at: 1); _ = s.frame([f(1, 0.6, 0.88)], at: 1.1)
        expect(s.frame([f(1, 0.7, 0.4)], at: 1.6) != .cancel && s.holdsMoves(1.6), "sliding then drifting way below the strip keeps the cursor still")
        s = Strip(); _ = s.frame([f(1, 0.5, 0.9)], at: 1); _ = s.frame([f(1, 0.5, 0.9)], at: 2)
        expect(s.frame([f(1, 0.5, 0.6)], at: 2.1) == .cancel, "resting then dragging straight down is mousing")
        s = Strip(); s.open = true
        expect(s.frame([f(1, 0.5, 0.7)], at: 1) == .down(0.5) && s.holdsMoves(1), "landing a bit low counts while the bar's up")
        s = Strip(); s.open = true
        expect(s.frame([f(1, 0.4, 0.7), f(2, 0.6, 0.7)], at: 1) == nil, "but two fingers still scroll")
        s = Strip(); _ = s.frame([f(1, 0.5, 0.9)], at: 1); s.grabbed = true
        expect(s.frame([f(1, 0.5, 0.6)], at: 1.1) == .move(0.5), "unless you're holding a slider")
        s = Strip(); _ = s.frame([f(3, 0.5, 0.6)], at: 1)
        expect(s.frame([f(3, 0.5, 0.95)], at: 1.1) == nil && !s.holdsMoves(1.1), "sliding up from below never triggers")
        s = Strip()
        expect(s.frame([f(4, 0.5, 0.95)], at: 1, typing: true) == nil, "ignored while typing")
        s = Strip(); _ = s.frame([f(1, 0.5, 0.9)], at: 1)
        expect(s.frame([], at: 1.1) == .up, "lifting ends it")

        // --- scrolling never wakes it ---
        s = Strip()
        expect(s.frame([f(1, 0.4, 0.9), f(2, 0.6, 0.92)], at: 1) == nil && !s.holdsClicks(1), "two fingers landing in the strip is a scroll")
        s = Strip(); _ = s.frame([f(1, 0.4, 0.9)], at: 1)
        expect(s.frame([f(1, 0.4, 0.9), f(2, 0.6, 0.7)], at: 1.05) == .cancel && !s.holdsClicks(1.05), "so is a second finger right behind the first")
        expect(s.frame([f(1, 0.4, 0.95)], at: 1.3) == nil, "and the one left over doesn't count")
        s = Strip(); _ = s.frame([f(2, 0.6, 0.7)], at: 1)
        expect(s.frame([f(1, 0.4, 0.9), f(2, 0.6, 0.7)], at: 1.05) == nil, "or the top finger landing second")
        s = Strip(); _ = s.frame([f(1, 0.4, 0.85)], at: 1)
        expect(s.frame([f(1, 0.41, 0.92)], at: 1.05) == .cancel, "or one that goes straight up")
        s = Strip(); _ = s.frame([f(9, 0.5, 0.02)], at: 1)
        expect(s.frame([f(9, 0.5, 0.02), f(1, 0.4, 0.9)], at: 2).map { if case .down = $0 { true } else { false } } == true, "a thumb parked at the bottom is fine")
        s = Strip(); _ = s.frame([f(1, 0.4, 0.9)], at: 1)
        expect(s.frame([f(1, 0.5, 0.91)], at: 1.05) != .cancel, "sliding sideways still works")

        // --- strip on the bottom edge ---
        s = Strip(); s.bottom = true
        expect(s.frame([f(1, 0.5, 0.05)], at: 1) == nil && !s.holdsClicks(1), "bottom: a thumb landing can still click")
        expect(s.frame([f(1, 0.5, 0.05)], at: 1.1) == nil, "bottom: a quick rest doesn't open it")
        expect(s.frame([f(1, 0.6, 0.05)], at: 1.15) != nil && s.holdsMoves(1.15) && s.holdsClicks(1.15), "bottom: sliding does, and holds the cursor")
        expect(s.frame([], at: 1.2) == .up && s.holdsMoves(1.25), "bottom: no cursor jump as you lift")
        s = Strip(); s.bottom = true; _ = s.frame([f(1, 0.5, 0.05)], at: 1); _ = s.frame([f(1, 0.5, 0.05)], at: 1.5)
        expect(s.frame([f(1, 0.5, 0.05), f(2, 0.5, 0.6, vx: 1)], at: 1.6) == .cancel && !s.holdsMoves(1.6), "bottom: resting your thumb while pointing works")
        s = Strip(); s.bottom = true; _ = s.frame([f(2, 0.5, 0.6)], at: 1)
        expect(s.frame([f(2, 0.5, 0.6), f(1, 0.5, 0.05)], at: 2) == nil && !s.holdsClicks(2), "bottom: thumb clicks while pointing go through")
        s = Strip(); s.bottom = true
        expect(s.frame([f(1, 0.5, 0.95)], at: 1) == nil && s.frame([f(1, 0.7, 0.95)], at: 1.5) == nil, "bottom: the top edge is just trackpad")
        s = Strip(); s.bottom = true; s.open = true
        expect({ if case .down = s.frame([f(1, 0.5, 0.05)], at: 1) { true } else { false } }() && s.holdsClicks(1), "bottom: tapping while it's open counts right away")

        // --- what the finger means --- button, slider, button
        let z = [Hand.Zone(range: 0.0...0.2, drags: false), Hand.Zone(range: 0.22...0.7, drags: true), Hand.Zone(range: 0.72...1, drags: false)]
        var h = Hand()
        expect(h.down(0.1, 0, shown: false, z).isEmpty && h.move(0.1, 0.05, z).isEmpty, "nothing before 80 ms")
        expect(h.move(0.1, 0.09, z) == [.show, .hover(0)], "resting shows the bar")
        expect(h.move(0.3, 0.12, z) == [.hover(1), .tick], "crossing an edge ticks once")
        expect(h.move(0.215, 0.14, z).isEmpty, "wobbling on the edge doesn't")
        _ = h.move(0.4, 0.2, z)
        expect(h.move(0.4, 0.39, z) == [.grab(1)], "pausing on a slider grabs it")
        expect(h.move(0.9, 0.5, z) == [.drag(1, 0.5)], "and it keeps the finger past its edge")
        expect(h.up(0.6, cancelled: false, z) == [.drop(1, cancelled: false), .lift], "lifting drops it")
        h = Hand(); _ = h.down(0.4, 0, shown: true, z)
        expect(h.up(0.1, cancelled: true, z) == [.drop(1, cancelled: true), .lift], "cancelling a grabbed slider cannot commit its pending action")
        h = Hand(); _ = h.down(0.1, 0, shown: false, z)
        expect(h.up(0.05, cancelled: false, z) == [.lift], "a tap you couldn't see does nothing")
        h = Hand(); _ = h.down(0.1, 0, shown: true, z)
        expect(h.up(0.1, cancelled: false, z) == [.press(0, tapped: true), .lift], "a tap on a visible button presses it")
        h = Hand(); _ = h.down(0.1, 0, shown: true, z)
        expect(h.press(z) == [.press(0, tapped: false)] && h.up(0.1, cancelled: false, z) == [.lift], "a hard press fires once, not twice")
        // slide to it, lift, tap roughly there
        h = Hand(); _ = h.down(0.8, 0, shown: false, z); _ = h.move(0.75, 0.1, z); _ = h.up(0.3, cancelled: false, z)
        expect(h.down(0.68, 0.6, shown: true, z) == [.show, .hover(2)] && h.move(0.675, 0.65, z).isEmpty && h.up(0.7, cancelled: false, z) == [.press(2, tapped: true), .lift], "a sloppy second tap still hits the one you were on")
        h = Hand()
        expect(h.down(0.4, 0, shown: true, z) == [.show, .hover(1), .grab(1)], "landing on a visible slider grabs it")

        h = Hand(); _ = h.down(0.4, 0, shown: true, z)
        expect(h.swap([z[0]]) == 0 && h.move(0.5, 0.1, [z[0]]).isEmpty && h.up(0.2, cancelled: false, [z[0]]) == [.lift], "switching apps mid-touch lets go cleanly")

        // --- bars ---
        for b in AppBar.all {
            let zs = b.zones
            let tidy = zip(zs, zs.dropFirst()).allSatisfy { $0.range.upperBound < $1.range.lowerBound } && zs.last!.range.upperBound < 1
            let min = zs.map { ($0.range.upperBound - $0.range.lowerBound) * AppBar.size.width }.min()!
            expect(tidy && min >= 28 && Set(b.controls.map(\.id)).count == b.controls.count, "\(b.name) bar fits, smallest control \(Int(min)) pt")
        }
        expect(AppBar.for("com.spotify.client", off: [])?.id == "Spotify" && AppBar.for("x.y", off: [])?.id == "Everywhere" && AppBar.for("com.spotify.client", off: ["Spotify"]) == nil, "right bar for the app")
        print(String(format: "this mac: volume %.2f, muted %@, brightness %.2f", Do.volume, Do.muted ? "yes" : "no", Do.brightness))
        return ok
    }
}
