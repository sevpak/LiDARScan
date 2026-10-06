//
//  Renderer.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 10/5/26.
//

import MetalKit
import ARKit
import simd

/// Draws into an `MTKView` every screen refresh. For now that's just the
/// camera feed, which is the part `ARView` used to do for us.
final class Renderer: NSObject, MTKViewDelegate {
    private let session: ARSession
    private let commandQueue: MTLCommandQueue
    private let cameraPipeline: MTLRenderPipelineState
    private let pointPipeline: MTLRenderPipelineState

    // turns ARKit's camera buffers into Metal textures without copying
    // the pixels
    private let textureCache: CVMetalTextureCache

    // world space points to draw as dots, empty until someone hands us some
    var points: [simd_float3] = []

    init(view: MTKView, session: ARSession) {
        let device = view.device!
        self.session = session
        commandQueue = device.makeCommandQueue()!

        // the pipeline is the compiled vertex + fragment shader pair from
        // Shaders.metal, plus the pixel format it's drawing into
        let library = device.makeDefaultLibrary()!
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "cameraVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "cameraFragment")
        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        cameraPipeline = try! device.makeRenderPipelineState(descriptor: descriptor)

        // same thing for the dots, just swap in the point shaders. drawing
        // into the same screen so the pixel format stays the same
        descriptor.vertexFunction = library.makeFunction(name: "pointVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "pointFragment")
        pointPipeline = try! device.makeRenderPipelineState(descriptor: descriptor)

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        textureCache = cache!

        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // the camera image is split into two planes, brightness (Y) and
        // color (CbCr), see cameraFragment in Shaders.metal
        guard let frame = session.currentFrame,
              let yTexture = makeTexture(from: frame.capturedImage, plane: 0, format: .r8Unorm),
              let cbcrTexture = makeTexture(from: frame.capturedImage, plane: 1, format: .rg8Unorm),
              let drawable = view.currentDrawable,
              let passDescriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor)
        else { return }

        // ARKit gives us a transform from camera image coordinates to screen
        // coordinates that accounts for rotation and cropping. we need the
        // other direction (screen -> image) so invert it
        let orientation = view.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait
        let viewToImage = frame.displayTransform(for: orientation, viewportSize: view.bounds.size).inverted()

        // CGAffineTransform is 2D (a, b, c, d, tx, ty). pack it into a 3x3
        // matrix so the shader can do one multiply
        var uvTransform = simd_float3x3(
            simd_float3(Float(viewToImage.a), Float(viewToImage.b), 0),
            simd_float3(Float(viewToImage.c), Float(viewToImage.d), 0),
            simd_float3(Float(viewToImage.tx), Float(viewToImage.ty), 1)
        )

        encoder.setRenderPipelineState(cameraPipeline)
        encoder.setVertexBytes(&uvTransform, length: MemoryLayout<simd_float3x3>.size, index: 0)
        encoder.setFragmentTexture(CVMetalTextureGetTexture(yTexture), index: 0)
        encoder.setFragmentTexture(CVMetalTextureGetTexture(cbcrTexture), index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // dots go on top of the camera image, so draw them second.
        // this copies every point to the GPU every frame, fine for now
        // (100k points is ~1.6MB). if scans get into the millions, keep one
        // buffer around and only copy in the new points
        if !points.isEmpty,
           let pointBuffer = view.device?.makeBuffer(bytes: points, length: points.count * MemoryLayout<simd_float3>.stride) {
            // where the camera is right now (view) times what its lens does
            // (projection). zNear/zFar are just how close and how far
            // something can be and still get drawn
            var viewProjection = frame.camera.projectionMatrix(for: orientation, viewportSize: view.bounds.size, zNear: 0.001, zFar: 1000)
                * frame.camera.viewMatrix(for: orientation)

            encoder.setRenderPipelineState(pointPipeline)
            encoder.setVertexBuffer(pointBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&viewProjection, length: MemoryLayout<simd_float4x4>.size, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: points.count)
        }

        encoder.endEncoding()

        // the textures point straight at ARKit's camera memory, so hold on
        // to them until the GPU is done reading or they can get recycled
        // out from under it
        commandBuffer.addCompletedHandler { _ in _ = (yTexture, cbcrTexture) }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func makeTexture(from pixelBuffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat) -> CVMetalTexture? {
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, plane)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, pixelBuffer, nil, format, width, height, plane, &texture)
        return texture
    }
}
