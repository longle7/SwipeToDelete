# Architecture

How the app works, the Swift signatures its parts share, the saved file, and what happens when something fails.

## Parts

| Part | Does | Written by |
|---|---|---|
| `Core/Sources/Core/LibrarySnapshot.swift` | `Item`, `Month`, `Pile`, `LibrarySnapshot`: one reading of the photo library, sorted into piles | backend |
| `Core/Sources/Core/Duplicates.swift` | Which photos form a group, which one to keep, and every limit that decides it. No Vision, so it's tested on Linux | backend |
| `Core/Sources/Core/Fingerprint.swift` | Fingerprints of pictures with Apple's Vision, and the check that they mean something. All of it in `#if canImport(Vision)` | backend |
| `Core/Sources/Core/ReviewSession.swift` | Every rule about decisions, the deck, undo, the groups on offer, the bin and the batch being deleted | backend |
| `Core/Sources/Core/ProgressFile.swift` | Reads and writes the saved decisions | backend |
| `App/PhotoLibrary.swift` | `PhotoLibrary`: the one object the screens use. Holds the session, saves it, runs the scan, and makes every PhotoKit call | backend |
| `App/SwipeToDeleteApp.swift` | Creates one `PhotoLibrary` in `@State` and passes it on with `.environment` | frontend |
| `App/Views/` | Home, deck, duplicates, bin, and the player and sound of a video card | frontend |

- A swipe goes view → `PhotoLibrary.decide` → `ReviewSession` (in memory) → save. It never touches PhotoKit.
- A library change goes PhotoKit → new `LibrarySnapshot`, built in the background → `ReviewSession.update` on the main actor.
- A scan goes PhotoKit and Vision → `DuplicateFinder`, in the background → `ReviewSession.offer` on the main actor. Accepting a
  group then goes the same way as a swipe.

## Threads

| Work | Where |
|---|---|
| Screens and the session | Main actor |
| Saving | Swift's shared thread pool |
| Reading the library | `LibraryReader`'s serial queue |
| Looking up items for cards, cells and the delete batch | One serial `DispatchQueue`, `.userInitiated` |
| The scan: listing photos, looking them up, making fingerprints | A new serial `DispatchQueue` for each step or chunk of a scan, `.utility` |

**Nothing that waits for Photos may run on Swift's pool.** The pool has about one thread per core, so a few lookups that
Photos never answers would stop saving too, without a message. That covers `fetchAssets`, `assetResources(for:)`, and
reading a file's size. **Vision's requests may not either:** they wait for work of their own on the same pool. Three at once in
the Core tests took all three threads of a CI Mac, and the run never ended. Code on the pool may only `await` them. The queues are serial, so a hanging lookup holds one thread,
and a scan can't hold up the cards. A scan's queues are new each time, so a call that never returns holds up neither the rest
of the scan nor the next one. A lookup whose task was cancelled while it waited in the queue is skipped.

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
    public let modified: Date?       // changes with every edit, and with a new favorite
    public init(id: String, created: Date?, kind: Kind = .photo, modified: Date? = nil)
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

public enum DuplicateLimits {                              // see "Similar shots"
    public static let window: TimeInterval = 60            // seconds between the first and the last photo of a group
    public static let maxDistance: Float = 0.30            // between any two photos of a group
    public static let minControlDistance: Float = 0.5      // between a picture and the control picture
}

public struct ScannedPhoto: Identifiable, Equatable, Sendable {
    public let item: Item                   // a photo or a screenshot
    public let width: Int                   // pixels, of the edited version if there is one
    public let height: Int
    public let isFavorite: Bool
    public var bytes: Int64?                // all its files together; nil if unknown
    public var id: String { get }           // item.id
    public init(item: Item, width: Int, height: Int, isFavorite: Bool = false, bytes: Int64? = nil)
}

public struct DuplicateGroup: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case exactCopies, similarShots }

    public let id: String                   // stays the same when photos leave the group
    public let kind: Kind
    public var photos: [ScannedPhoto]       // two or more, newest first
    public let difference: Float?           // largest distance between two of them when it was found; nil for exact copies
    public var suggestedKeeper: ScannedPhoto { get }
}

extension [ScannedPhoto] {
    /// Sets of two or more with the same key, in no particular order. A photo with a nil key is in none.
    public func sets<Key: Hashable>(by key: (ScannedPhoto) -> Key?) -> [[ScannedPhoto]]
}

/// Print is Fingerprint in the app, and a plain number in the tests on Linux.
public struct DuplicateFinder<Print> {
    public init(photos: [ScannedPhoto], exactCopies: [[ScannedPhoto]], distance: @escaping (Print, Print) -> Float?)
    public let toCompare: [ScannedPhoto]                            // those that need a fingerprint, newest first
    public mutating func add(_ print: Print, of photo: ScannedPhoto)   // in the order of toCompare; leave out what has none
    public func groups() -> [DuplicateGroup]                        // exact copies, then similar shots, each newest first
}

#if canImport(Vision)
/// Both block: never call them on the main thread or on Swift's pool.
public struct Fingerprinter: @unchecked Sendable {
    public init?()                                                  // nil if fingerprints mean nothing here
    public func fingerprint(of image: CGImage) -> Fingerprint?      // nil if it can't be made, or means nothing
}

public struct Fingerprint: @unchecked Sendable {
    public func distance(to other: Fingerprint) -> Float?           // 0 is the same picture, above 1 nothing in common
}
#endif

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

    public var groups: [DuplicateGroup] { get }             // still on offer; worked out each time, so read it once per body
    public mutating func offer(_ groups: [DuplicateGroup])  // replaces those of the last scan
    public mutating func accept(_ group: DuplicateGroup, keeping keeper: ScannedPhoto)   // see "Groups and decisions"
    public mutating func skip(_ group: DuplicateGroup)      // changes no decision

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
    enum Scan: Equatable {
        case idle                                           // none since the app started, or cancelled
        case running(Double)                                // 0...1, never goes back
        case finished(found: Int, unchecked: Int, comparedLooks: Bool)   // groups, photos; false: fingerprints mean nothing here
    }

    init()                                                  // doesn't read the saved progress; refresh() does

    private(set) var session: ReviewSession
    private(set) var access: Access
    private(set) var isLoaded: Bool                         // false until the progress and the library have been read
    private(set) var saveFailed: Bool                       // the latest choices aren't on disk; while !isLoaded: progress can't be read
    private(set) var deletePhase: DeletePhase
    private(set) var scan: Scan
    var deleteProblem: DeleteProblem?                       // the view sets nil when its alert closes
    var progressWasUnreadable: Bool                         // the view sets false when its alert closes

    func refresh() async                                    // loads the progress, asks for access if never asked, reads the library
    func selectMorePhotos()                                 // Apple's picker for limited access

    func openDeck(_ pile: Pile)
    func decide(_ decision: Decision, _ item: Item)
    func undo()
    func rescue(_ item: Item)
    func deleteMarked()                                     // returns at once; watch deletePhase

    func startScan()                                        // drops the last scan's groups; ignored while one runs or without photos
    func cancelScan()                                       // at once, back to .idle; nothing was marked
    func accept(_ group: DuplicateGroup, keeping keeper: ScannedPhoto)   // and saves
    func skip(_ group: DuplicateGroup)

    func images(for item: Item, pixels: CGSize, fill: Bool) -> AsyncThrowingStream<UIImage, Error>   // a video's still too
    func playerItem(for item: Item) async throws -> AVPlayerItem   // see "Videos"
    func fileSize(of item: Item) async -> Int64?                   // bytes; nil if unknown, never 0; nil for photos
}
```

Only loading throws to a view: `images` and `playerItem`. Views read `session` and never change it directly. The groups are in
`session.groups`.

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
deck, a running delete, and a scan and its groups last only while the app runs.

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

`images(for:pixels:fill:)` yields a quick low-quality image if there is one, then the full one, and ends. It throws if the
full image can't be loaded. It uses `.opportunistic` delivery with network access on, so iCloud-only photos download. Ending
the stream's task cancels the request, so `.task(id: item.id)` is all a view needs. For a video, the same call gives a
still.

| | Deck card | Bin cell | Photo in a group |
|---|---|---|---|
| `pixels` | Card size × `displayScale` | Cell size × `displayScale` | Cell size × `displayScale` |
| `fill` | `false` | `true` | `false`: a square crop could hide the one thing that differs |
| Preloading | The deck draws `session.deck.prefix(3)`, so the next two load behind the top card | None; `LazyVGrid` | None; `LazyVGrid` |
| When it throws | Photo: keep the low-quality image if there is one, and say the full photo couldn't be loaded. Video: see "Videos" | Placeholder symbol | Placeholder symbol, also over a low-quality image if there is one |
| Memory | Three images at most | Set the image to nil in `onDisappear`: a lazy grid may keep the cells it made | As in the bin |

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
| The same, and the still can't be loaded | A warning symbol and "This video's picture couldn't be loaded. You can still play it or decide." (`deck-still-error`), which VoiceOver reads too. Where videos start by themselves, a missing still says nothing, because the video may play all the same |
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

These calls block, so one actor in `App/Views/` makes them, and does nothing if the session is already as asked. A card
waits for it before it plays: otherwise the last card's deactivation could stop the new card's video. If a call fails, the
video plays anyway. Turning the sound on also calls `play()`, which restarts a video that a phone call stopped. Turning it
off doesn't, because that could stop music started from Control Center in the meantime.

## File size

The deck asks for it per card, for the three cards it draws, in the card's own task. It never delays the still, the video or
a decision. The card shows `size.formatted(.byteCount(style: .file))`, or nothing for nil. `fileSize(of:)` is for videos;
photos in a group have `bytes`.

1. **iOS 27 and later:** `PHAssetResource.dataSize`, of the `.fullSizeVideo` resource (the edited version) or else `.video`. It's
   nil when unknown. CI builds with Xcode 26, whose SDK lacks it, so read it with `value(forKey: "dataSize")`, and only if the
   resource `responds(to:)` it. With Xcode 27, use the property itself.
2. **If that gives nothing:** `requestAVAsset` without network access and with `.highQualityFormat`, then the `.fileSizeKey` of
   its `AVURLAsset`'s file. The other delivery modes may give a smaller copy, and so a wrong size.
3. Otherwise nil. Before iOS 27 that includes videos stored only in iCloud and slow-motion videos.

Don't read `fileSize` from `PHAssetResource`, as many apps do. It's undocumented, and Apple's engineers warn against it:
it can stop working or be caught at upload (https://developer.apple.com/forums/thread/771861).

## Duplicates

### What is scanned

One fetch of its own at the start: images, default options, newest first. Photos that arrive later wait for the next scan. One that
changes later, by an edit or a new favorite, leaves its group until the next scan: see "Groups and decisions".

| | Exact copies | Similar shots |
|---|---|---|
| Photo | Yes | If it has a date |
| Screenshot | Yes | No |
| Live Photo | Only if its video is the same too | By its still |
| Edited photo | Only if the original, the edit and the edited version are all the same | By how it looks now |
| Burst (`burstIdentifier` isn't nil) | No | No |
| Video, hidden, shared or synced item | No | No |
| Photo marked for deletion | Scanned, but not shown in a group | The same |

### Exact copies

**Two photos are exact copies if every file of one is byte for byte a file of the other.** That's proof, and it needs no
fingerprint. Same size, same dimensions and a similar look would only make it likely. The date plays no part. Cheap checks come
first, and each step only looks at what the last one left over:

1. **Dimensions**, which the fetch already has. A photo whose width and height no other photo has can't have a copy. This costs
   nothing, but most photos from one camera share their dimensions.
2. **The first 64 KB of the original file** (`PHAssetResourceType.photo`). Two different photos nearly always differ there
   already: it holds the camera's data and the beginning of the picture.
3. **Every byte of every file** of the few that are left: SHA-256 over all resources, ordered by type, with each one's type and
   length. The same digest means exact copies. It also gives `bytes`.

Steps 2 and 3 use `PHAssetResourceManager.requestData`, iOS 9 and later. Network access is off, its default, so nothing
downloads: a file that isn't on the iPhone gives an error at once. Step 2 cancels the request as soon as it has its 64 KB. A
photo with a file that can't be read has no key, is in no set, and counts as `unchecked`.

File size isn't one of the checks. Before iOS 27 no documented call gives a photo's size without opening its file, and then
the first 64 KB say more. See "File size" for the undocumented one.

With Optimize iPhone Storage, most originals are only in iCloud, so most photos stay unchecked. The app says how many.

### Similar shots

Two photos are compared by the distance between their fingerprints. A group needs all of this, for **every pair** in it, not
only for neighbors:
- taken at most `window` apart
- at most `maxDistance` apart

So there are no chains. If A is like B and B is like C, but A isn't like C, then A and B form a group and C stays out of it.
It can't be lost to a group whose keeper it doesn't resemble, whichever photo is kept. `DuplicateFinder` goes through the
photos from new to old and puts each one into the first group it fits completely, or starts a new one. Several groups are
open at once, so two scenes photographed in turns are still told apart.

**Exact copies take part as one picture** if they're all photos taken within the window. So a copy and the shots similar to
it come as one group, called similar shots, and no second scan is needed. Copies with dates further apart are a group of
their own. A photo is in one group at most.

**The fingerprint** is `VNGenerateImageFeaturePrintRequest`, revision 2 (iOS 17), with `.scaleFill`. The revision is set in
the code, because another one has another scale, and the limits would mean something else. It's made from a preview that
fits into 256 × 256 pixels: `.highQualityFormat`, no network, and nothing if the answer is marked as degraded. Why so small:
with Optimize iPhone Storage, a preview of about 342 × 256 is on the iPhone, and asking for more has been seen to give one
of 60 × 45 (https://openradar.appspot.com/25181601).

**The limits** are in `DuplicateLimits` and nowhere else:

| Limit | Start | Why |
|---|---|---|
| `maxDistance` | 0.30 | Measured on a Mac with 256-pixel previews. The same scene with a small hand movement: 0.17 to 0.24. With 12% zoom, a shift and a turn: 0.22 to 0.43. Two pages of different text: 0.45 or more. Different photos, two from the same outing included: 0.67 or more. 0.30 misses some of the second kind, because a wrong group costs more than a missed one. Don't go above 0.40, or pages of text come in. The movements were made by a script; two real shots of one scene haven't been measured |
| `window` | 60 s | Long enough for "one more, please", and short enough that it's one moment |
| `minControlDistance` | 0.5 | Far below what was measured: the checkerboard and the rings are 0.99 apart, and every picture is 1.05 or more from the checkerboard. In the simulator it's 0.00 |

**Tuning.** A group of similar shots shows its `difference`, a number like 0.27. Whoever tests the app reads out the number
of a group that's wrong, and the limit goes below it. To find what's missed, one TestFlight build gets a higher limit, and
the tester says from which number on the groups stop being right. Nothing but that number leaves the phone, and only if
someone says it. Mark the line on the screen with `ponytail:`; it goes when the limit is settled.

**What it can't see.** Pages of a document, receipts or whiteboards can look almost alike and say different things, like
screenshots, and nothing marks such photos in PhotoKit. That's why the whole photo is shown and the text says to look closely.

### When fingerprints mean nothing

In the iOS simulator every request succeeds and every fingerprint is nearly the same, so any two photos look alike. The same
could happen on an iPhone after an update. So `Fingerprinter` never trusts one that isn't clearly different from a control
picture, a black and white checkerboard it draws itself:
- `init?()` makes the control's fingerprint and that of a second pattern, red and yellow rings. If they aren't more than
  `minControlDistance` apart, it returns nil.
- `fingerprint(of:)` returns nil for a picture that isn't more than `minControlDistance` from the control. That costs one
  distance per photo. A photo that really looks like the control is left out, which does no harm.
- After every chunk the scan makes a new `Fingerprinter`, which costs two requests. If it gets nil, or no answer within a
  minute, it stops comparing and drops every similar shot found so far. If Vision breaks halfway through, its fingerprints may all be the same and still differ from the control's good
  one. Then it can't tell the two patterns apart any more either.

Write both as `guard distance > limit`, so that a distance that isn't a number fails too.

Without a `Fingerprinter` the scan still finds exact copies, which don't depend on it. It offers no similar shots,
`comparedLooks` is false, and the screen says so. Photos that weren't compared for this reason don't count as `unchecked`.

**Limit:** if Vision broke and recovered within one chunk of 32 photos, neither check would notice. No such case is known.

### The scan

`startScan()` sets `.running(0)` at once. The rest is one task at `.utility` priority, away from the main actor:

1. List the photos.
2. Find exact copies, in the three steps above.
3. Make a `Fingerprinter`, then a `DuplicateFinder`. If there is a `Fingerprinter`, make the fingerprints of `toCompare` and
   `add` them in that order. What can't be compared, because there's no preview or no fingerprint, counts as `unchecked`.
4. For photos in similar groups without `bytes`: the sum of `dataSize` of all resources, if every one reports it (iOS 27 and
   later, see "File size"), or else read the files and count. nil if one can't be read.
5. On the main actor in one step: `session.offer`, then `.finished`. `found` is `session.groups.count`, and `unchecked`
   counts each photo once.

It works in **chunks of 32 photos**, whose requests run at the same time. Fingerprints are made one after the other. Between
two chunks it reports progress and checks these:

| Situation | What happens |
|---|---|
| Cancel | `scan` is `.idle` at once. The task and its requests are cancelled and its results are dropped, even if Photos never answers. Before anything is written on the main actor, check for cancellation there |
| Photos doesn't answer | 60 seconds after a chunk started, what's still missing counts as `unchecked` and its requests are cancelled. Without this, one photo could stop every scan at the same place |
| Photos doesn't list the photos within 60 seconds | The scan ends like a cancelled one |
| The app is in the background | It waits until the app is back. A chunk that ended in the background is done again, and so is making the `Fingerprinter`, because Vision may fail there. iOS stops the app after a few seconds anyway, and if it ends it, the scan starts over |
| The iPhone locks by itself | It doesn't while a scan runs: `isIdleTimerDisabled` is true from start to end, and false again after finishing or cancelling |
| The iPhone is hot (`thermalState` `.serious` or `.critical`) | Two seconds' pause after each chunk, so the bar still moves |
| Someone swipes meanwhile | That's fine: a swipe never touches PhotoKit, and the cards have a queue of their own with a higher priority |
| Access is denied | `refresh()` cancels the scan |
| A photo is deleted during the scan | It can't be read, and `groups` leaves it out |

**At 50,000 photos.** Grouping takes 0.2 s and `session.groups` 0.01 s, measured with Swift 6.2 on Linux on a PC. Everything
else is a guess until an iPhone has done it:

| Step | Photos | Guess |
|---|---|---|
| First 64 KB | Nearly all | 5 ms each: 4 minutes |
| All files | The likely copies | Seconds |
| Preview and fingerprint | Those with another photo within a minute, perhaps half | 15 ms each: 6 minutes |
| Sizes of similar shots before iOS 27 | Perhaps 10,000 | 5 ms each: 1 minute |

- **Memory:** about 15 MB for the list. At most 32 previews at once. Only the fingerprints of groups that are still open, 3
  KB each.
- **Nothing is kept for the next scan.** That would be about 75 MB of fingerprints, and knowing which photos were edited
  since. If scanning again turns out to take too long, save fingerprints and digests with each photo's `modificationDate`.
- **Limit:** thousands of photos with the very same date are all compared with each other. 2,000 took 2.5 s, 10,000 would
  take a minute.

### Groups and decisions

`ReviewSession` holds the groups of the last scan, until they're accepted or skipped, or a new scan starts. `groups` shows
of each only the photos that are in the library, unchanged since the scan and not marked for deletion, and leaves out a group
with fewer than two.
This one rule covers a photo that was deleted elsewhere, hidden or deselected, one that was swiped left in the meantime, a
running delete, and an accepted group in the next scan. A photo that was kept stays in its group.

**Unchanged** means that the snapshot's `Item` equals the scan's, `modified` included. Someone may edit one of two identical
photos before accepting the group. Then it isn't a copy any more, and the edit may be the one thing that has to stay. A new
favorite also takes a photo out of its group, which only costs another scan.

**The suggestion**, each rule breaking ties in the one before:
1. a favorite
2. the most pixels
3. the most `bytes`, skipped if they aren't known for every photo in the group
4. the oldest; one without a date comes last

`bytes` covers all files of a photo, so a Live Photo wins over the same picture without its video, and a photo that can
still be reverted over its flat copy.

**`accept(group, keeping:)`** is ignored unless the group is still on offer, and the keeper is one of its photos, still in
the library, unchanged, and not in a running delete. Otherwise, in one step:
- the keeper is kept, whatever it was before
- every other photo of `group` that's in the library and unchanged is marked, also one that was kept before. Pass the group
  as it's on the screen, so nothing is marked that nobody saw
- all of them leave the open deck and the undo history, so Undo can't take half of it back
- the group is gone, and `PhotoLibrary` saves

So at least one photo of a group always stays unmarked.

**No Undo.** The bin shows what was marked, and Keep rescues it. Nothing is deleted before the bin's button and Apple's dialog.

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
- Otherwise Home always lists Duplicates, Screenshots and Videos, above the months, even when they're empty. Never give
  `ProgressView` a total of 0. Leave out the Months section if there are none.
- A finished deck says "No screenshots", "No videos" or "No photos" if `session.items(in: pile)` is empty, otherwise "All done".
- A bin cell of a video has a video symbol on its still.

**Duplicates.** Home's row `home-duplicates` says "Exact copies and similar shots", "Scanning, 42%" or "Scan finished". It's
a view of its own, because `scan` changes often, and it doesn't read `session.groups`. A tap calls `startScan()` if `scan`
is `.idle`, and opens `App/Views/DuplicatesView.swift`. Leaving that screen doesn't stop the scan; coming back shows where
it is.

| State | Screen | Identifiers |
|---|---|---|
| `session.months` is empty | "No photos". No scan starts | `duplicates-empty` |
| `.idle` | "Find exact copies and similar shots. Nothing is marked until you choose." and the button "Start Scan" | `duplicates-start` |
| `.running` | A bar, "Scanning your photos", the percentage, "You can go on swiping. Keep the app open: the scan pauses when you leave it.", and Cancel | `duplicates-progress`, `duplicates-cancel` |
| `.finished`, and `session.groups` has one | The first group, see below | |
| `.finished`, none left, `found` is 0 | "No duplicates found" and "Scan Again" | `duplicates-none`, `duplicates-start` |
| `.finished`, none left, `found` isn't 0 | "All done", "Open Review Bin" and "Scan Again" | `duplicates-done`, `duplicates-open-bin`, `duplicates-start` |

Notes, below whatever is shown:

| When | Text | Identifier |
|---|---|---|
| Access is limited | "Only the photos you've selected are scanned." | `duplicates-limited` |
| Finished, `unchecked` > 0 | "312 photos couldn't be fully checked, mostly because they aren't completely on this iPhone. They may have copies.", or "1 photo couldn't be fully checked, probably because it isn't completely on this iPhone. It may have copies." | `duplicates-unchecked` |
| Finished, `comparedLooks` is false | "This iPhone can't compare how photos look right now, so only exact copies were searched for." | `duplicates-only-exact` |

One group is on the screen at a time:

| Part | Shows | Identifier |
|---|---|---|
| Heading | "Exact copies" and "These photos are identical.", or "Similar shots" and "These look alike, but details can differ. Look closely before you mark any." | `duplicates-kind` |
| Count | "3 groups left" | `duplicates-left` |
| Difference, for similar shots | "Difference 0.27" | `duplicates-difference` |
| Each photo, whole | `PhotoImage`, a heart if it's a favorite, its dimensions, and its size if known. Tapping it makes it the keeper. The suggested keeper comes first, then the others newest first; choosing another doesn't change the order. Every photo that gets marked has a trash can next to its dimensions | `duplicates-photo` |
| A button under it | A checkmark and "Keeping" under the keeper, which has the selected trait; "Keep this" under the others. VoiceOver says "Keep photo from …", with the value "Number 2, stays" or "Number 2, gets marked for deletion", because photos of one group often have the same date. The accept button's value is "Keeps number 2" | `duplicates-keep` |
| Bar at the bottom | "Mark 2 photos for deletion" (`itemCount` without the keeper), "Nothing is deleted until you confirm in the review bin.", and "Skip" | `duplicates-accept`, `duplicates-skip` |

- The chosen keeper is `@State` in a view with `.id(group.id)`. If it isn't in the group any more, the suggestion counts again.
- Accept and Skip are off for the first half second of each group, and again when a photo leaves it. Otherwise a double tap would
  accept the next group unseen, or photos that were just about to stay.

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
| Two pairs of JPEGs, each pair the same file twice, over 64 KB | January 2024 | Exact copies: one pair to accept, one to skip |
| One JPEG like the first pair, with the same date, dimensions and file size, but other last bytes | January 2024 | It isn't in their group, so the whole file is compared |

The simulator recognizes a screenshot by that `UserComment`, keeps the videos' dates and plays them. Before the tests, `run.sh`
prints what it made of each file, in case a newer one doesn't.

**Duplicates in the simulator.** Exact copies work there like on an iPhone, so the test goes through a real scan, groups,
accepting, skipping and the bin. Fingerprints mean nothing there, so the test also expects `duplicates-only-exact`: that
shows the check works in the app. There's no test-only path. If a newer simulator makes real fingerprints, that expectation
fails, and samples of similar shots can be added.
- Similar shots on the screen can't be seen in CI. Their rules are tested in Core on Linux, with numbers for fingerprints.
  Core tests on the Mac in CI use real ones: the two patterns are far enough apart, every sample differs from the control, a
  scaled-down sample is within `maxDistance` of itself, and two different ones aren't.
- The scan of so few photos is over quickly. Tap Cancel only if it's there, and then expect `duplicates-start`.
- `duplicates-accept` and `duplicates-skip` are off at first: wait until they're enabled.
- The two photos of a pair have the same label. Count them, and find the keeper by its selected trait.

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
- **Fingerprints on an iPhone**, and how far apart two real shots of one scene are. The distances above are from a Mac.
- How long a scan takes on an iPhone, and whether `cancelDataRequest` stops the reading at once. Apple doesn't say how large
  the pieces of a file are.
- What PhotoKit gives for a 256-pixel preview without the network on iOS 18 to 27. The report about it is from 2016.
- What Vision does while the app is in the background.
- Speed on an iPhone. The times above are from a PC and leave out PhotoKit's own fetch.
