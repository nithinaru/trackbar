import Foundation

struct PadDevice: Equatable {
    let id: UInt64
    let builtIn: Bool
    let family: Int32
    let rows: Int32
    var supported: Bool { rows >= 10 && (builtIn || (128...130).contains(family)) }
    var title: String { builtIn ? "Built-in" : "Magic Trackpad" }
}
