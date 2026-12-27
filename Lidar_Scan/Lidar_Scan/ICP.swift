//
//  ICP.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import Foundation
import simd

// lines the recorded frames up with each other so walls don't come out
// doubled. straight port of icp / line_up in tools/rebuild_scan.py, same
// settings. frame to model, the KinectFusion way: each frame gets lined up
// against everything lined up before it, then added in
nonisolated enum ICP {
    // guesses to tune, same as rebuild_scan.py
    static let matchDistance: Float = 0.03  // pairs farther apart than 3cm don't count
    static let modelEvery = 10              // rebuild the model every 10 frames
    static let rounds = 20
    static let pointStride = 4              // every 4th pixel each way is plenty for lining up
    static let averageVoxel: Float = 0.005  // 5mm, same as the live dedupe

    /// Fixed poses for every frame, and which frames to keep (false = ICP
    /// wanted to move it more than 3cm, so it's left out). progress goes 0 to 1.
    // works on a plain [RecordedFrame] (the checks) or a FrameFile (the app)
    static func lineUp<Recording: RandomAccessCollection<RecordedFrame>>(
        _ frames: Recording, progress: (Double) -> Void = { _ in }
    ) -> (poses: [simd_float4x4], keep: [Bool]) where Recording.Index == Int {
        var fixed = frames.map(\.pose)
        var keep = [Bool](repeating: true, count: frames.count)
        // running sum + count of the points in each 5mm cube. the model is
        // each cube's average. python re-averages everything each time,
        // adding as we go comes out the same and is way faster
        var cubes: [Int64: SIMD4<Double>] = [:]
        var model: Model?

        for i in frames.indices {
            if Task.isCancelled { break }
            let frame = frames[i]
            let src = Frames.cameraPoints(frame, stride: pointStride)
            // start from ARKit's guess every time, starting from the last
            // frame's fix made them wander (see rebuild_scan.py)
            var T = frame.pose
            if let model {
                T = icp(Frames.balancedPoints(frame), start: T, model: model)
                // how far it moved the middle of the frame. too far means
                // ICP latched onto the wrong thing or ARKit was way off,
                // can't trust either so leave the frame out
                let middle = src.reduce(.zero, +) / Float(max(src.count, 1))
                let moved = simd_distance(simd_make_float3(T * SIMD4(middle, 1)),
                                          simd_make_float3(frame.pose * SIMD4(middle, 1)))
                keep[i] = !src.isEmpty && moved <= matchDistance
            }
            if keep[i] {
                fixed[i] = T
                for p in Frames.toWorld(T, src) {
                    cubes[cubeKey(p, size: averageVoxel), default: .zero] += SIMD4(Double(p.x), Double(p.y), Double(p.z), 1)
                }
            }
            if i % modelEvery == 0 && !cubes.isEmpty {
                let points = cubes.values.map { simd_float3(Float($0.x / $0.w), Float($0.y / $0.w), Float($0.z / $0.w)) }
                model = Model(points)
            }
            progress(Double(i + 1) / Double(frames.count))
        }
        return (fixed, keep)
    }

    /// Nudges pose T until the frame's points sit on the model's surface.
    /// Point to plane: each point only gets pulled straight toward the
    /// surface it matched, not toward one exact model point.
    static func icp(_ src: [simd_float3], start: simd_float4x4, model: Model) -> simd_float4x4 {
        var T = start
        var match = [Int32](repeating: -1, count: src.count)
        for _ in 0..<rounds {
            let p = Frames.toWorld(T, src)
            // finding the nearest model point is the slow part, so split
            // the points over all the cores. each chunk writes its own slots
            let chunks = 8
            match.withUnsafeMutableBufferPointer { out in
                DispatchQueue.concurrentPerform(iterations: chunks) { c in
                    for j in stride(from: c, to: p.count, by: chunks) {
                        out[j] = Int32(model.grid.nearest(to: p[j], within: matchDistance) ?? -1)
                    }
                }
            }
            let ok = match.indices.filter { match[$0] >= 0 }
            if ok.count < 100 { break }
            var center = SIMD3<Double>.zero
            for j in ok { center += SIMD3<Double>(p[j]) }
            center /= Double(ok.count)

            // how far each point is off its matched surface, along that
            // surface's normal. a tiny turn w around center plus a slide t
            // changes that by w·((p - center) × n) + t·n.
            //
            // only turning around up (y) is allowed, not tipping or rolling.
            // ARKit gets "down" exactly from the phone's motion sensors, and
            // letting ICP tip frames made the whole scan tilt 2.6° on fan4.
            // turning only around y means w = (0, wy, 0), so the turn part
            // is just wy times the y part of (p - center) × n. that leaves
            // 4 unknowns (wy and the 3 slides) instead of 6
            //
            // find the ones that get every point's offset closest to zero
            // (least squares): build H = sum of a aᵀ and b = sum of a·off,
            // then solve H x = -b
            var H = [Double](repeating: 0, count: 16)
            var b = [Double](repeating: 0, count: 4)
            for j in ok {
                let pj = SIMD3<Double>(p[j])
                let q = SIMD3<Double>(model.points[Int(match[j])])
                let n = SIMD3<Double>(model.normals[Int(match[j])])
                let off = simd_dot(pj - q, n)
                let r = simd_cross(pj - center, n)
                let a = [r.y, n.x, n.y, n.z]
                for row in 0..<4 {
                    b[row] += a[row] * off
                    for col in 0..<4 { H[row * 4 + col] += a[row] * a[col] }
                }
            }
            // a little extra on the diagonal so directions the surface can't
            // pin down (sliding along a flat wall) stay put instead of going wild
            for d in 0..<4 { H[d * 4 + d] += 1e-6 * Double(ok.count) }
            let x = solve(H, b.map { -$0 })

            let w = SIMD3<Float>(0, Float(x[0]), 0)
            let t = SIMD3<Float>(Float(x[1]), Float(x[2]), Float(x[3]))
            // turn by the length of w around w's direction (a "rotation vector")
            let angle = simd_length(w)
            let R = angle > 0 ? simd_float3x3(simd_quatf(angle: angle, axis: w / angle)) : matrix_identity_float3x3
            let c = SIMD3<Float>(center)
            var step = matrix_identity_float4x4
            step.columns.0 = SIMD4(R.columns.0, 0)
            step.columns.1 = SIMD4(R.columns.1, 0)
            step.columns.2 = SIMD4(R.columns.2, 0)
            // turn around center instead of around the origin, then slide
            step.columns.3 = SIMD4(c - R * c + t, 1)
            T = step * T
            if x.reduce(0, { $0 + $1 * $1 }).squareRoot() < 1e-6 { break }
        }
        return T
    }

    // squash the 3 cube numbers into one Int64 like rebuild_scan.py does.
    // +2^20 so negative cube numbers fit in 21 bits
    static func cubeKey(_ p: simd_float3, size: Float) -> Int64 {
        let c = SIMD3<Int64>(Int64((p.x / size).rounded(.down)), Int64((p.y / size).rounded(.down)),
                             Int64((p.z / size).rounded(.down))) &+ (1 << 20)
        return (c.x << 42) | (c.y << 21) | c.z
    }

    // solves H x = b, H is n x n stored row by row. plain Gaussian elimination: subtract
    // rows to make zeros below the diagonal, then work back up. swaps in
    // the biggest row first each step so it doesn't divide by something tiny
    static func solve(_ H: [Double], _ b: [Double]) -> [Double] {
        let n = b.count
        var m = H, v = b
        for col in 0..<n {
            let pivot = (col..<n).max { abs(m[$0 * n + col]) < abs(m[$1 * n + col]) }!
            if pivot != col {
                for k in 0..<n { m.swapAt(col * n + k, pivot * n + k) }
                v.swapAt(col, pivot)
            }
            for row in (col + 1)..<n {
                let f = m[row * n + col] / m[col * n + col]
                for k in col..<n { m[row * n + k] -= f * m[col * n + k] }
                v[row] -= f * v[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in (0..<n).reversed() {
            var s = v[row]
            for k in (row + 1)..<n { s -= m[row * n + k] * x[k] }
            x[row] = s / m[row * n + row]
        }
        return x
    }

    /// The points everything gets lined up against, with which way the
    /// surface faces at each one.
    struct Model {
        let points: [simd_float3]
        let grid: PointGrid
        let normals: [simd_float3]

        init(_ points: [simd_float3]) {
            self.points = points
            // 1cm cubes: the 12 nearest neighbors (normals) are usually in
            // the cubes right around a point, and nearest(within: 3cm) only
            // looks farther out when nothing's close
            let grid = PointGrid(points, cell: 0.01)
            self.grid = grid
            var normals = [simd_float3](repeating: .zero, count: points.count)
            let chunks = 8
            normals.withUnsafeMutableBufferPointer { out in
                DispatchQueue.concurrentPerform(iterations: chunks) { c in
                    for j in stride(from: c, to: points.count, by: chunks) {
                        out[j] = ICP.normal(of: grid.nearest(to: points[j], count: 12, within: 0.03).map { points[$0] })
                    }
                }
            }
            self.normals = normals
        }
    }

    // same idea as the plane fit in measure_scan.py, on just a few nearby
    // points: the direction they spread out the least in is the way the
    // surface faces. that's the eigenvector with the smallest eigenvalue of
    // their covariance matrix
    static func normal(of near: [simd_float3]) -> simd_float3 {
        if near.count < 3 { return .zero }
        let mean = near.reduce(.zero, +) / Float(near.count)
        var C = simd_float3x3()
        for p in near {
            let d = p - mean
            C += simd_float3x3(columns: (d * d.x, d * d.y, d * d.z))
        }
        return smallestEigenvector(C)
    }

    // closed form for a symmetric 3x3, from the "3x3 matrices" part of
    // Wikipedia's "Eigenvalue algorithm" page: shift and scale the matrix so
    // the eigenvalues come out of a cos(), take the smallest one λ, then the
    // eigenvector is perpendicular to the rows of (C - λI), so cross two rows
    static func smallestEigenvector(_ C: simd_float3x3) -> simd_float3 {
        let a = simd_double3x3(columns: (SIMD3<Double>(C.columns.0), SIMD3<Double>(C.columns.1),
                                         SIMD3<Double>(C.columns.2)))
        let d = SIMD3<Double>(a[0][0], a[1][1], a[2][2])  // the diagonal
        let p1: Double = a[0][1] * a[0][1] + a[0][2] * a[0][2] + a[1][2] * a[1][2]
        let q: Double = d.sum() / 3
        let p2: Double = simd_length_squared(d - q) + 2 * p1
        let p = (p2 / 6).squareRoot()
        if p < 1e-15 { return .zero }  // all the points on top of each other
        let B = (a - q * matrix_identity_double3x3) * (1 / p)
        let r = min(1, max(-1, B.determinant / 2))
        let smallest = q + 2 * p * cos(acos(r) / 3 + 2 * Double.pi / 3)
        let M = a - smallest * matrix_identity_double3x3
        // rows of M (it's symmetric so columns work the same). pick the
        // longest cross product, the others can be near zero
        let rows = [M[0], M[1], M[2]]
        let candidates = [simd_cross(rows[0], rows[1]), simd_cross(rows[0], rows[2]), simd_cross(rows[1], rows[2])]
        let best = candidates.max { simd_length_squared($0) < simd_length_squared($1) }!
        let len = simd_length(best)
        return len > 0 ? simd_float3(best * (1 / len)) : .zero
    }
}

/// Points sorted into cubes so "what's near here" only looks at a few cubes
/// instead of every point. Stands in for scipy's cKDTree in the python version.
nonisolated struct PointGrid {
    let cell: Float
    let points: [simd_float3]
    // which points are in each cube: a range into `order`
    private var ranges: [Int64: Range<Int>] = [:]
    private var order: [Int32] = []

    init(_ points: [simd_float3], cell: Float) {
        self.cell = cell
        self.points = points
        let keys = points.map { ICP.cubeKey($0, size: cell) }
        order = points.indices.map(Int32.init).sorted { keys[Int($0)] < keys[Int($1)] }
        var start = 0
        while start < order.count {
            let key = keys[Int(order[start])]
            var end = start + 1
            while end < order.count && keys[Int(order[end])] == key { end += 1 }
            ranges[key] = start..<end
            start = end
        }
    }

    // calls body with every point index in the cubes exactly r cubes away
    // from p's cube (a hollow shell, r = 0 is just p's own cube)
    private func forShell(_ p: simd_float3, _ r: Int, _ body: (Int) -> Void) {
        let c = ICP.cubeKey(p, size: cell)
        for dx in -r...r { for dy in -r...r { for dz in -r...r {
            if max(abs(dx), abs(dy), abs(dz)) != r { continue }
            // neighbor cube's key is just the key plus the offset in each slot
            let key = c + (Int64(dx) << 42) + (Int64(dy) << 21) + Int64(dz)
            guard let range = ranges[key] else { continue }
            for k in range { body(Int(order[k])) }
        }}}
    }

    // nearest point within maxDist, or nil. checks shells of cubes going
    // out. anything past shell r is at least r cubes away, so once the best
    // found is closer than that we can stop
    func nearest(to p: simd_float3, within maxDist: Float) -> Int? {
        var best = -1
        var bestDist = maxDist * maxDist
        let maxR = Int((maxDist / cell).rounded(.up))
        for r in 0...maxR {
            forShell(p, r) { j in
                let d = simd_distance_squared(p, points[j])
                if d <= bestDist { bestDist = d; best = j }
            }
            let reach = Float(r) * cell
            if best >= 0 && bestDist <= reach * reach { break }
        }
        return best >= 0 ? best : nil
    }

    // the count nearest points (including p itself if it's in the grid),
    // only looking out to maxDist
    func nearest(to p: simd_float3, count: Int, within maxDist: Float) -> [Int] {
        var found: [(d: Float, j: Int)] = []
        let maxR = Int((maxDist / cell).rounded(.up))
        for r in 0...maxR {
            forShell(p, r) { j in found.append((simd_distance_squared(p, points[j]), j)) }
            if found.count >= count {
                found.sort { $0.d < $1.d }
                let reach = Float(r) * cell
                if found[count - 1].d <= reach * reach { break }
            }
        }
        found.sort { $0.d < $1.d }
        return found.prefix(count).filter { $0.d <= maxDist * maxDist }.map(\.j)
    }
}
