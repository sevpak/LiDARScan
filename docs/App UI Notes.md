# App UI Notes

Walkthrough of the app UI update: scan names, thumbnails, upload status, and the new layout for the scanning screen, viewer, library and the new Account & Settings page. Goes in the order you'd hit them: saving a scan, opening the library, opening a scan, then settings. Server changes and the Mac checks are at the end.

Same as the other notes, anything that isn't everyday Swift gets defined where it comes up, and each piece says where it came from.

---

## Big picture

**New**
- `Thumbnail.swift`: draws the little picture of a scan for the library.
- `UploadStatus.swift`: works out what the upload button should say.
- `AccountView.swift`: the Account & Settings page.
- `tools/app_check.sh` + `tools/app_check.swift`: builds the non-screen code on the Mac and checks it.

**Changed**
- `ScanStore.swift`: names, thumbnails, storage numbers, and delete cleans up the new files.
- `ScanServer.swift`: sends the name, asks the server what's uploaded, remembers the email, brings names down on pull.
- `ARScanView.swift` + `FrameRecorder.swift`: numbers for the info panel.
- `ContentView.swift`, `ScanViewerView.swift`, `ScanLibraryView.swift`, `SignInView.swift`: the new layouts.
- `server/app.py`: stores the name and upload time.

The plan and mockup choices are in the App UI update section of `docs/Scan Server Plan.md`.

---

## 1. Scan names

### Where the name lives
The `.scan` file keeps its date name (like `2026-12-01T15-12-00Z.scan`). Sorting, the date label and matching scans with the server all use that, so the name you type just sits next to it in `X.json`:

```json
{"title": "Desk lamp"}
```

Why a separate file and not renaming the scan: a typed name can have anything in it (`/`, quotes, emoji). If it became the filename, a `/` would make it a folder, and two scans could get the same name. The date name never has those problems.

### `title(of:)` and `setTitle(_:for:)`
`Meta` is a tiny struct with one `title` field marked **Codable**, which is Swift's way of saying "this can turn into JSON and back". `JSONEncoder` writes it and `JSONDecoder` reads it, no hand written parsing.

- Blank or nil name deletes the `.json`, so the scan goes back to "Untitled scan" (`ScanStore.defaultTitle`).
- Names get cut to 100 characters, same as the server keeps. Without that a long name would look different on the phone and the site forever, and the upload button would keep saying Update.
- Written with `.atomic` like the scan itself, so the app dying mid save doesn't leave half a file.

References: [Apple, Codable](https://developer.apple.com/documentation/swift/codable), [Apple, JSONEncoder](https://developer.apple.com/documentation/foundation/jsonencoder)

### `sibling(_:_:)`
`X.scan` -> `X.json`, `X.png`, `X.obj`. Just swaps the extension. Everything that finds a scan's other files goes through this one function.

### Delete
`delete` already removed `.frames`, `.obj` and `.stl`. Now `.json` and `.png` too, so nothing's left behind.

### `storageSummary()`
Lists the scans folder, adds up every file's size and counts the `.scan` files. Used on the settings page.

---

## 2. Naming on save (`ContentView.swift`)

Save pops up an **alert** (the little iOS dialog box) with a text field: "Name this scan", "You can rename it later from the viewer.", Skip and Save. SwiftUI lets an alert hold a `TextField` directly. Skip passes nil, so it saves as Untitled scan.

Rename in the viewer is the same alert with Rename / Cancel.

Reference: [Apple, alert](https://developer.apple.com/documentation/swiftui/view/alert(_:ispresented:actions:message:)-8dvt8)

---

## 3. Thumbnails (`Thumbnail.swift`)

### What it draws
96x96 pixels, grey background (`#3A3A3C`), cyan dots, looking straight at the scan from the front. x goes across, y goes up, depth is ignored. Same colors as the viewer so it reads as the same scan.

### How
**CoreGraphics** is Apple's 2D drawing library. `CGContext` is a blank picture in memory you can draw on.

1. Fill the background.
2. Find the box around all the points on x and y.
3. Scale so the bigger side of the box fits inside the square with an 8 pixel margin, same scale both ways so it doesn't get squished, and centre it.
4. Draw each point as one pixel.
5. Save the picture as a PNG with **ImageIO**, Apple's library for reading and writing image files (`CGImageDestination`).

CoreGraphics has y going up, same as the scan, so nothing gets flipped.

### Keeping it fast and small
- More than 20,000 dots just lands on the same 9,216 pixels, so big scans skip points (`step`). A 100k point scan still comes out under 20KB.
- Saved once as `X.png`, so the library only loads a few KB per row instead of a whole point cloud.
- 0 or 1 point would make the box zero size and the scale divide by zero. `max(..., 1e-6)` stops that and you just get a grey square or a single dot.

References: [Apple, CGContext](https://developer.apple.com/documentation/coregraphics/cgcontext), [Apple, CGImageDestination](https://developer.apple.com/documentation/imageio/cgimagedestination)

### When it gets made
- On save, in a background task so saving doesn't stall.
- On pull, for scans that came from the site.
- Library opens and a scan has no `.png` (anything saved before this update): made in the background, then the list redraws.

### `nonisolated`
The app has every type run on the **main thread** by default (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`), the one thread that draws the screen. Anything slow on it freezes the app. `nonisolated` on `Thumbnail`, `ScanStore.load` and `makeThumbnail` means they can run on a background thread too, so `Task.detached` can make thumbnails without freezing the list.

Reference: [Swift book, Concurrency](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/)

---

## 4. Upload status (`UploadStatus.swift`)

### What the server says
`GET /api/scans` now gives name, title, has_mesh and uploaded_at for every scan. `RemoteScan` matches those field names so `JSONDecoder` fills it in on its own. `.iso8601` tells it the date looks like `2026-12-01T15:12:01Z`.

`ScanServer.remoteScans()` gets the list and turns it into a dictionary by scan name, so the viewer and library can look theirs up. If you're signed out or offline it gives nil, which just means "don't know", not an error.

Reference: [Apple, JSONDecoder](https://developer.apple.com/documentation/foundation/jsondecoder)

### The four states
| Button | When |
|---|---|
| Upload | the site doesn't have it |
| Upload mesh | the phone has a mesh the site doesn't, or it was remeshed after uploading |
| Update | renamed on the phone after uploading |
| Uploaded (green, can't tap) | the site's copy matches |

Remeshed is worked out from dates: the `.obj`'s modified date on the phone vs `uploaded_at` on the server. Only the mesh can go out of date since a `.scan` never changes after it's saved.

### The rounding thing
The server rounds `uploaded_at` **up** to the whole second. Otherwise a mesh saved at 3:12:01.6 and uploaded at 3:12:01.9 could come back as 3:12:01 and look like the mesh was newer, so it'd say Upload mesh right after uploading it.

Known gap: that only covers clocks that are within about a second of each other. The phone and the VM both set their clocks over the internet so that should be fine, but if one's way off, Upload mesh could stick. Fix would be sending the mesh's date with the upload so both dates come from the phone.

---

## 5. Scanning screen (`ContentView.swift`)

### Layout
- Info panel at the top: points, recording time, frames, then a dot that's green when tracking's good (orange with the reason when it isn't) and how far away the middle of the screen is.
- Brush slider on the right edge, standing up, + at the top.
- Dock at the bottom: Library, Clear, record, Save. Clear and Save hide while recording (still take up space so record stays centred).

The see-through rounded panels are `.glassEffect`, Apple's Liquid Glass look from iOS 26.

### Where the numbers come from
SwiftUI can't see inside the ARKit coordinator, so the coordinator pushes a `ScanStats` (points, frames, distance) through `onStats`, same trick as the existing `onTrackingHint`. Only 4 times a second, numbers don't need 60.

- Points: how many are in the cloud.
- Frames: `FrameRecorder.keptCount`, how many keyframes got saved for meshing.
- Distance: the depth of the middle pixel of ARKit's depth map. The screen just crops the edges of the depth image evenly, so the middle of it is the middle of the brush circle.

Reference: [Apple, ARFrame.sceneDepth](https://developer.apple.com/documentation/arkit/arframe/scenedepth)

### Recording time
Time from earlier record/stop rounds plus the current one, so stopping and starting keeps counting up. Clear resets it. `TimelineView(.periodic(from:by: 1))` redraws the clock every second.

Reference: [Apple, TimelineView](https://developer.apple.com/documentation/swiftui/timelineview)

### Upright slider
A normal `Slider` turned 90° with `.rotationEffect`, then put in a narrow frame so it takes up the right amount of space.

---

## 6. Viewer (`ScanViewerView.swift`)

- Top panel: name (tap to rename), date, `N points · N triangles` or `No mesh yet`. The mesh is read once when the viewer opens, in the background since a big OBJ takes a sec.
- Bottom panel: Points / Mesh switch (a segmented `Picker`, Mesh greyed out without one), then Make mesh / Remesh (only if the scan has frames), the upload button, and Export.
- While meshing the bottom panel turns into the step name, a progress bar and Cancel.
- Export is `ShareLink` with the .obj and .stl, which opens the normal share sheet (AirDrop, Files etc).
- The ICP switch moved to the settings page. It's stored with `@AppStorage("useICP")` either way so it carries over.

References: [Apple, ShareLink](https://developer.apple.com/documentation/swiftui/sharelink), [Apple, AppStorage](https://developer.apple.com/documentation/swiftui/appstorage)

---

## 7. Library (`ScanLibraryView.swift`)

Each row: thumbnail (44pt, rounded corners, grey square until it's made), name or grey Untitled scan, `date · N pts`, then little tags: `mesh` if there's an `.obj`, green `uploaded` if the site has it.

- Thumbnail loads with `UIImage(contentsOfFile:)` straight from `X.png`.
- One `remoteScans()` call when the list opens covers every row's tag.
- Rows read the name and mesh off disk, which SwiftUI doesn't watch. So when you come back from the viewer after renaming or remeshing, a `refresh` number gets bumped and the list redraws. Same after missing thumbnails get made.
- Toolbar: Download from account, and the person button for Account & Settings. Sign out moved there.

---

## 8. Account & Settings (`AccountView.swift`)

A `Form` (the grouped settings-style list) with three sections:

- **Account**: signed in shows "Signed in as" + the email, a Site link that opens Safari, and Sign out. Signed out shows the sign in form.
- **Meshing**: the ICP switch, with "Slower. Fixes drift on longer scans, can drop frames it can't match." under it.
- **Storage**: how many scans and how much space, formatted by `ByteCountFormatter` (turns bytes into "48.2 MB").

The email gets saved in `UserDefaults` when you sign in. It isn't secret, the token is what actually signs you in and that stays in the Keychain. Accounts signed in before this update don't have it saved, so they show "unknown" until signing in again.

The sign in fields got pulled out of `SignInView` into `SignInForm` so the sheet and this page share them.

References: [Apple, LabeledContent](https://developer.apple.com/documentation/swiftui/labeledcontent), [Apple, ByteCountFormatter](https://developer.apple.com/documentation/foundation/bytecountformatter)

---

## 9. Server changes (`server/app.py`)

- New `title` column on scans. Upload saves it (trimmed, max 100 characters), the site shows it as the heading with the date under it, grey "Untitled scan" if there's none.
- `uploaded_at` rounded up to the whole second (section 4).

### Updating the live database
The server already had real scans, so the database couldn't just be wiped. On startup it checks the columns with `PRAGMA table_info(scans)` and adds `title` with `ALTER TABLE` only if it's missing. Old rows get an empty title, which reads as untitled. Backed the database up on the VM before deploying anyway.

References: [SQLite, ALTER TABLE](https://www.sqlite.org/lang_altertable.html), [SQLite, PRAGMA](https://www.sqlite.org/pragma.html)

---

## 10. Checks

`./tools/app_check.sh` builds `ScanStore.swift`, `Thumbnail.swift` and `UploadStatus.swift` on the Mac with `swiftc` and runs `tools/app_check.swift` against them, same idea as `mesh_check.sh`. `ScanStore.folderOverride` points it at a temp folder so it never touches real scans.

Checks:
- names save, clear when blank, round trip with weird characters, never end up in a filename, cap at 100
- delete removes the `.json` and `.png`
- thumbnail is 96x96, a flat line shows up cyan across the middle, 0 and 1 point still work, 100k points stays under 20KB
- the upload states, including the same-second rounding and renamed

Server: `cd server && python3 -m unittest test_app` (26 tests), including updating an old database without losing rows.

The ScanServer changes were also run on the Mac against the live server (sign up, upload with a name, pull into a second folder, name and thumbnail come down), then the test account got deleted.
