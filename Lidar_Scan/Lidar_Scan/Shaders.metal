//
//  Shaders.metal
//  Lidar_Scan
//
//  Created by Sean Evpak on 10/5/26.
//

#include <metal_stdlib>
using namespace metal;

struct CameraVertexOut {
    float4 position [[position]];
    float2 uv; // where to read from in the camera image
};

// draws one triangle big enough to cover the whole screen, so there's no
// vertex buffer at all, the corners are picked off the vertex id.
// viewToImage maps a spot on the screen to the matching spot in the camera
// image, which handles the phone's rotation and the image being cropped
// to fit the screen's shape
vertex CameraVertexOut cameraVertex(uint vid [[vertex_id]],
                                    constant float3x3 &viewToImage [[buffer(0)]]) {
    // (-1,-1), (3,-1), (-1,3). the screen is -1 to 1 both ways, so this
    // covers it and the extra gets clipped off
    float2 ndc = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);

    // screen position as 0 to 1 with (0,0) at the top left, which is the
    // convention ARKit's display transform expects
    float2 viewUV = float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);

    CameraVertexOut out;
    out.position = float4(ndc, 0, 1);
    out.uv = (viewToImage * float3(viewUV, 1)).xy;
    return out;
}

// the camera hands us YCbCr instead of RGB: brightness (Y) at full res in
// one texture, and color (Cb, Cr) at half res in a second one. convert to
// RGB here using the standard BT.601 numbers
fragment float4 cameraFragment(CameraVertexOut in [[stage_in]],
                               texture2d<float> yTexture [[texture(0)]],
                               texture2d<float> cbcrTexture [[texture(1)]]) {
    constexpr sampler s(filter::linear);
    float y = yTexture.sample(s, in.uv).r;
    float2 cbcr = cbcrTexture.sample(s, in.uv).rg - 0.5;
    return float4(y + 1.402 * cbcr.y,
                  y - 0.344 * cbcr.x - 0.714 * cbcr.y,
                  y + 1.772 * cbcr.x,
                  1);
}

struct PointVertexOut {
    float4 position [[position]];
    float size [[point_size]]; // how big the dot is, in pixels
};

// places one saved point. viewProjection is the camera's position and
// lens packed into one matrix, multiplying by it turns a world space point
// into a spot on the screen. a plain function instead of the vertex
// function itself so the AR version below can use it too, Metal doesn't
// let one vertex function call another
static PointVertexOut placePoint(float3 p, float4x4 viewProjection, float2 pointSize) {
    PointVertexOut out;
    out.position = viewProjection * float4(p, 1);
    // w comes out as the point's distance in front of the camera, so
    // dividing by it makes close dots big and far dots small. pointSize.x
    // is the overall size, pointSize.y is the falloff: 1 is real
    // perspective, higher makes far dots shrink faster. Renderer picks both
    out.size = clamp(pointSize.x / pow(out.position.w, pointSize.y), 1.0, 12.0);
    return out;
}

vertex PointVertexOut pointVertex(uint vid [[vertex_id]],
                                  const device float3 *points [[buffer(0)]],
                                  constant float4x4 &viewProjection [[buffer(1)]],
                                  constant float2 &pointSize [[buffer(2)]]) {
    return placePoint(points[vid], viewProjection, pointSize);
}

// what the AR point shader needs to know about this frame's LiDAR depth
struct DepthCheck {
    float4x4 worldToCamera; // undoes the camera's pose
    float3x3 intrinsics;    // lens math scaled to the depth map
    float margin;           // how far behind the real surface still counts as visible
};

// same as pointVertex but for AR mode: dots behind what the camera sees
// right now (the far side of an object) don't get drawn, so they don't
// cover up the side you're scanning. works out which depth pixel the dot
// lands on, same math as TSDF.swift, and compares distances
vertex PointVertexOut pointVertexAR(uint vid [[vertex_id]],
                                    const device float3 *points [[buffer(0)]],
                                    constant float4x4 &viewProjection [[buffer(1)]],
                                    constant float2 &pointSize [[buffer(2)]],
                                    constant DepthCheck &check [[buffer(3)]],
                                    texture2d<float> depth [[texture(0)]]) {
    PointVertexOut out = placePoint(points[vid], viewProjection, pointSize);
    float4 c = check.worldToCamera * float4(points[vid], 1);
    // ARKit's camera looks down -z
    float ahead = -c.z;
    if (ahead <= 0) return out;
    float u = check.intrinsics[0][0] * c.x / ahead + check.intrinsics[2][0];
    float v = check.intrinsics[1][1] * -c.y / ahead + check.intrinsics[2][1];
    // off the edge of the depth map, nothing to compare with, leave it
    if (u < 0 || v < 0 || u >= depth.get_width() || v >= depth.get_height()) return out;
    float d = depth.read(uint2(u, v)).r;
    if (d > 0 && ahead > d + check.margin) {
        // put it outside the screen box (-1 to 1) so the GPU skips it
        out.position = float4(2, 2, 2, 1);
    }
    return out;
}

// every dot is the same solid cyan for now
fragment float4 pointFragment() {
    return float4(0, 1, 1, 1);
}

struct MeshVertexOut {
    float4 position [[position]];
    float3 world; // where this spot is in the world, for the shading below
};

// same as pointVertex but for the mesh's corners. the triangles get
// filled in between them by the GPU
vertex MeshVertexOut meshVertex(uint vid [[vertex_id]],
                                const device float3 *vertices [[buffer(0)]],
                                constant float4x4 &viewProjection [[buffer(1)]]) {
    MeshVertexOut out;
    out.position = viewProjection * float4(vertices[vid], 1);
    out.world = vertices[vid];
    return out;
}

// light grey, darker the more a triangle turns away from a light up and
// off to the side. dfdx / dfdy are how much the world position changes
// to the next pixel over and down, both lie flat on the triangle, so
// crossing them gives the way it faces without storing normals. that's
// also why each triangle shows up as its own flat facet. abs() so both
// sides of a wall get lit. light direction and numbers are tune by eye
fragment float4 meshFragment(MeshVertexOut in [[stage_in]]) {
    float3 n = normalize(cross(dfdx(in.world), dfdy(in.world)));
    float light = 0.35 + 0.65 * abs(dot(n, normalize(float3(0.4, 1.0, 0.6))));
    return float4(float3(0.85) * light, 1);
}
