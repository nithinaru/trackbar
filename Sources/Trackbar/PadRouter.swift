import Foundation

// Pure arbitration; hardware and UI are deliberately not dependencies.
struct PadRouter {
    enum Route: Equatable { case ignore, begin, deliver, cancel }
    private(set) var owner: UInt64?
    private(set) var enabled: Set<UInt64> = []
    private var contacts: [UInt64: Double] = [:]
    private var blocked = false
    private let timeout = 0.25

    mutating func frame(id: UInt64, down: Bool, at t: Double) -> Route {
        let staleOwner = owner.map { t - (contacts[$0] ?? -.infinity) >= timeout } ?? false
        contacts = contacts.filter { t - $0.value < timeout }
        if down { contacts[id] = t } else { contacts.removeValue(forKey: id) }
        if staleOwner || (owner != nil && contacts.count > 1) {
            owner = nil; blocked = !contacts.isEmpty
            return .cancel
        }
        if blocked {
            if contacts.isEmpty { blocked = false }
            return .ignore
        }
        if let current = owner {
            guard id == current else { return .ignore }
            if !down { owner = nil }
            return .deliver
        }
        guard down else { return .ignore }
        guard contacts.count == 1, enabled.contains(id) else { blocked = true; return .ignore }
        owner = id
        return .begin
    }

    mutating func setEnabled(_ ids: Set<UInt64>) -> Bool {
        enabled = ids
        guard let current = owner, !ids.contains(current) else { return false }
        owner = nil; blocked = !contacts.isEmpty
        return true
    }

    mutating func reset() { owner = nil; contacts.removeAll(); blocked = false }
}
