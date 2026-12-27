//
//  Renderer.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 10/5/26.
//

import MetalKit
import ARKit
import simd

/// Draws into an `MTKView` every screen refresh. In `.ar` mode that's the
/// camera feed with the dots on top, using ARKit's camera. In `.viewer`
/// mode there's no camera feed, just the dots on grey, using an
/// `OrbitCamera` so saved scans can be looked at from any angle.
final class Renderer: NSObject, MTKViewDelegate {
    enum Mode {
        case ar(ARSession)
        case viewer(OrbitCamera)
    }

    private let mode: Mode
    private let commandQueue: MTLCommandQueue
    private let cameraPipeline: MTLRenderPipelineState
    private let pointPipeline: MTLRenderPipelineState
    // AR mode version that hides dots behind the real surface, see pointVertexAR
    private let arPointPipeline: MTLRenderPipelineState
    private let meshPipeline: MTLRenderPipelineState
    // makes closer dots hide the ones behind them instead of whichever got
    // drawn last winning
    private let depthState: MTLDepthStencilState

    // turns ARKit's camera buffers into Metal textures without copying
    // the pixels. only used in .ar mode
    private let textureCache: CVMetalTextureCache

    // world space points to draw as dots, empty until someone hands us some
    var points: [simd_float3] = []
    // which way each point's surface faces, AR mode only (see pointVertexAR)
    var normals: [simd_float3] = []

    // a mesh to draw as solid triangles, viewer only. copied to the GPU once
    // when it's set instead of every frame like the points, since it's big
    var mesh: Mesh? {
        didSet {
            guard let mesh, !mesh.triangles.isEmpty else { meshBuffers = nil; return }
            let vertices = device.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<simd_float3>.stride)!
            // SIMD3<UInt32> is padded out to 4 numbers (16 bytes) but the GPU
            // reads corner numbers 3 at a time with no gaps, so copy them into
            // a plain list first. found this out from a bug: the padding got
            // read as corner 0 and made a big fan of spikes
            let flat = mesh.triangles.flatMap { [$0.x, $0.y, $0.z] }
            let indices = device.makeBuffer(bytes: flat, length: flat.count * MemoryLayout<UInt32>.stride)!
            meshBuffers = (vertices, indices, flat.count)
        }
    }
    private var meshBuffers: (vertices: MTLBuffer, indices: MTLBuffer, count: Int)?
    private let device: MTLDevice

    init(view: MTKView, mode: Mode) {
        let device = view.device!
        self.device = device
        self.mode = mode
        commandQueue = device.makeCommandQueue()!

        if case .viewer = mode {
            // grey void instead of camera feed
            view.clearColor = MTLClearColor(red: 0.18, green: 0.18, blue: 0.19, alpha: 1)
        }

        // the pipeline is the compiled vertex + fragment shader pair from
        // Shaders.metal, plus the pixel format it's drawing into
        let library = device.makeDefaultLibrary()!
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "cameraVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "cameraFragment")
        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        // give the view a depth buffer. both pipelines have to know about it
        // since they draw into the same pass
        view.depthStencilPixelFormat = .depth32Float
        descriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
        cameraPipeline = try! device.makeRenderPipelineState(descriptor: descriptor)

        // same thing for the dots, just swap in the point shaders. drawing
        // into the same screen so the pixel format stays the same
        descriptor.vertexFunction = library.makeFunction(name: "pointVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "pointFragment")
        pointPipeline = try! device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.vertexFunction = library.makeFunction(name: "pointVertexAR")
        arPointPipeline = try! device.makeRenderPipelineState(descriptor: descriptor)

        // and for the mesh's triangles
        descriptor.vertexFunction = library.makeFunction(name: "meshVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "meshFragment")
        meshPipeline = try! device.makeRenderPipelineState(descriptor: descriptor)

        // keep a dot only if it's closer than whatever is already at that
        // pixel, and remember its depth for the next dot
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: depthDescriptor)!

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        textureCache = cache!

        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let passDescriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor)
        else { return }

        let orientation = view.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait

        // the only stuff that's different between the modes: whether the
        // camera feed gets drawn, and where viewProjection comes from. the
        // dot drawing below is the same either way
        var viewProjection: simd_float4x4
        var liveTextures: (CVMetalTexture, CVMetalTexture)? = nil
        // this frame's LiDAR depth, for hiding dots on the far side. AR only
        var liveDepth: CVMetalTexture? = nil
        var depthCheck: DepthCheck? = nil

        switch mode {
        case .ar(let session):
            guard let frame = session.currentFrame,
                  let yTexture = makeTexture(from: frame.capturedImage, plane: 0, format: .r8Unorm),
                  let cbcrTexture = makeTexture(from: frame.capturedImage, plane: 1, format: .rg8Unorm)
            else {
                encoder.endEncoding()
                commandBuffer.present(drawable)
                commandBuffer.commit()
                return
            }
            liveTextures = (yTexture, cbcrTexture)

            // ARKit gives us a transform from camera image coordinates to screen
            // coordinates that accounts for rotation and cropping. we need the
            // other direction (screen -> image) so invert it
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

            // where the camera is right now (view) times what its lens does
            // (projection). zNear/zFar are just how close and how far
            // something can be and still get drawn
            viewProjection = frame.camera.projectionMatrix(for: orientation, viewportSize: view.bounds.size, zNear: 0.001, zFar: 1000)
                * frame.camera.viewMatrix(for: orientation)

            // smoothed depth, the raw one flickers (see ARScanView)
            if let depthMap = (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap,
               let texture = makeTexture(from: depthMap, plane: 0, format: .r32Float) {
                liveDepth = texture
                let width = CVPixelBufferGetWidth(depthMap), height = CVPixelBufferGetHeight(depthMap)
                depthCheck = DepthCheck(worldToCamera: frame.camera.transform.inverse,
                                        intrinsics: frame.depthIntrinsics(width: width, height: height),
                                        cameraPosition: simd_make_float3(frame.camera.transform.columns.3))
            }

        case .viewer(let camera):
            let size = view.drawableSize
            let aspect = Float(size.width / max(size.height, 1))
            viewProjection = camera.viewProjection(aspect: aspect)
        }

        if let meshBuffers {
            encoder.setRenderPipelineState(meshPipeline)
            encoder.setDepthStencilState(depthState)
            // scans are open surfaces, not closed objects, so the back
            // side of a wall can face you. draw both sides
            encoder.setCullMode(.none)
            encoder.setVertexBuffer(meshBuffers.vertices, offset: 0, index: 0)
            encoder.setVertexBytes(&viewProjection, length: MemoryLayout<simd_float4x4>.size, index: 1)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: meshBuffers.count,
                                          indexType: .uint32, indexBuffer: meshBuffers.indices, indexBufferOffset: 0)
        }

        // dots on top. this copies every point to the GPU every frame, fine
        // for now (100k points is ~1.6MB). if scans get into the millions,
        // keep one buffer around and only copy in the new points
        if !points.isEmpty,
           let pointBuffer = view.device?.makeBuffer(bytes: points, length: points.count * MemoryLayout<simd_float3>.stride) {
            // the camera pass ran with Metal's default depth state, which
            // doesn't write depth, so the feed never hides any dots
            if var depthCheck, let liveDepth, normals.count == points.count,
               let normalBuffer = view.device?.makeBuffer(bytes: normals, length: normals.count * MemoryLayout<simd_float3>.stride) {
                encoder.setRenderPipelineState(arPointPipeline)
                encoder.setVertexBuffer(normalBuffer, offset: 0, index: 4)
                encoder.setVertexBytes(&depthCheck, length: MemoryLayout<DepthCheck>.stride, index: 3)
                encoder.setVertexTexture(CVMetalTextureGetTexture(liveDepth), index: 0)
            } else {
                encoder.setRenderPipelineState(pointPipeline)
            }
            encoder.setDepthStencilState(depthState)
            encoder.setVertexBuffer(pointBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&viewProjection, length: MemoryLayout<simd_float4x4>.size, index: 1)
            // (overall size, falloff), see pointVertex. AR keeps real
            // perspective. the viewer exaggerates near vs far so you can
            // tell the front from the back while spinning a scan. tune by eye
            var pointSize: simd_float2
            if case .viewer = mode {
                pointSize = simd_float2(1.5, 2)
            } else {
                pointSize = simd_float2(2.5, 1)
            }
            encoder.setVertexBytes(&pointSize, length: MemoryLayout<simd_float2>.size, index: 2)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: points.count)
        }

        encoder.endEncoding()

        // the textures point straight at ARKit's camera memory, so hold on
        // to them until the GPU is done reading or they can get recycled
        // out from under it
        if let liveTextures {
            commandBuffer.addCompletedHandler { _ in _ = (liveTextures, liveDepth) }
        }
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

// matches DepthCheck in Shaders.metal. simd types line up with Metal's in
// memory (float3x3 is 3 padded columns on both sides), so it can be copied
// straight over
struct DepthCheck {
    var worldToCamera: simd_float4x4
    var intrinsics: simd_float3x3
    var cameraPosition: simd_float3
}
