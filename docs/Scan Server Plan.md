# Scan Server Plan

Getting scans off the phone right now means plugging in and running `xcrun devicectl ... copy from`. Want a small site on GCP instead where the app uploads a scan and I can log in on my laptop, look at it, and download the OBJ/STL. Just me using it for now, it's for demoing.

## Goals

- Sign up / sign in on the app and the site, each user only sees their own scans
- Upload button in the app's scan viewer sends the `.scan` and the `.obj`/`.stl` if there is one
- Site works like the in app library: list newest first with date and point count, click one to see it in 3D, toggle points / mesh, download OBJ, STL or the raw `.scan`
- Free. e2-micro free tier, no domain

## Not doing

- Meshing on the server. The phone does it, server just stores files
- Uploading `.frames`, site doesn't need it and it's 85MB+
- Email verification, password reset, upload limits. Only I'm using it
- Syncing deletes. Deleting on the phone leaves the cloud copy, cloud is the backup. Delete on the site only deletes on the site
- Backups of the server disk

## Approaches

- **Python Flask app on a free e2-micro VM** (picked). Same language as `tools/`, every line is mine to explain, app only needs `URLSession` and Keychain
- Firebase (Auth + Storage + Hosting). No server to run and free HTTPS, but adds the big Firebase SDK to the app, needs billing turned on for Storage, and there's no server I actually wrote
- Node or Go, would be a third language for no reason. Cloud Run + Cloud SQL costs money

## Server

One Flask app in `server/`, does both the site and the API the app talks to.

- `app.py`, `templates/` (plain HTML pages), `static/viewer.js`, `requirements.txt` (just `flask` and `gunicorn`)
- SQLite with Python's built in `sqlite3`. Three tables:
  - `users`: id, email, password hash (`werkzeug.security`, comes with Flask)
  - `scans`: id, user id, name (the app's filename, like `2026-12-01T15-12-00Z`), uploaded at, has mesh
  - `tokens`: token, user id. For the app (my call: never expire, sign out deletes it)
- Files on the VM disk at `data/<user id>/<scan id>.scan|obj|stl`. Never use the filename the phone sends for the path (my call)
- Every download checks the scan belongs to whoever's logged in, files never get served straight off disk

**API for the app**

- `POST /api/signup`, `POST /api/login`: email + password, gives back a token
- `POST /api/scans`: `Authorization: Bearer <token>`, multipart with the name and the files. Uploading the same name again replaces it, so if I make the mesh after uploading the points I just hit upload again (my call)
- Max upload around 200MB (my call)

**Site**

- Sign up, sign in, sign out pages. Flask's session cookie, `SameSite=Lax` (my call, skipping CSRF tokens for a demo)
- `/`: the scan list. Date, point count (file size / 16 like `ScanStore.pointCount`), a "mesh" tag if it has one
- `/scans/<id>`: the viewer plus download buttons and delete
- Viewer is three.js loaded from a CDN. `.scan` gets read as a `Float32Array` and every 4th float skipped since `simd_float3` is 16 bytes. Mesh uses three.js's `OBJLoader`. `OrbitControls` for the mouse, set up to feel like the app's orbit camera. Grey background like the app

## App

- Scanning, meshing and the library all work without signing in. Signing in only matters for uploading and pulling scans
- `ScanServer.swift` (my call on name): base URL, sign up, sign in, upload, all `URLSession`. Token saved in the Keychain
- Server URL is just a constant with the static IP (my call)
- Upload button in `ScanViewerView` next to Export mesh. If I'm not signed in it pops up the sign in / sign up sheet first (my call)
- Sign out in the library's toolbar (my call)

## Pulling scans to another phone

Added later. Sign into the same account on a second phone and pull down the scans that are on the site, so they show up in that phone's library like normal.

- **Server**: two more API routes, both with the bearer token
  - `GET /api/scans`: my scans as `[{"id", "name", "has_mesh"}]`
  - `GET /api/scans/<id>/file.<ext>`: same owner check as the site, someone else's scan is a 404
- **App**: "Download from account" button in the library toolbar. Not signed in pops up the sign in sheet first. It lists my scans, skips any name the phone already has, and downloads the rest into the scans folder. Says how many it pulled when it's done
  - mesh files get downloaded before the `.scan`, since the library only lists `.scan` files, so a pull that dies halfway never shows a scan missing its mesh (my call)
  - sets each file's modified date from the scan's name, since the library sorts and labels by modified date and otherwise every pulled scan would say today (my call)
- Nothing automatic, only when I hit the button
- Deletes still don't sync either way
- Pulled scans don't have `.frames` so the phone can't re-mesh them, it can still view and export the points and whatever mesh was already uploaded. Fine for now

Server part can go in right away. App part goes with the upload work since it touches `ScanStore` and `ScanLibraryView`, which wait on `tsdf` getting merged.

## App UI update

App felt plain and didn't tell me much, buttons were mystery icons and stuff was scattered. Mocked it up first and picked a direction for each screen. Same look everywhere: dark glass panels, labels under buttons, cyan for scan stuff, green for "on the site".

**Scanning screen**
- Info panel at the top: points, recording time, frames recorded, tracking (green dot + "Tracking good" or the hint that shows now), and how far away the middle of the screen is (depth of the center pixel)
- One dock at the bottom: Library, Record, Save, all labeled. Record turns into a stop square while recording
- Brush size moves to a slim slider on the right side, + on top - on bottom. It's in screen points so no units
- Clear (what Reset does now) goes in the dock too, only when not recording, same as now

**Saving + names**
- Save pops up "Name this scan" with Skip / Save. Skip names it "Untitled scan"
- The file keeps its date name (`2026-12-01T15-12-00Z.scan`) since sorting, dates and matching with the server all use it. The name lives in `X.json` next to it (my call)
- Old scans with no `X.json` show as "Untitled scan"

**Thumbnails**
- Tiny picture of the points (about 96px, few KB) saved as `X.png` when a scan is saved or pulled. Drawn on the CPU, straight on from the front, cyan dots on grey (my call, no Metal for something this small)
- Scans from before this get one made in the background the first time the library shows them
- Library just loads the little pngs so it stays quick

**Viewer**
- Info panel at the top: name (tap to rename, same box as Save), date, points, triangles or "No mesh yet"
- Bottom panel: Points / Mesh switch, then Remesh (or Make mesh), Upload, Export. Mesh switch and Export greyed out until there's a mesh, no Remesh if there are no frames (pulled scans)
- While meshing the bottom panel turns into the step name, progress bar and a Cancel button
- Reset view is a small button in the top right corner
- ICP switch moves out to Settings

**Upload status**
- App asks the server instead of remembering on the phone, since removing a scan on the site should flip it back to not uploaded (that's the demo)
- `GET /api/scans` also gives back `uploaded_at` and the name
- Upload button shows: Upload (not on the site), Uploaded greyed out with a green check (on the site, up to date), Upload mesh (the phone's mesh is newer than the site's, or the site has no mesh). Newer = the `.obj`'s modified date is after `uploaded_at` (my call, the `.scan` never changes once saved)
- Upload sends the name too. Renaming then uploading again updates it on the site
- Signed out or no internet: just shows Upload like now, no errors

**Library**
- Top bar: back, Scans, Download from account, person icon for Account & Settings. Sign out moves off this screen
- Rows: thumbnail, name (grey if untitled), date + points under it, then small "mesh" and green "uploaded" tags
- Checks the server once when it opens for the uploaded tags

**Account & Settings**
- Account: signed in as (email), the site address (opens in Safari), Sign out. Signed out it's the sign in / sign up form instead
- Email gets saved on the phone at sign in next to the token (my call, no extra server call)
- Meshing: the ICP switch with a line saying what it does
- Storage: how many scans and how much space they take

**Site**
- Shows the name with the date under it instead of just the date

## GCP setup

- e2-micro in a free tier region (us-west1), Debian, 30GB standard disk, which is the free amount
- Reserve a static IP so it never changes and the app's URL stays good
- Firewall open on 80 and 443
- Let's Encrypt IP cert with Certbot `--ip-address`. It only lasts 6 days so renewal is a timer, plus a hook that restarts the app
- gunicorn runs the app on 443 with the cert directly, no nginx (my call). systemd service so it comes back after a reboot
- Setup steps written down in `server/README.md` so I can redo it
- Check the billing report after a day to make sure it's actually $0, Google's IP pricing pages don't totally agree

## Testing

- `server/test_app.py` with Flask's test client: sign up, upload, see it in the list, a second user can't see or download it
- On the phone: upload a scan with a mesh, open the site on the laptop, check both views and that the OBJ opens in Blender

## Left to whoever builds it

- Page styling, keep it clean and simple
- Exact viewer camera settings
- Error messages
