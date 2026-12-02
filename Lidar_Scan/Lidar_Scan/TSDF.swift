//
//  TSDF.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import Foundation
import simd

/// Fuses all the frames into one surface. The space gets cut into tiny cubes
/// (voxels) and each one keeps a running average of how far it is in front
/// of (+) or behind (-) the surface, from every frame that saw it. The
/// surface is wherever that flips from + to -, and MarchingCubes.swift turns
/// that into triangles. Same rules as Open3D's ScalableTSDFVolume, which
/// tools/make_mesh.py uses, so the two should come out the same.
nonisolated final class TSDFVolume {
    let voxel: Float  // size of one cube
    let trunc: Float  // how far in front of / behind the surface a frame gets a vote

    // only cubes near a surface are kept, in blocks of 16x16x16 so the empty
    // air doesn't take up memory. blocks are looked up by their 3 numbers.
    // 16 is Open3D's default, tried 8 and it came out a bit different from
    // make_mesh.py since a different set of cubes gets a vote
    static let side = 16
    // @unchecked Sendable: tells Swift it's ok to hand a block to another
    // thread. it can't check that itself, but it's safe since integrate only
    // ever gives each block to one thread at a time
    final class Block: @unchecked Sendable {
        // 2 bytes each instead of 4, half the memory (a truck scan's TSDF was
        // 2GB and got the app killed). Float16 has ~3 digits, plenty for a
        // number between -1 and 1 (0.001 of 1.2cm is 0.012mm). the count is
        // a whole number so UInt16, good up to 65535 frames
        var tsdf = [Float16](repeating: 0, count: side * side * side)   // -1 to 1, distance / trunc
        var weight = [UInt16](repeating: 0, count: side * side * side)  // how many frames voted, 0 = never seen
    }
    private(set) var blocks: [SIMD3<Int32>: Block] = [:]

    // same as make_mesh.py. smaller cubes = sharper but slower and noisier,
    // trunc about 4 cubes is the usual starting point
    init(voxel: Float = 0.003, trunc: Float = 0.012) {
        self.voxel = voxel
        self.trunc = trunc
    }

    var blockSize: Float { voxel * Float(Self.side) }

    func blockKey(_ p: simd_float3) -> SIMD3<Int32> {
        SIMD3<Int32>((p / blockSize).rounded(.down))
    }

    // where the middle of cube (x, y, z) of a block is in the world
    func center(_ key: SIMD3<Int32>, _ x: Int, _ y: Int, _ z: Int) -> simd_float3 {
        (simd_float3(key &* Int32(Self.side)) + simd_float3(Float(x), Float(y), Float(z)) + 0.5) * voxel
    }

    func integrate(_ f: RecordedFrame, pose: simd_float4x4) {
        // 1. which blocks this frame can say anything about: the ones within
        // trunc of a depth point. new ones get made empty
        var touched = Set<SIMD3<Int32>>()
        for p in Frames.toWorld(pose, Frames.cameraPoints(f)) {
            let lo = blockKey(p - trunc), hi = blockKey(p + trunc)
            for x in lo.x...hi.x { for y in lo.y...hi.y { for z in lo.z...hi.z {
                touched.insert(SIMD3(x, y, z))
            }}}
        }
        let list: [(SIMD3<Int32>, Block)] = touched.map { key in
            if let b = blocks[key] { return (key, b) }
            let b = Block()
            blocks[key] = b
            return (key, b)
        }

        // 2. every cube in those blocks: find the pixel it lands on and
        // compare its distance with that pixel's depth. blocks don't share
        // anything so they get split over all the cores
        let worldToCamera = pose.inverse
        let fx = f.intrinsics[0][0], fy = f.intrinsics[1][1]
        let cx = f.intrinsics[2][0], cy = f.intrinsics[2][1]
        let voxel = voxel, trunc = trunc  // copies, so the threads don't need self
        DispatchQueue.concurrentPerform(iterations: list.count) { n in
            let (key, block) = list[n]
            let corner = simd_float3(key &* Int32(Self.side))  // first cube of the block, in cube units
            for z in 0..<Self.side { for y in 0..<Self.side { for x in 0..<Self.side {
                // same as center(), written out so the threads don't need self
                let p = (corner + simd_float3(Float(x), Float(y), Float(z)) + 0.5) * voxel
                let c = worldToCamera * SIMD4(p, 1)
                // ARKit's camera looks down -z, so distance in front is -z
                let ahead = -c.z
                if ahead <= 0 { continue }
                // the opposite of cameraPoints: back to a pixel (image y is down)
                let u = fx * c.x / ahead + cx
                let v = fy * -c.y / ahead + cy
                let px = Int(u.rounded(.down)), py = Int(v.rounded(.down))
                if px < 0 || py < 0 || px >= f.width || py >= f.height { continue }
                guard let d = Frames.depth(f, x: px, y: py) else { continue }
                // depth is straight ahead distance, but the vote should be
                // along the ray through the pixel, which is a bit longer
                // off to the sides. Open3D does the same
                let rx = (Float(px) + 0.5 - cx) / fx, ry = (Float(py) + 0.5 - cy) / fy
                let sdf = (d - ahead) * (1 + rx * rx + ry * ry).squareRoot()
                // way behind the surface, this frame can't see there
                if sdf < -trunc { continue }
                let i = (z * Self.side + y) * Self.side + x
                // math in normal Floats, only stored small
                let w = Float(block.weight[i])
                if w >= 65535 { continue }
                block.tsdf[i] = Float16((Float(block.tsdf[i]) * w + min(1, sdf / trunc)) / (w + 1))
                block.weight[i] += 1
            }}}
        }
    }

    // for the checks in tools/mesh_check.swift: set every cube in a box
    // straight from a distance function instead of from frames
    func fill(min lo: simd_float3, max hi: simd_float3, _ sdf: (simd_float3) -> Float) {
        let a = blockKey(lo), b = blockKey(hi)
        for bx in a.x...b.x { for by in a.y...b.y { for bz in a.z...b.z {
            let key = SIMD3(bx, by, bz)
            let block = Block()
            for z in 0..<Self.side { for y in 0..<Self.side { for x in 0..<Self.side {
                let i = (z * Self.side + y) * Self.side + x
                block.tsdf[i] = Float16(Swift.max(-1, Swift.min(1, sdf(center(key, x, y, z)) / trunc)))
                block.weight[i] = 1
            }}}
            blocks[key] = block
        }}}
    }
}
