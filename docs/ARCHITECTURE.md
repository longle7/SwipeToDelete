# Architecture

How the app works, the Swift signatures its parts share, the saved file, and what happens when something fails.

## Parts

| Part | Does | Written by |
|---|---|---|
| `Core/Sources/Core/LibrarySnapshot.swift` | `Item`, `Month`, `Pile`, `LibrarySnapshot`: one reading of the photo library, sorted into piles | backend |
| `Core/Sources/Core/ReviewSession.swift` | Every rule about decisions, the deck, undo, the bin and the batch being deleted | backend |
| `Core/Sources/Core/ProgressFile.swift` | Reads and writes the saved decisions | backend |
| `App/PhotoLibrary.swift` | `PhotoLibrary`: the one object the screens use. Holds the session, saves it, and makes every PhotoKit call | backend |
| `App/SwipeToDeleteApp.swift` | Creates one `PhotoLibrary` in `@State` and passes it on with `.environment` | frontend |
| `App/Views/` | Home, deck, bin, and the player and sound of a video card | frontend |

- A swipe goes view → `PhotoLibrary.decide` → `ReviewSession` (in memory) → save. It never touches PhotoKit.
- A library change goes PhotoKit → new `LibrarySnapshot`, built in the background → `ReviewSession.update` on the main actor.

## Piles

| Item | Its month | Screenshots | Videos |
|---|---|---|---|
| Photo | Yes | | |
| Screenshot | Yes | Yes | |
| Video, including screen recordings | | | Yes |

One snapshot holds every item once and knows which piles it's in. Decisions belong to an item's `localIdentifier`, not to a
pile, so all its piles share one decision. Counts are worked out from the decisions each time, and the bin lists items, not
piles. So a screenshot decided, undone or rescued in one place changes everywhere, and is in the bin once.

An open deck belongs to a pile. Only one is open at a time, and opening one clears the undo history.

## Shared signatures

### Core, written by backend

```swift
public enum Decision: String, Codable, Sendable { case keep, delete }   // exists already

public struct Item: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case photo, screenshot, video }

    public let id: String            // PHAsset.localIdentifier
    public let created: Date?
    public let kind: Kind
    public init(id: String, created: Date?, kind: Kind = .photo)
}

public struct Month: Identifiable, Sendable {
    public let id: String            // "2026-12", or "undated"
    public let start: Date?          // first moment of the month; nil for "undated"
    public let items: [Item]         // newest first; photos and screenshots, never videos
}

public enum Pile: Hashable, Sendable { case month(Month.ID), screenshots, videos }

public struct LibrarySnapshot: Sendable {
    public init(_ items: [Item] = [], calendar: Calendar = .current)    // sorts and groups: call it off the main thread
    public var isEmpty: Bool { get }                    // no item of any kind
    public subscript(id: String) -> Item? { get }       // any kind
    public let months: [Month]                          // newest first, "undated" last
    public func items(in pile: Pile) -> [Item]          // newest first; [] for an unknown month
}

public struct ReviewSession: Sendable {
    public init(decisions: [String: Decision] = [:])

    public private(set) var decisions: [String: Decision]   // what is saved
    public var months: [Month] { get }
    public func items(in pile: Pile) -> [Item]
    public private(set) var bin: [Item]                     // marked and in the library, every kind, newest first
    public private(set) var deck: [Item]                    // cards left in the open deck, the one to decide first
    public private(set) var deleting: Set<String>           // batch handed to PhotoKit and not answered yet
    public var canUndo: Bool { get }
    public func reviewedCount(in items: [Item]) -> Int

    public mutating func openDeck(_ pile: Pile)             // fills the deck and clears the undo history
    public mutating func decide(_ decision: Decision, _ item: Item)   // ignored unless item is deck.first
    public mutating func undo()
    public mutating func rescue(_ item: Item)               // marked → kept
    public mutating func beginDelete() -> [String]          // the whole bin; [] if it's empty or a delete is running
    public mutating func endDelete()
    public mutating func update(_ snapshot: LibrarySnapshot, hasFullAccess: Bool, deleted: Set<String> = [])
}

public struct ProgressFile: Sendable {
    public init(url: URL)
    public func load() throws -> [String: Decision]?        // see "Saved progress"
    public func save(_ decisions: [String: Decision]) throws   // blocking and atomic: call it off the main thread
}
```

### `PhotoLibrary`, written by backend

```swift
@MainActor @Observable
final class PhotoLibrary {
    enum Access { case notAsked, denied, limited, full }    // denied includes restricted
    enum DeletePhase { case idle, waiting, unanswered }
    enum DeleteProblem: Equatable { case notSaved, failed(code: String) }   // code: "PHPhotosErrorDomain 3301"

    init()                                                  // doesn't read the saved progress; refresh() does

    private(set) var session: ReviewSession
    private(set) var access: Access
    private(set) var isLoaded: Bool                         // false until the progress and the library have been read
    private(set) var saveFailed: Bool                       // the latest choices aren't on disk; while !isLoaded: progress can't be read
    private(set) var deletePhase: DeletePhase
    var deleteProblem: DeleteProblem?                       // the view sets nil when its alert closes
    var progressWasUnreadable: Bool                         // the view sets false when its alert closes

    func refresh() async                                    // loads the progress, asks for access if never asked, reads the library
    func selectMorePhotos()                                 // Apple's picker for limited access

    func openDeck(_ pile: Pile)
    func decide(_ decision: Decision, _ item: Item)
    func undo()
    func rescue(_ item: Item)
    func deleteMarked()                                     // returns at once; watch deletePhase

    func images(for item: Item, pixels: CGSize, fill: Bool) -> AsyncThrowingStream<UIImage, Error>   // a video's still too
    func playerItem(for item: Item) async throws -> AVPlayerItem   // see "Videos"
    func fileSize(of item: Item) async -> Int64?                   // bytes; nil if unknown, never 0; nil for photos
}
```

Only loading throws to a view: `images` and `playerItem`. Views read `session` and never change it directly.

### `App/Views/Shared.swift`, written by frontend

```swift
func itemCount(_ items: [Item]) -> String   // "1 photo", "3 videos", "2 photos and 1 video", "0 items"
```

## Saved progress

`Application Support/progress.json`:

```json
{"decisions": {"8A1C…/L0/001": "delete", "77F0…/L0/001": "keep"}}
```

No entry means not reviewed. The outer object leaves room for more keys later. Nothing else is saved: undo history, the open
deck and a running delete last only while the app runs.

**Speed.** At 50,000 decisions the file is 2.7 MB. Measured with Swift 6.2 on Linux on a PC: about 0.15 s to save, 0.13–0.22 s
to load, 0.002 s for a swipe in memory. So:
- Every change starts a background save of the whole file. If one is already running, one more follows with the newest state;
  saves never overlap or run out of order. A crash can lose the last swipe or two, and those photos just come up again.
- A failed save sets `saveFailed`. Because each save writes everything, the next one that works repairs it.
- Loading runs at the start of `refresh()`, not in `init()`: iOS may start the app before the first unlock after a restart, when
  the file is locked. It succeeds once per launch, in one step on the main actor. Until then the library isn't read, so nothing
  can be decided, and nothing is saved. So choices never overwrite a file that hasn't been read, and loading never replaces
  choices.
- Limit: every swipe rewrites the file. If that proves too much on a real library, append single decisions to a log instead.

**Unreadable file.** `load()` returns:

| Situation | Result |
|---|---|
| No file yet (only a "no such file" error counts) | `[:]` |
| Can be read but not decoded | Renames it to `progress-unreadable-<unix time>.json` and returns `nil`. The app starts with no decisions and sets `progressWasUnreadable` |
| Can't be read right now, or is damaged and can't be renamed | Throws and leaves the file in place. `isLoaded` stays false, `saveFailed` is set and nothing is saved. The next `refresh()` tries again |

## When a decision may be forgotten

An item missing from a snapshot leaves the deck, bin, counts and undo history at once. Its saved decision stays, unless it's a
**delete mark** and one of these holds:
1. PhotoKit answered that the delete succeeded, the item was in that batch, and a snapshot read afterwards doesn't have it.
2. The app has full access and the snapshot isn't empty. The item was then deleted elsewhere or hidden.

Rule 2 stops an item recovered from Recently Deleted from coming back already marked. It never applies with limited access,
where a missing item may only be deselected. The empty check covers PhotoKit failing to answer. **Keep decisions are never
forgotten.** Both rules live in `ReviewSession.update`;
`PhotoLibrary` saves afterwards if `decisions` changed.

A snapshot must therefore contain every kind of item that can be marked. Photos, screenshots and videos all come from **one
fetch**. With one fetch per kind, a fetch that failed and came back empty would look as if everything of that kind had been
deleted, and its marks would be forgotten.

## Reading the library

- One `PHAsset.fetchAssets(with:)`, default options, sorted by `creationDate`. That leaves out hidden items, shared albums and
  items synced from a computer, which can't be deleted.
- `mediaType` `.video` is a video. `.image` is a screenshot if `mediaSubtypes` contains `.photoScreenshot`, otherwise a photo.
  Anything else is skipped. No other detail is read here, file sizes least of all: they need a lookup per item.
- Fetching, reading changes and building the snapshot happen on one private serial queue. Results reach the main actor in the
  same order, so an older reading never replaces a newer one.
- The change observer is registered once, after access is granted. Its callback only hops to that queue. If
  `changeDetails(for:)` is nil, nothing happens. Otherwise the snapshot is rebuilt whole from `fetchResultAfterChanges`; changes
  that arrive during a rebuild share the next one. There's no incremental patching: grouping 50,000 items takes about 0.1 s in
  the background, and swipes don't cause library changes.
- Home calls `refresh()` each time the scene becomes active, which also picks up changed access. Overlapping calls are harmless.
- **No creation date:** those photos form the month `undated`, shown last as "No date". Undated videos end the Videos pile.
- Months use the phone's current time zone. Travelling can move a photo to the next month, but its decision goes with it.
- **An open deck keeps its order.** New items join at the end, so the card under someone's finger never changes. An item that
  disappears leaves the deck.

## Deleting

One batch holds photos and videos together: `deleteAssets` takes both, and Apple asks once. `deleteMarked()`:
1. `beginDelete()` fixes the batch. It returns `[]` while a delete is running, which is what prevents a second one. `deletePhase`
   becomes `.waiting`.
2. If the last save failed, start another. Then wait for any running save. If it failed: `endDelete()`, `.idle`,
   `deleteProblem = .notSaved`. PhotoKit isn't called. Marks already on disk aren't written again, so a full iPhone can still
   delete them.
3. Fetch the batch's assets and call `performChanges` with `deleteAssets` once. If none exist any more, skip to step 5.
4. After **30 seconds** without an answer and the new reading that follows it, `deletePhase` becomes `.unanswered`. Nothing is
   cancelled.
5. On an answer, early or late, read a new snapshot. Then in one step on the main actor: `update` (with `deleted:` only if the
   answer was success, and only the items that were found and handed to PhotoKit), `endDelete()`, `.idle`. The message
   disappears by itself.

| Answer | Shown | Marks |
|---|---|---|
| Success | The bin without the items that are gone | Only those are removed |
| `PHPhotosError.userCancelled` | Nothing | All kept |
| Any other error, or no success | "Photos couldn't delete these", with the code | All kept |
| None after 30 s | The message below. The rest of the app works | All kept |

> **Photos hasn't answered yet.** If its question is still on screen, answer it. If not, close and reopen this app, or restart
> your iPhone. Everything you marked is saved.

While a batch is in `deleting`, its items can't be rescued or undone, because PhotoKit may still delete them. New ones can be
marked and join the bin, but its Delete button stays off until the answer or a restart. After a restart the bin shows the marked
items still in the library.

## Images

`images(for:pixels:fill:)` yields a quick low-quality image if there is one, then the full one, and ends. It throws if the full
image can't be loaded. It uses `.opportunistic` delivery with network access on, so iCloud-only photos download. The asset is
looked up off the main thread. Ending the stream's task cancels the request, so `.task(id: item.id)` is all a view needs. For a
video, the same call gives a still.

| | Deck card | Bin cell |
|---|---|---|
| `pixels` | Card size × `displayScale` | Cell size × `displayScale` |
| `fill` | `false` | `true` |
| Preloading | The deck draws `session.deck.prefix(3)`, so the next two load behind the top card | None; `LazyVGrid` |
| When it throws | Photo: keep the low-quality image if there is one, and say the full photo couldn't be loaded. Video: say nothing, see "Videos" | Placeholder symbol |
| Memory | Three images at most | Set the image to nil in `onDisappear`: a lazy grid may keep the cells it made |

An item can always be decided, whether its image or video is loading, failed or never arrives.

## Videos

**The card owns its player.** It asks for one only while it's the top card, the app isn't in the background, and videos start by
themselves or Play was tapped, in one `.task(id:)` on that condition. That task makes the player, plays it, and pauses it the
moment it's cancelled. SwiftUI cancels it when the card is decided, another card comes on top (Undo), the card leaves the deck,
or the deck closes, so every way of stopping is one piece of code. A decided card keeps its last picture while it flies off. A
card behind the top one shows only its still: no player, no sound, and no request for the video. Its still may come from iCloud.

- **Always muted at first:** each time a card becomes the top one, it gets a new `AVPlayer` with `isMuted = true`, starting at
  the beginning. After the `await` for the player item, check for cancellation before playing.
- **Picture:** an `AVPlayerLayer` in a small `UIViewRepresentable`, over the still and with hit testing off. Not `VideoPlayer`:
  its controls would catch the swipes.
- **Loops:** at `didPlayToEndTimeNotification` it goes back to the start. `actionAtItemEnd = .none` keeps it playing, so nothing
  calls `play()` after a stop. From then on `preventsDisplaySleepDuringVideoPlayback` is false, so an iPhone left on the table
  still locks.
- `allowsExternalPlayback = false`, so someone mirroring their screen doesn't send the video itself to the TV.

`playerItem(for:)` allows network access, with `.automatic` delivery. It throws if PhotoKit gives no item, or if
`item.asset.load(.isPlayable)` is false or throws. Cancelling the calling task cancels the request and throws
`CancellationError` at once, even if PhotoKit never answers. Use a stream, as `images` does: ending it twice is harmless, and
resuming a continuation twice crashes. The `isPlayable` check runs inside the stream too, because it may not stop when cancelled.

| State | Card |
|---|---|
| Videos don't start by themselves: Reduce Motion is on, or Auto-Play Video Previews is off | The still, with a Play button that becomes Stop. Nothing is requested before the tap |
| Waiting for the player item | The still, with a progress indicator |
| Playing | The video, with the sound button |
| It throws, and the task wasn't cancelled | The still, if there is one, and "This video couldn't be loaded. It may be in iCloud: check your connection. You can still decide." No sound button |
| No answer after 15 seconds | The same message, but it goes on waiting. If the video comes after all, the message goes and it plays |
| The connection drops halfway | The picture stops |

**Sound.** By default a playing video stops the music in other apps, even when it's muted, because it starts the app's audio
session. So:

| When | Audio session |
|---|---|
| Before a card plays | If sound was on: `setActive(false, options: .notifyOthersOnDeactivation)`, which lets the music go on. Then `.ambient`, which mixes with other apps |
| Sound turned on | `.playback`, then active. It's heard with the silent switch on, and other apps' music stops |
| Sound turned off | Unchanged, the player is only muted. The music goes on when the card stops |
| A card stops | Pause the player, then the same as "Before a card plays" |

These calls block, so one actor in `App/Views/` makes them, and does nothing if the session is already as asked. A card waits
for it before it plays: otherwise the last card's deactivation could stop the new card's video. If a call fails, the video plays
anyway. The sound button also calls `play()`, which restarts a video that a phone call stopped.

## File size

The deck asks for it per card, for the three cards it draws, in the card's own task. It never delays the still, the video or a
decision. The card shows `size.formatted(.byteCount(style: .file))`, or nothing for nil. `fileSize(of:)` works off the main
thread:

1. **iOS 27 and later:** `PHAssetResource.dataSize`, of the `.fullSizeVideo` resource (the edited version) or else `.video`. It's
   nil when unknown. CI builds with Xcode 26, whose SDK lacks it, so read it with `value(forKey: "dataSize")`, and only if the
   resource `responds(to:)` it. With Xcode 27, use the property itself.
2. **If that gives nothing:** `requestAVAsset` without network access and with `.highQualityFormat`, then the `.fileSizeKey` of
   its `AVURLAsset`'s file. The other delivery modes may give a smaller copy, and so a wrong size.
3. Otherwise nil. Before iOS 27 that includes videos stored only in iCloud and slow-motion videos.

Don't read `fileSize` from `PHAssetResource`, as many apps do. It's undocumented, and Apple's engineers warn against it:
it can stop working or be caught at upload (https://developer.apple.com/forums/thread/771861).

## Rules for the screens

- Call `openDeck` once, when a pile is tapped on Home. Not in `onAppear`, which runs again on return from the bin and would
  clear the undo history.
- Call `decide` when the finger lifts, not after the animation, and pass the item on the card. A second tap on the same card is
  ignored.
- Keep the drag offset in the card's own `@State`. Give each pile's row its own view that calls `reviewedCount`, so only visible
  rows count (about 1 ms, against 11 ms for the whole library).
- States: `denied` → explanation and Settings button; `!isLoaded` → progress, or if `saveFailed` too, that the saved progress
  can't be read right now; no months and no videos → "No photos or videos"; `limited` → a note and "Select More"; `saveFailed`
  once loaded → a banner that the latest choices aren't saved and storage may be full.
- Otherwise Home always lists Screenshots and Videos, above the months, even when they're empty. Never give `ProgressView` a
  total of 0. Leave out the Months section if there are none.
- A finished deck says "No screenshots", "No videos" or "No photos" if `session.items(in: pile)` is empty, otherwise "All done".
- A bin cell of a video has a video symbol on its still.

**Wording.** A screenshot counts as a photo. VoiceOver names an item "photo from …", "screenshot from …" or "video from …".

| Where | Text |
|---|---|
| Delete button, and the bin's VoiceOver value on Home | "Delete " + `itemCount(bin)`, `itemCount(bin)` |
| Empty bin | "Photos and videos you mark for deletion wait here until you delete them." |
| Bin explanation | "Deleted items stay in Recently Deleted for about 30 days, …" |
| Alert after a failed delete | Title "Nothing was deleted" |
| Alert for unreadable progress | "… Everything you've reviewed will come up again." |
| Limited access | "Only the photos and videos you've selected are shown." |
| Deck hints | "Marks it for deletion. …", "Brings back the last one." |

## UI tests

**Clean start.** The launch argument `--fresh-progress` makes `PhotoLibrary.init()` remove `progress.json` before loading. The
check is inside `#if DEBUG`, so TestFlight and App Store builds don't contain it. To test saved progress, launch with it, swipe,
quit, and launch again without it.

**Samples.** `UITests/run.sh` adds everything in `UITests/Fixtures` with `simctl addmedia`:

| Files | Dated | Shows |
|---|---|---|
| Six JPEGs | March and July 2024, three each | The months |
| One JPEG | February 2024 | A photo deleted together with a video. It has its own month, so the other counts don't change |
| Two short MP4s with sound, `creation_time` set | March 2024 | March still counts 3, while the video's VoiceOver label says March 2024. Without the label, a lost date would pass the test too. The second one shows that sound is off again |
| Two PNGs, with the EXIF `UserComment` "Screenshot" | May 2024 | One decision in two piles |

Photos on a Mac goes by that `UserComment`. Whether the simulator does isn't known, so `run.sh` prints what it made of each file:

```sh
sqlite3 "$HOME/Library/Developer/CoreSimulator/Devices/$device/data/Media/PhotoData/Photos.sqlite" \
  "select ZFILENAME, ZKIND, ZKINDSUBTYPE, datetime(ZDATECREATED + 978307200, 'unixepoch') from ZASSET"
```

`ZKINDSUBTYPE` 10 is a screenshot. If the PNGs don't get it, shut the simulator down, set it to 10 for those two rows, and start
it again. If that doesn't work either, the Core tests cover the Screenshots pile, and an iPhone shows the rest. The app gets no
test-only way to call something a screenshot.

## Not confirmed

- That "Don't Allow" in Apple's delete dialog gives `userCancelled`. Apple's documentation doesn't say, and an old forum answer
  reports another code. The error message shows the code so a wrong guess is visible.
- What deleting a burst's main photo does to its other frames. A burst shows as its main photo plus any picked ones.
- That iOS restarts the app when photo access changes in Settings. Only developers report it; `refresh()` covers both cases.
- Videos only in iCloud: whether `requestPlayerItem` starts playing right away or downloads the whole file first, as its
  documentation suggests, whether it uses cellular data, and what it answers offline.
- That music in another app goes on while a muted video plays. Apple documents that `.ambient` mixes with other apps, but only
  an iPhone can show it.
- `dataSize` on an iPhone with iOS 27: it's documented, but not tried. Nor is it known if videos only in iCloud report one.
- That the simulator keeps a video's `creation_time`, and that a CI Mac, which may have no sound output, plays a video at all.
- Speed on an iPhone. The times above are from a PC and leave out PhotoKit's own fetch.
