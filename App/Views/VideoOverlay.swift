import AVFoundation
import Core
import SwiftUI

/// What the card of a video shows over its still: the moving picture, the file size and the buttons.
struct VideoOverlay: View {
    let item: Item
    let isTop: Bool
    /// Flying off. The card then keeps its last picture, because going back to the still would show as a jump.
    let isLeaving: Bool
    /// The still couldn't be loaded, so there's only a symbol under this.
    let hasNoStill: Bool

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback = VideoPlayback()
    @State private var bytes: Int64? = nil
    /// Started with the play button, which is there only if videos don't start by themselves.
    @State private var isStarted = false

    /// Apple asks apps to follow the first setting, and to stop ongoing motion for the second.
    private var startsByItself: Bool { UIAccessibility.isVideoAutoplayEnabled && !reduceMotion }
    private var plays: Bool { isTop && scenePhase != .background && (startsByItself || isStarted) }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let player = playback.player {
                VideoPicture(player: player)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            VStack(spacing: 12) {
                if playback.hasProblem {
                    CardMessage(
                        text: "This video couldn't be loaded. It may be in iCloud: check your connection. You can still decide.",
                        identifier: "deck-video-error"
                    )
                } else if hasNoStill && !startsByItself && playback.player == nil {
                    CardMessage(
                        text: "This video's picture couldn't be loaded. You can still play it or decide.",
                        identifier: "deck-still-error"
                    )
                }
                HStack(spacing: 12) {
                    if let bytes {
                        Text(bytes.formatted(.byteCount(style: .file)))
                            .accessibilityIdentifier("deck-size")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.thickMaterial, in: .capsule)
                    }
                    Spacer(minLength: 0)
                    controls
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)    // any larger and it wouldn't fit beside the buttons
            }
            .padding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // The only place that starts a video, and by being cancelled the only one that stops it.
        .task(id: plays) {
            if plays {
                await playback.run(item, from: library)
            } else {
                isStarted = false
                if !isLeaving { playback.clear() }
            }
        }
        .task { bytes = await library.fileSize(of: item) }
    }

    @ViewBuilder private var controls: some View {
        if isTop && !startsByItself {
            CardButton(title: isStarted ? "Stop video" : "Play video", symbol: isStarted ? "stop.fill" : "play.fill") {
                isStarted.toggle()
            }
            .accessibilityIdentifier("deck-play")
        }
        if plays {
            if playback.player != nil {
                CardButton(
                    title: playback.isMuted ? "Turn sound on" : "Turn sound off",
                    symbol: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                ) {
                    playback.toggleSound()
                }
                .accessibilityIdentifier("deck-sound")
            } else if !playback.hasProblem {
                ProgressView()
                    .padding(14)
                    .background(.thickMaterial, in: .circle)
                    .accessibilityLabel("Loading video")
            }
        }
    }
}

private struct CardButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    @ScaledMetric(relativeTo: .title3) private var side: CGFloat = 52    // 44 points at the smallest text size

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: side, height: side)
                .background(.thickMaterial, in: .circle)
                .contentShape(.circle)
        }
        .accessibilityLabel(title)
    }
}

@MainActor @Observable
private final class VideoPlayback {
    private(set) var player: AVPlayer?
    private(set) var isMuted = true
    /// It can't be loaded, or hasn't come after 15 seconds.
    private(set) var hasProblem = false

    /// Loads the video and plays it, muted and from the beginning, until the task is cancelled.
    func run(_ item: Item, from library: PhotoLibrary) async {
        clear()
        await SoundSession.shared.turnOff()

        let deadline = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { hasProblem = true }
        }
        defer { deadline.cancel() }
        do {
            let playerItem = try await library.playerItem(for: item)
            try Task.checkCancellation()
            deadline.cancel()
            hasProblem = false

            let player = AVPlayer(playerItem: playerItem)
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.actionAtItemEnd = .none    // it goes on playing, so going back to the start is all a loop needs
            self.player = player
            let ends = NotificationCenter.default.notifications(
                named: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem
            )
            await withTaskCancellationHandler {
                player.play()
                for await _ in ends {
                    player.preventsDisplaySleepDuringVideoPlayback = false
                    await player.seek(to: .zero)
                }
            } onCancel: {
                player.pause()
            }
            await SoundSession.shared.turnOff()
        } catch {
            if !Task.isCancelled { hasProblem = true }
        }
    }

    /// Back to the still.
    func clear() {
        player = nil
        isMuted = true
        hasProblem = false
    }

    func toggleSound() {
        isMuted.toggle()
        // A phone call may have stopped it. Not when turning the sound off: that could stop music started in the meantime.
        if !isMuted { player?.play() }
        Task {
            if !isMuted { await SoundSession.shared.turnOn() }
            player?.isMuted = isMuted
        }
    }
}

/// The app's audio session. Its calls block, so they're made here and not on the main thread. If one fails, the video plays
/// anyway.
private actor SoundSession {
    static let shared = SoundSession()

    /// nil until the first video
    private var isOn: Bool?

    /// Lets other apps' music go on, also while a muted video plays.
    func turnOff() {
        guard isOn != false else { return }
        let session = AVAudioSession.sharedInstance()
        if isOn == true { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        try? session.setCategory(.ambient)
        isOn = false
    }

    /// Heard with the silent switch on, too. Other apps' music stops.
    func turnOn() {
        guard isOn != true else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback)
        try? session.setActive(true)
        isOn = true
    }
}

/// Fits the video into its space like the still below it, and is transparent until the first frame is ready.
private struct VideoPicture: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> LayerView {
        LayerView()
    }

    func updateUIView(_ view: LayerView, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
