//
//  OrbitCamera.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 10/28/26.
//

import simd

/// A pretend camera for looking at saved scans, since there's no ARKit
/// session handing us one. It always points at `target` and moves around it
/// on an invisible ball: yaw spins it left/right, pitch tilts it up/down,
/// distance is how far out it sits.
final class OrbitCamera {
    // the spot we're looking at
    var target: simd_float3 = .zero
    // metres from the target to the camera
    var distance: Float = 1.0
    // spin around the vertical axis, in radians
    var yaw: Float = 0
    // tilt up/down, in radians. capped below so it can't go over the top
    var pitch: Float = OrbitCamera.startPitch

    // a little above the scan looking down, so it doesn't open dead side on
    private static let startPitch: Float = 0.3

    // stop just short of straight up/down, right at vertical "which way is
    // right" stops making sense and the camera flips
    private let minPitch: Float = -.pi / 2 + 0.05
    private let maxPitch: Float =  .pi / 2 - 0.05
    private let minDistance: Float = 0.05
    private let maxDistance: Float = 20

    // where the camera actually is. spherical coordinates, distance plus
    // two angles instead of x/y/z
    var eye: simd_float3 {
        let x = distance * cos(pitch) * sin(yaw)
        let y = distance * sin(pitch)
        let z = distance * cos(pitch) * cos(yaw)
        return target + simd_float3(x, y, z)
    }

    func orbit(dx: Float, dy: Float) {
        yaw   += dx
        pitch = max(minPitch, min(maxPitch, pitch + dy))
    }

    func zoom(scale: Float) {
        distance = max(minDistance, min(maxDistance, distance / scale))
    }

    func pan(dx: Float, dy: Float) {
        // move the target along the camera's right and up so a drag feels
        // like it slides the whole scene with your finger
        let forward = normalize(target - eye)
        let right = normalize(cross(forward, simd_float3(0, 1, 0)))
        let up = cross(right, forward)
        target += right * dx + up * dy
    }

    // aim at the middle of the scan, back up far enough to fit all of it,
    // and go back to the starting angle. runs when a scan opens and when
    // you hit reset view
    func frame(points: [simd_float3]) {
        yaw = 0
        pitch = OrbitCamera.startPitch
        guard !points.isEmpty else { return }
        var lo = points[0], hi = points[0]
        for p in points {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        target = (lo + hi) * 0.5
        let extent = length(hi - lo)
        distance = max(0.3, extent * 1.2)
    }

    // same job as ARKit's projectionMatrix * viewMatrix in AR mode, turns a
    // world space point into a spot on the screen
    func viewProjection(aspect: Float) -> simd_float4x4 {
        projection(aspect: aspect) * view()
    }

    // standard look-at matrix, same math as GLKMatrix4MakeLookAt. moves the
    // world so the camera sits at the middle looking straight ahead
    private func view() -> simd_float4x4 {
        let eye = self.eye
        let f = normalize(target - eye)                   // forward
        let s = normalize(cross(f, simd_float3(0, 1, 0))) // right
        let u = cross(s, f)                               // up
        // simd matrices are column-major, so each simd_float4 here is a
        // column. textbooks usually write it the other way
        return simd_float4x4(
            simd_float4( s.x,  u.x, -f.x, 0),
            simd_float4( s.y,  u.y, -f.y, 0),
            simd_float4( s.z,  u.z, -f.z, 0),
            simd_float4(-dot(s, eye), -dot(u, eye), dot(f, eye), 1)
        )
    }

    // perspective, makes far stuff smaller. Metal wants depth to come out
    // 0 to 1, not -1 to 1 like OpenGL, so this is the Metal version. a lot
    // of tutorials online use the OpenGL one
    private func projection(aspect: Float) -> simd_float4x4 {
        let fov: Float = .pi / 3     // 60 degrees top to bottom
        let near: Float = 0.01
        let far: Float = 100
        let f = 1 / tan(fov * 0.5)
        return simd_float4x4(
            simd_float4(f / aspect, 0, 0, 0),
            simd_float4(0, f, 0, 0),
            simd_float4(0, 0, far / (near - far), -1),
            simd_float4(0, 0, (far * near) / (near - far), 0)
        )
    }
}
