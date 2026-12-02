//
//  Thumbnail.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

/// Little picture of a scan for the library list. Drawn on the CPU with
/// CoreGraphics since it's tiny, looking straight at the scan from the
/// front (x across, y up, depth ignored), cyan dots on grey like the viewer.
/// Saved as X.png next to the scan so the library only has to load a few KB
/// per row instead of the whole point cloud.
nonisolated enum Thumbnail {
    static let size = 96
    private static let margin: CGFloat = 8
    // more than this many dots just fills the same pixels, so skip some
    private static let maxPoints = 20_000

    static func png(for points: [simd_float3]) -> Data? {
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let side = CGFloat(size)
        ctx.setFillColor(CGColor(red: 0x3A / 255, green: 0x3A / 255, blue: 0x3C / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))

        if !points.isEmpty {
            // box around the points on the x/y plane
            var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
            for p in points {
                lo = simd_min(lo, SIMD2(p.x, p.y))
                hi = simd_max(hi, SIMD2(p.x, p.y))
            }
            // same scale both ways so it doesn't get squished, and the box
            // centred in the square. a single point (or a flat line) has
            // zero size on a side, the max(…, tiny) stops a divide by zero
            let extent = max(hi.x - lo.x, hi.y - lo.y, 1e-6)
            let scale = (side - 2 * margin) / CGFloat(extent)
            let center = (lo + hi) / 2

            ctx.setFillColor(CGColor(red: 0, green: 1, blue: 1, alpha: 1))
            let step = max(1, points.count / maxPoints)
            for i in stride(from: 0, to: points.count, by: step) {
                // CoreGraphics has y going up like the scan, so no flip
                let x = side / 2 + CGFloat(points[i].x - center.x) * scale
                let y = side / 2 + CGFloat(points[i].y - center.y) * scale
                ctx.fill(CGRect(x: x.rounded(.down), y: y.rounded(.down), width: 1, height: 1))
            }
        }

        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
