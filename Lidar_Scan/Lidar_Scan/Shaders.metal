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
