# Updated Project Plan: 9/8

## Where I'm at

Got the app running on my phone today. It opens straight to the camera and runs an ARKit session with the LiDAR mesh drawing over everything in view. Signing works, it installs on device, and the camera permission is set up. So the basic phase 0 setup is done.

## What changed

After getting this working I realized ARKit already handles a lot of what I was planning to build myself (world tracking, a live mesh, exporting to OBJ). The part that is actually mine to build is getting real resolution out of the scan, since the LiDAR sensor is only 256x192. Most of the work should go there.

Two changes to the plan:

1. Move export into the MVP. The whole point of the app is getting a model into SolidWorks or Blender, so a scan I can only rotate around inside the app does not really prove the idea works. Export is also pretty easy with Model I/O.

2. Move the scan library out of the MVP. It is mostly UI work and it does not need to happen until the scanning pipeline is solid.

## Plan

1. (done) ARKit session running on device
2. Skeleton: pull ARKit's built in mesh, export it to OBJ and STL, confirm it opens in Blender and SolidWorks at the right real world scale
3. Frame recorder: during a scan, save depth, confidence map, color image, and camera pose for each kept frame to disk
4. TSDF fusion and marching cubes, run against the recorded scans instead of live. This is the core of the project. Benchmark performance early so I know whether it can run on the phone or needs to run on a computer.
5. Bilateral upsampling to sharpen the depth against the camera image, plus baking color onto the mesh
6. Cleanup: outlier removal, hole filling, and decimation so the STL comes out watertight
7. Validation: scan a few different real objects, measure them by hand, and compare against the exported model to get an actual error number

## MVP

Scan an object and export an OBJ/STL that opens at the right scale in both Blender and SolidWorks, and that I have actually measured against the real object.

## Not in the MVP

- Scan library and viewing old scans in the app
- High fidelity models or perfect color
- The AR projection stretch goal. That is a separate track, only if there is time.
