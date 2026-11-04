# capstone-lidar-app

## About

An iOS app that uses the LiDAR sensor on newer iPhone Pro models to scan real objects. The end goal is exporting a scan as a 3D model (OBJ/STL) at real world scale so it can be opened in SolidWorks, Blender or any other 3D modelling software that supports those file types.

Right now it builds a point cloud live while you scan. Each frame it reads ARKit's depth map, throws out low confidence and out of range points (only keeps stuff 15 to 80 cm away), converts the rest into world space, and dedupes them on a 5 mm grid. The points get drawn over the camera feed with Metal so you can see what's been captured as you move around. Only points inside the circle in the middle of the screen get kept, and the slider at the bottom changes how big it is. There's a record/stop button at the bottom, reset and save buttons in the top right, and a library button in the top left.

Saved scans show up in the library with the date and how many points they have. Tapping one opens it in a grey void instead of over the camera, since an old scan can't be lined back up with the real world. Drag with one finger to spin it, two fingers to move it around, and pinch to zoom. The button in the top right puts the view back to how it started. Swipe left on a scan in the library to delete it.

Technologies used:

- Swift
- ARKit
- Metal / MetalKit
- simd
- SwiftUI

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
4. Allow camera access when it asks.
