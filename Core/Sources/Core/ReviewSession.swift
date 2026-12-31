/// Every rule about decisions, the deck, undo, the bin and the batch being deleted.
public struct ReviewSession: Sendable {
    /// What is saved. No entry means not reviewed.
    public private(set) var decisions: [String: Decision]
    /// Marked and in the library, newest first
    public private(set) var bin: [Item] = []
    /// Cards left in the open deck, the one to decide first
    public private(set) var deck: [Item] = []
    /// Batch handed to PhotoKit and not answered yet
    public private(set) var deleting: Set<String> = []

    private var snapshot = LibrarySnapshot()
    private var openMonth: Month.ID?
    /// Decided since the deck was opened, latest last. None of them had a decision before.
    private var history: [Item] = []

    public init(decisions: [String: Decision] = [:]) {
        self.decisions = decisions
    }

    public var months: [Month] { snapshot.months }

    /// False while the latest decision belongs to a running delete: PhotoKit may still delete that photo.
    public var canUndo: Bool { history.last.map { !deleting.contains($0.id) } ?? false }

    public func reviewedCount(in items: [Item]) -> Int {
        items.count { decisions[$0.id] != nil }
    }

    /// Fills the deck and clears the undo history.
    public mutating func openDeck(_ id: Month.ID) {
        openMonth = id
        history = []
        deck = []
        addNewCards()
    }

    /// Ignored unless `item` is `deck.first`, so a second tap on the same card can't decide the next one.
    public mutating func decide(_ decision: Decision, _ item: Item) {
        guard let card = deck.first, card.id == item.id else { return }
        deck.removeFirst()
        history.append(card)
        decisions[card.id] = decision
        if decision == .delete {
            bin.insert(card, at: bin.firstIndex { Item.newestFirst(card, $0) } ?? bin.endIndex)
        }
    }

    public mutating func undo() {
        guard canUndo, let card = history.popLast() else { return }
        decisions[card.id] = nil
        bin.removeAll { $0.id == card.id }
        deck.insert(card, at: 0)
    }

    /// Marked → kept. Ignored for a photo in the running batch: PhotoKit may still delete it.
    public mutating func rescue(_ item: Item) {
        guard decisions[item.id] == .delete, !deleting.contains(item.id) else { return }
        decisions[item.id] = .keep
        bin.removeAll { $0.id == item.id }
    }

    /// The whole bin; [] if it's empty or a delete is running.
    public mutating func beginDelete() -> [String] {
        guard deleting.isEmpty else { return [] }
        let batch = bin.map(\.id)
        deleting = Set(batch)
        return batch
    }

    public mutating func endDelete() {
        deleting = []
    }

    /// `deleted`: what PhotoKit says it deleted. Only pass it with a snapshot read after that answer.
    public mutating func update(_ snapshot: LibrarySnapshot, hasFullAccess: Bool, deleted: Set<String> = []) {
        self.snapshot = snapshot

        // The only place a decision is forgotten. Without full access a missing photo may only be deselected, and an empty
        // library may be PhotoKit failing to answer, so then only PhotoKit's own word counts. Keeps are never forgotten.
        let missingMeansGone = hasFullAccess && !snapshot.isEmpty
        decisions = decisions.filter { id, decision in
            decision == .keep || snapshot[id] != nil || !(missingMeansGone || deleted.contains(id))
        }

        bin = snapshot.months.flatMap { $0.items.filter { decisions[$0.id] == .delete } }
        history = history.compactMap { snapshot[$0.id] }
        deck = deck.compactMap { snapshot[$0.id] }
        addNewCards()
    }

    /// New cards go to the end, so the card under someone's finger never changes.
    private mutating func addNewCards() {
        guard let month = months.first(where: { $0.id == openMonth }) else { return }
        let shown = Set(deck.map(\.id))
        deck += month.items.filter { decisions[$0.id] == nil && !shown.contains($0.id) }
    }
}
