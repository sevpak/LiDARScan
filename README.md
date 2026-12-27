# LiDARScan

An iPhone app that scans real objects with the LiDAR sensor and turns them into 3D models (OBJ/STL) at real world scale, so they can be opened in SolidWorks, Blender or anything else that takes those files.

![A scanned chair mesh in the web viewer](docs/images/web-viewer.png)

Started as my CSCI 490 capstone at Chico State. The graded version is the [`capstone-final`](https://github.com/sevpak/LiDARScan/tree/capstone-final) tag, everything after that I've built on my own.

## What it does

- Builds a point cloud live over the camera while you scan, so you can see what's been captured
- Saves scans to a library with a thumbnail, name, date and point count
- Opens saved scans in a 3D viewer. Drag to spin, two fingers to move, pinch to zoom
- Turns a scan into a mesh and exports it as .obj and .stl
- Uploads scans to a small web server with its own 3D viewer and download buttons

## How it works

**Scanning.** Each frame it reads ARKit's depth map, only keeps the high confidence points that are in range (15 to 80 cm away), converts them into world space, and dedupes them on a 5 mm grid. If ARKit isn't sure where the phone is it skips the frame and shows a hint at the top of the screen. The points get drawn over the camera feed with Metal. Only points inside the circle in the middle of the screen get kept, and the slider on the right changes how big it is. The panel at the top shows points, frames, recording time, tracking and how far away the middle of the screen is.

**Meshing.** Each scan also saves a `.frames` file with the raw depth, confidence and camera position for each keyframe. Make mesh fuses all the frames into one surface (TSDF), turns that into triangles (marching cubes), drops little loose bits, and saves an .obj and .stl next to the scan. ICP, which lines the frames up with each other first, is a switch on the Account & Settings page. It's off by default since it helps on room corners but can make single objects worse.

**Server.** `server/` is a Flask + SQLite app with a three.js viewer. Sign ups are closed on mine, so to use uploads you'd run your own (see `server/README.md`) and point `baseURL` in `ScanServer.swift` at it. None of it's needed to scan or mesh.

The notes I wrote along the way are in `docs/`, and [Final Notes](docs/Final%20Notes.md) ties them together with a timeline.

### Built with

- Swift, SwiftUI, ARKit, Metal / MetalKit, simd
- Python + numpy, scipy, Open3D (checking scans on the Mac)
- Flask + SQLite, three.js (scan server)

## Running it

### What you need

- A Mac with Xcode 26 or newer
- An iPhone or iPad with LiDAR on iOS 26 or newer (iPhone 12 Pro and up, or iPad Pro from 2020 and up)
- A USB cable
- An Apple ID

### 1. Get the code

```
git clone https://github.com/sevpak/LiDARScan.git
```

### 2. Set up Xcode

1. Install and open Xcode. If it asks to install the iOS platform, do it.
2. Install the Metal Toolchain:
   ```
   xcodebuild -downloadComponent MetalToolchain
   ```
3. Sign in with your Apple ID under Xcode > Settings > Apple Accounts.

### 3. Set up signing

1. Open `Lidar_Scan/Lidar_Scan.xcodeproj`.
2. Click the Lidar_Scan project in the left sidebar, select the Lidar_Scan target, and open the Signing & Capabilities tab.
3. Leave "Automatically manage signing" checked and set Team to your Apple ID (it says "Personal Team" for a free account).
4. Change the Bundle Identifier to something unique, like `yourname.lidarscan`. Bundle IDs have to be unique across everyone's accounts, and `sevpak.Lidar-Scan` is mine.

### 4. Set up your phone

1. Plug the phone into the Mac and tap Trust when it asks.
2. Turn on Developer Mode: Settings > Privacy & Security > Developer Mode. The phone restarts. If the option isn't there, open Xcode with the phone plugged in first and it should show up.

### 5. Build and run

1. Pick your phone as the run destination in Xcode's toolbar.
2. Hit Run (the arrow button, top left). The first build takes a minute or two.
3. With a free account the first launch gets blocked with "Untrusted Developer". On the phone go to Settings > General > VPN & Device Management, tap your Apple ID under Developer App, and trust it. Then open the app again.
4. Run builds Release on purpose (it's set in the shared scheme). Meshing is really slow in Debug.
5. Allow camera access when it asks.

### 6. Scanning something

1. Press record and paint points over the object.
2. Stop, then save it with the button next to record. You can skip the name and it's just Untitled scan.
3. Open the Library and tap your scan (newest is at the top).
4. Spin and zoom around the point cloud to check it.
5. Tap Make mesh and wait. Bigger scans take longer.
6. Export shares the .obj and .stl, which go straight into your 3D software.

Scan quality depends a lot on the object and how carefully you scan it.

## Checking scans on the Mac

The `tools` folder has Python scripts for checking scans (they need numpy):

- `measure_scan.py` measures saved scans (how flat and thick a wall or floor came out, how big a box is) so changes can be compared with real numbers instead of eyeballing
- `rebuild_scan.py` rebuilds a scan from its `.frames`
- `make_mesh.py` meshes a scan with Open3D
- `mesh_check.sh` builds the app's Swift meshing code on the Mac and tests it
- `app_check.sh` does the same for names, thumbnails and upload status

To pull scans off the phone (the destination folder has to exist already):

```
xcrun devicectl device copy from --device <device id> --domain-type appDataContainer \
  --domain-identifier <bundle id> --source Documents/scans --destination <folder>
python3 tools/measure_scan.py <folder>/*.scan
```

Checks: `./tools/app_check.sh`, `./tools/mesh_check.sh test`, `python3 tools/<script>.py --test` for each Python script, and `cd server && python3 -m unittest test_app` for the server. They all print ok when everything passes.

## License

All rights reserved. The code is public so people can see it, but you can't copy or use it without my permission. See [LICENSE](LICENSE).
