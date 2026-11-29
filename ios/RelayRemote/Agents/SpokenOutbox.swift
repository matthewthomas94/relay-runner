import Foundation

/// RR-557: spoken messages waiting for the Mac and their agent. A message is
/// sent once the connection is up and its agent can take it; until then the
/// chat shows it as pending. Each agent's messages go in the order spoken.
struct SpokenOutbox: Equatable {
    struct Item: Equatable, Identifiable {
        let id: UUID
        let agent: String
        let text: String
        let date: Date
    }

    private(set) var items: [Item] = []

    var agents: [String] {
        var seen: [String] = []
        for item in items where !seen.contains(item.agent) { seen.append(item.agent) }
        return seen
    }

    func pending(for agent: String) -> [Item] {
        items.filter { $0.agent == agent }
    }

    mutating func add(_ item: Item) {
        items.append(item)
    }

    /// Sends what can go now, oldest first. A message whose send fails stays,
    /// and so do the later ones for its agent, to keep their order.
    @discardableResult
    mutating func deliver(canReceive: (String) -> Bool, send: (Item) -> Bool) -> [Item] {
        var delivered: [Item] = []
        var blocked: Set<String> = []
        var kept: [Item] = []
        for item in items {
            if !blocked.contains(item.agent), canReceive(item.agent), send(item) {
                delivered.append(item)
            } else {
                blocked.insert(item.agent)
                kept.append(item)
            }
        }
        items = kept
        return delivered
    }
}
