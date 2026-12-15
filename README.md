# capstone-lidar-app

## About

An iOS app that uses the LiDAR sensor on newer iPhone Pro models to scan real objects. The end goal is exporting a scan as a 3D model (OBJ/STL) at real world scale so it can be opened in SolidWorks, Blender or any other 3D modelling software that supports those file types.

Where the project ended up, what changed from the plan, and a timeline that ties all the notes together is in [docs/Final Notes.md](docs/Final%20Notes.md). The other docs in `docs/` are notes I wrote along the way.

Right now it builds a point cloud live while you scan. Each frame it reads ARKit's depth map, only keeps the high confidence points that are in range (15 to 80 cm away), converts them into world space, and dedupes them on a 5 mm grid. If ARKit isn't sure where the phone is it skips the frame and shows a hint at the top of the screen. The points get drawn over the camera feed with Metal so you can see what's been captured as you move around. Only points inside the circle in the middle of the screen get kept, and the slider on the right changes how big it is. The panel at the top shows how many points and frames you've got, how long you've been recording, if tracking's good and how far away the middle of the screen is. The bar at the bottom has Library, Clear, record and Save. Save asks for a name, you can skip it and it's just Untitled scan.

Saved scans show up in the library with a little thumbnail, the name, date and point count, plus tags for whether it has a mesh and if it's uploaded. Tapping one opens it in a grey void instead of over the camera, since an old scan can't be lined back up with the real world. Drag with one finger to spin it, two fingers to move it around, and pinch to zoom. The button in the top right puts the view back to how it started. Tap the name at the top to rename it. Swipe left on a scan in the library to delete it.

Scans saved since the frame recorder also have a `.frames` file with the raw depth, confidence and camera position for each keyframe. Opening one of those shows a Make mesh button. It fuses all the frames into one surface (TSDF), turns that into triangles (marching cubes), drops little loose bits, and saves an .obj and .stl next to the scan. Export shares both. Remesh runs it again. ICP, which lines the frames up with each other first, is a switch on the Account & Settings page (person button in the library). ICP's off by default, it helps on room corners but can make single objects worse.

Scans can also go up to a small server (`server/`) so they're easy to grab on a computer. Tap Upload in the viewer and sign in, then the site at https://34.169.108.230 shows your scans with a 3D viewer and download buttons for the .scan, .obj and .stl. Download from account in the library pulls them down to another phone. None of it's needed to scan or mesh, only to upload. How to run the server and rebuild it is in `server/README.md`. The upload button says Uploaded once the site has it, Upload mesh if you remeshed after uploading, or Update if you renamed it.

The `tools` folder has Python scripts for checking scans on the Mac. `measure_scan.py` measures saved scans so changes can be compared with actual numbers instead of eyeballing, `rebuild_scan.py` rebuilds a scan from its `.frames`, and `make_mesh.py` meshes one with Open3D. `mesh_check.sh` builds the app's Swift meshing code on the Mac and tests it. `app_check.sh` does the same for names, thumbnails and upload status. Pull scans off the phone with `xcrun devicectl device copy from --device <device id> --domain-type appDataContainer --domain-identifier <bundle id> --source Documents/scans --destination <folder>` (the folder has to exist already), then run `python3 tools/measure_scan.py <folder>/*.scan`. It prints how flat and thick a wall or floor came out and how big a box is. Needs numpy.

Checks: `./tools/app_check.sh`, `./tools/mesh_check.sh test`, `python3 tools/<script>.py --test` for each Python script, and `cd server && python3 -m unittest test_app` for the server. They all print ok when everything passes.

Technologies used:

- Swift
- ARKit
- Metal / MetalKit
- simd
- SwiftUI
- Python + numpy, scipy, Open3D (checking scans on the Mac)
- Flask + SQLite, three.js (scan server)

## Running it

### What you need

- A Mac with Xcode 26 or newer
- An iPhone or iPad with LiDAR on iOS 26 or newer. (Pro iPhones from the 12 Pro and up, or an iPad Pro from 2020+)
- A USB cable
- An Apple ID

### 1. Get the code

```
git clone https://github.com/sevpak/capstone-lidar-app.git
```

### 2. Set up Xcode

1. Install Xcode and open. If it asks to install the iOS platform, do it.
2. Install the Metal Toolchain. Run this in your Terminal:
   ```
   xcodebuild -downloadComponent MetalToolchain
   ```
3. Sign in with your Apple ID under Xcode > Settings > Apple Accounts.

### 3. Set up signing

1. Open `Lidar_Scan/Lidar_Scan.xcodeproj`.
2. Click the Lidar_Scan project in the left sidebar, select the Lidar_Scan target, and open the Signing & Capabilities tab.
3. Leave "Automatically manage signing" checked and set Team to your Apple ID (it will say "Personal Team" for a free account).
4. Change the Bundle Identifier to something unique, like `yourname.lidarscan`. Bundle IDs have to be unique across everyone's accounts, and I have `sevpak.Lidar-Scan`

### 4. Set up your phone

1. Plug the phone into the Mac and tap Trust when it asks.
2. Turn on Developer Mode: Settings > Privacy & Security > Developer Mode. The phone should restart. If the option isn't there, open Xcode with the phone plugged in first and it should hopefully show up.

### 5. Build and run

1. In Xcode's toolbar at the top, pick your phone as the run destination.
2. Hit Run (arrow button) in the top left. The first build takes a minute or two.
3. With a free account, the first launch gets blocked with an "Untrusted Developer" message. On your phone, go to Settings > General > VPN & Device Management, tap your Apple ID under Developer App, and trust it. Then open the app again.
4. Run builds Release on purpose, it's set in the shared scheme. Meshing is really slow in Debug.
5. Allow camera access when it asks.

### 6. In-app

1. Press the record button at the bottom, and paint your LiDAR points over your desired object.
2. When finished, stop the recording and save to your library using the button next to the record button.
3. Open your library via another button at the bottom, and navigate to your most recent scan (should be at the top).
4. Pan, rotate, and zoom around your point cloud to verify
5. When satisfied, mesh it using the mesh button and wait for the mesh to complete (meshing time depends on scan size).
6. You can now view the mesh the same way as the point cloud
7. Upload to website via the upload button (make sure you are signed in through the profile button at the top of the library)
8. Visit https://34.169.108.230 and login with the same info as you did on the phone, and you should land in a library similar to that on the phone, with your most recent mesh at the top.
9. Viewing works the same as the phone, and you can download as a.obj or .stl which can be imported into your 3D software of choice.
- Notes: quality of scans are not perfect, and also depends on the object being scanned and effort put into the scan.
