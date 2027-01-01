import Core
import SwiftUI

/// The pile opened with `PhotoLibrary.openDeck`, one card at a time.
struct DeckView: View {
    private struct Card: Identifiable {
        let item: Item
        var depth = 0               // 0 is the top card
        var exit: Decision? = nil   // set while it flies off
        var id: Item.ID { item.id }
    }

    let pile: Pile
    let title: String
    let openBin: () -> Void

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    /// Decided cards still flying off. The session has already dropped them.
    @State private var leaving: [Card] = []
    /// The card Undo brought back, with the decision it had, so it comes in from the side it left on.
    @State private var returning: Card? = nil

    var body: some View {
        let deck = library.session.deck
        let top = deck.first
        VStack(spacing: 12) {
            Text("\(deck.count.formatted()) left")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .opacity(top == nil ? 0 : 1)
                .accessibilityIdentifier("deck-left")

            GeometryReader { area in
                // The cards behind stick out 12 points each at the bottom.
                let size = CGSize(width: area.size.width, height: max(0, area.size.height - 24))
                ZStack(alignment: .top) {
                    if top == nil { finished }
                    ForEach(cards(deck)) { card in
                        PhotoCard(item: card.item, depth: card.depth, exit: card.exit, size: size) { decision in
                            decide(decision, card.item)
                        }
                        .zIndex(card.exit == nil ? -Double(card.depth) : 1)
                        .transition(arrival(of: card))
                    }
                }
                .frame(width: area.size.width, height: area.size.height, alignment: .top)
            }

            HStack(spacing: 12) {
                DeckButton(title: "Delete", symbol: "trash", tint: .red) {
                    if let top { decide(.delete, top) }
                }
                .disabled(top == nil)
                .accessibilityHint("Marks it for deletion. Nothing is deleted until you confirm in the review bin.")
                .accessibilityIdentifier("deck-delete")

                DeckButton(title: "Undo", symbol: "arrow.uturn.backward", tint: .accentColor) { undo() }
                    .disabled(!library.session.canUndo)
                    .accessibilityHint("Brings back the last one.")
                    .accessibilityIdentifier("deck-undo")

                DeckButton(title: "Keep", symbol: "checkmark", tint: .green) {
                    if let top { decide(.keep, top) }
                }
                .disabled(top == nil)
                .accessibilityIdentifier("deck-keep")
            }
        }
        .padding()
        .saveFailedBanner()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // The system back button brings the swipe-back gesture with it, which on iOS 26 starts anywhere on the screen and
        // is the same movement as Keep.
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back", systemImage: "chevron.backward") { dismiss() }
                    .accessibilityIdentifier("deck-back")
            }
        }
    }

    @ViewBuilder private var finished: some View {
        if library.session.items(in: pile).isEmpty {
            ContentUnavailableView {
                Label {
                    Text(nothing)
                        .accessibilityIdentifier("deck-empty")
                } icon: {
                    Image(systemName: "photo.stack")
                }
            }
        } else {
            ContentUnavailableView {
                Label("All done", systemImage: "checkmark.circle")
            } description: {
                Text("There's nothing left to review here.")
                    .accessibilityIdentifier("deck-finished")
            } actions: {
                Button("Open Review Bin", action: openBin)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("deck-open-bin")
            }
        }
    }

    private var nothing: String {
        switch pile {
        case .month: "No photos"
        case .screenshots: "No screenshots"
        case .videos: "No videos"
        }
    }

    /// The next three, plus those flying off. A card keeps its id, and so its image and position, when it moves between them.
    private func cards(_ deck: [Item]) -> [Card] {
        let next = deck.prefix(3).enumerated().map { Card(item: $0.element, depth: $0.offset) }
        return next + leaving.filter { card in !next.contains { $0.id == card.id } }
    }

    private func decide(_ decision: Decision, _ item: Item) {
        guard library.session.deck.first?.id == item.id else { return }
        withAnimation(.easeOut(duration: 0.3)) {
            leaving.removeAll { $0.id == item.id }
            leaving.append(Card(item: item, exit: decision))
            library.decide(decision, item)
        } completion: {
            leaving.removeAll { $0.id == item.id }
        }
    }

    private func undo() {
        let before = library.session.decisions
        withAnimation(.easeOut(duration: 0.3)) {
            library.undo()
            returning = library.session.deck.first.map { Card(item: $0, exit: before[$0.id]) }
        }
    }

    private func arrival(of card: Card) -> AnyTransition {
        guard let returning, returning.id == card.id, let side = returning.exit else { return .identity }
        return reduceMotion ? .opacity : .offset(x: side == .delete ? -600 : 600)
    }
}

private struct PhotoCard: View {
    let item: Item
    let depth: Int
    let exit: Decision?
    let size: CGSize
    let decide: (Decision) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag = CGSize.zero
    @State private var hasNoPicture = false
    /// Turns false when the system cancels the drag too, which `onEnded` doesn't report.
    @GestureState private var isDragging = false

    private var isTop: Bool { depth == 0 && exit == nil }
    private var threshold: CGFloat { max(1, size.width * 0.35) }

    /// -1 is Delete, 1 is Keep. The label is solid exactly when letting go decides.
    private var lean: Double {
        switch exit {
        case .delete: -1
        case .keep: 1
        case nil: max(-1, min(1, Double(drag.width / threshold)))
        }
    }

    private var tilt: Angle { .degrees(reduceMotion ? 0 : lean * 6) }
    private var scale: CGFloat { 1 - CGFloat(depth) * 0.05 }
    private var isHeld: Bool { isDragging || exit != nil }

    private var shift: CGSize {
        guard let exit, !reduceMotion else {
            return CGSize(width: drag.width, height: drag.height + CGFloat(depth) * 12)
        }
        return CGSize(width: size.width * (exit == .delete ? -1.6 : 1.6), height: drag.height)
    }

    var body: some View {
        PhotoImage(item: item, fill: false, identifier: "deck-card", cardHasNoPicture: $hasNoPicture)
            .overlay {
                if item.kind == .video {
                    VideoOverlay(item: item, isTop: isTop, isLeaving: exit != nil, hasNoStill: hasNoPicture)
                }
            }
            .overlay(alignment: .topTrailing) { stamp("Delete", symbol: "trash", color: .red, opacity: -lean) }
            .overlay(alignment: .topLeading) { stamp("Keep", symbol: "checkmark", color: .green, opacity: lean) }
            .clipShape(.rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.separator).allowsHitTesting(false) }
            .frame(width: size.width, height: size.height)
            .scaleEffect(scale, anchor: .bottom)
            .rotationEffect(tilt, anchor: .bottom)
            .offset(shift)
            .opacity(reduceMotion && exit != nil ? 0 : 1)
            .allowsHitTesting(isTop)
            .accessibilityHidden(!isTop)
            .gesture(swipe)
            .onChange(of: isHeld) {
                guard !isHeld else { return }
                withAnimation(.spring(duration: 0.35, bounce: reduceMotion ? 0 : 0.3)) { drag = .zero }
            }
    }

    private var swipe: some Gesture {
        DragGesture()
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { drag = $0.translation }
            .onEnded { value in
                // Where the finger was heading: covers a slow drag past the threshold, a quick flick, and pulling back.
                let end = value.predictedEndTranslation.width
                guard abs(end) > threshold, end * value.translation.width > 0 else { return }
                decide(end < 0 ? .delete : .keep)
            }
    }

    private func stamp(_ title: String, symbol: String, color: Color, opacity: Double) -> some View {
        Label(title, systemImage: symbol)
            .font(.title2.bold())
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.thickMaterial, in: .capsule)
            .overlay { Capsule().strokeBorder(color, lineWidth: 3) }
            .padding()
            .opacity(max(0, opacity))
            .accessibilityHidden(true)
    }
}

private struct DeckButton: View {
    let title: String
    let symbol: String
    let tint: Color
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.title2)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 16))
        .tint(tint)
        .accessibilityLabel(title)
    }
}
