import Foundation

// turns one finger into hovers, presses and drags. no ui or hardware in here so --check can test it
struct Hand {
    struct Zone { var range: ClosedRange<Double>; var drags: Bool }
    enum Out: Equatable { case show, hover(Int?), tick, press(Int, tapped: Bool), grab(Int), drag(Int, Double), drop(Int, cancelled: Bool), lift }

    static let rest = 0.08       // hold this long and the bar shows up
    static let grabAfter = 0.18  // pause this long on a slider to grab it
    static let sticky = 0.022    // how far past an edge you go before it lets go of the one you're on
    static let near = 0.09       // lift and tap about the same spot, and you get the one you were on

    private(set) var hover: Int?
    private(set) var grabbed: Int?
    private var kept: (i: Int, x: Double)?   // what you were on when you lifted
    private var touching = false, shown = false, wasShown = false, pressed = false
    private var t0 = 0.0, x0 = 0.0, x = 0.0, far = 0.0, stillX = 0.0, stillT = 0.0

    mutating func down(_ nx: Double, _ t: Double, shown up: Bool, _ zones: [Zone]) -> [Out] {
        touching = true; shown = up; wasShown = up; pressed = false; grabbed = nil
        t0 = t; x0 = nx; x = nx; far = 0; stillX = nx; stillT = t
        defer { kept = nil }
        guard up else { hover = nil; return [] }
        if let k = kept, zones.indices.contains(k.i), abs(nx - k.x) < Hand.near { hover = k.i } else { hover = Hand.zone(nx, nil, zones) }
        // bar's already up, so landing on a slider means you want it
        if let h = hover, zones[h].drags { grabbed = h; return [.show, .hover(h), .grab(h)] }
        return [.show, .hover(hover)]
    }

    mutating func move(_ nx: Double, _ t: Double, _ zones: [Zone]) -> [Out] {
        guard touching else { return [] }
        let dx = nx - x
        x = nx
        far = max(far, abs(nx - x0))
        if let g = grabbed { return dx == 0 ? [] : [.drag(g, dx)] }

        var out: [Out] = []
        if !shown {
            guard t - t0 >= Hand.rest else { return [] }
            shown = true
            hover = Hand.zone(nx, nil, zones)
            stillX = nx; stillT = t
            out = [.show, .hover(hover)]
        }
        // tapping near the one you were on: stay on it until you really move
        let z = wasShown && far < 0.03 ? hover : Hand.zone(nx, hover, zones)
        if z != hover { hover = z; out += [.hover(z), .tick] }
        if abs(nx - stillX) > 0.012 { stillX = nx; stillT = t }
        if let h = hover, zones[h].drags, t - stillT >= Hand.grabAfter { grabbed = h; out.append(.grab(h)) }
        return out
    }

    mutating func press(_ zones: [Zone]) -> [Out] {
        guard touching, shown, grabbed == nil, let h = hover, !zones[h].drags else { return [] }
        pressed = true
        return [.press(h, tapped: false)]
    }

    mutating func up(_ t: Double, cancelled: Bool, _ zones: [Zone]) -> [Out] {
        guard touching else { return [] }
        touching = false
        if let h = hover, shown, !cancelled { kept = (h, x) }
        defer { grabbed = nil; hover = nil }
        if let g = grabbed { return [.drop(g, cancelled: cancelled), .lift] }
        // a tap only counts if you could see what you were tapping
        if !cancelled, wasShown, !pressed, t - t0 < 0.3, far < 0.03, let h = hover, !zones[h].drags { return [.press(h, tapped: true), .lift] }
        return [.lift]
    }

    // the app switched under your finger. let go of whatever it was and find the new one
    mutating func swap(_ zones: [Zone]) -> Int? {
        grabbed = nil
        kept = nil
        stillX = .infinity
        hover = touching && shown ? Hand.zone(x, nil, zones) : nil
        return hover
    }

    // nearest zone, but you've got to get a bit past the edge to leave the one you're on
    static func zone(_ x: Double, _ old: Int?, _ zones: [Zone]) -> Int? {
        if let o = old, zones.indices.contains(o), x > zones[o].range.lowerBound - sticky, x < zones[o].range.upperBound + sticky { return o }
        return zones.indices.min { gap(x, zones[$0]) < gap(x, zones[$1]) }
    }
    private static func gap(_ x: Double, _ z: Zone) -> Double { max(z.range.lowerBound - x, x - z.range.upperBound, 0) }
}
