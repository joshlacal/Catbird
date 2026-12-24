#include <metal_stdlib>
using namespace metal;

struct StoryUniforms {
    float2 viewportPixels;
    float2 canvasSize;
    float pixelsPerUnit;
};

struct StoryLayerInstance {
    float2 center;
    float2 halfSize;
    float2 rotation;      // cosine, sine
    float opacity;
    float cornerRadius;
};

struct StoryBackgroundUniforms {
    float2 start;
    float2 end;
    float radius;
    uint shape;           // 0 linear, 1 radial, 2 angular
    uint stopCount;
};

struct StoryGradientStop {
    float4 color;
    float position;
};

/// Fits the canvas in the middle of the viewport.
static float4 story_clip_position(float2 canvas, constant StoryUniforms &uniforms) {
    float2 pixels = (canvas - uniforms.canvasSize * 0.5f) * uniforms.pixelsPerUnit;
    float2 clip = pixels / uniforms.viewportPixels * 2.0f;
    return float4(clip.x, -clip.y, 0.0f, 1.0f);
}

static float2 story_corner(uint vertexID) {
    return float2((vertexID & 1) ? 1.0f : -1.0f, (vertexID >> 1) ? 1.0f : -1.0f);
}

// MARK: - Background

struct StoryBackgroundVertex {
    float4 position [[position]];
    float2 unit;
};

vertex StoryBackgroundVertex story_background_vertex(uint vertexID [[vertex_id]],
                                                     constant StoryUniforms &uniforms [[buffer(1)]]) {
    float2 unit = story_corner(vertexID) * 0.5f + 0.5f;
    StoryBackgroundVertex out;
    out.position = story_clip_position(unit * uniforms.canvasSize, uniforms);
    out.unit = unit;
    return out;
}

fragment float4 story_background_fragment(StoryBackgroundVertex in [[stage_in]],
                                          constant StoryUniforms &uniforms [[buffer(1)]],
                                          constant StoryBackgroundUniforms &background [[buffer(2)]],
                                          constant StoryGradientStop *stops [[buffer(3)]]) {
    uint last = background.stopCount - 1;
    if (last == 0) return float4(stops[0].color.rgb, 1.0f);

    // Measure in canvas units, so an angle or circle isn't stretched to 9:16.
    float2 point = in.unit * uniforms.canvasSize;
    float2 start = background.start * uniforms.canvasSize;
    float t = 0.0f;
    if (background.shape == 0) {
        float2 span = background.end * uniforms.canvasSize - start;
        t = dot(point - start, span) / max(dot(span, span), 1e-6f);
    } else if (background.shape == 1) {
        t = length(point - start) / max(background.radius * uniforms.canvasSize.x, 1e-6f);
    } else {
        float2 delta = point - start;
        t = fract(atan2(delta.y, delta.x) / (2.0f * M_PI_F) + 1.0f);
    }

    float3 color = stops[last].color.rgb;
    if (t <= stops[0].position) {
        color = stops[0].color.rgb;
    } else {
        for (uint i = 0; i < last; ++i) {
            if (t <= stops[i + 1].position) {
                float span = max(stops[i + 1].position - stops[i].position, 1e-6f);
                color = mix(stops[i].color.rgb, stops[i + 1].color.rgb, (t - stops[i].position) / span);
                break;
            }
        }
    }
    // Less than one step of noise hides the bands in a slow 8 bit gradient.
    float noise = fract(52.9829189f * fract(dot(in.position.xy, float2(0.06711056f, 0.00583715f))));
    return float4(saturate(color + (noise - 0.5f) / 255.0f), 1.0f);
}

// MARK: - Layers

struct StoryLayerVertex {
    float4 position [[position]];
    float2 local;
    float2 halfSize [[flat]];
    float opacity [[flat]];
    float cornerRadius [[flat]];
};

vertex StoryLayerVertex story_layer_vertex(uint vertexID [[vertex_id]],
                                           constant StoryLayerInstance &layer [[buffer(0)]],
                                           constant StoryUniforms &uniforms [[buffer(1)]]) {
    // One extra pixel on every side leaves room for a smooth edge.
    float2 local = story_corner(vertexID) * (layer.halfSize + 1.0f / uniforms.pixelsPerUnit);
    float2 turned = float2(local.x * layer.rotation.x - local.y * layer.rotation.y,
                           local.x * layer.rotation.y + local.y * layer.rotation.x);
    StoryLayerVertex out;
    out.position = story_clip_position(layer.center + turned, uniforms);
    out.local = local;
    out.halfSize = layer.halfSize;
    out.opacity = layer.opacity;
    out.cornerRadius = layer.cornerRadius;
    return out;
}

fragment float4 story_layer_fragment(StoryLayerVertex in [[stage_in]],
                                     constant StoryUniforms &uniforms [[buffer(1)]],
                                     texture2d<float> image [[texture(0)]],
                                     sampler imageSampler [[sampler(0)]]) {
    // Signed distance to a rounded rectangle, for smooth turned edges.
    float radius = clamp(in.cornerRadius, 0.0f, min(in.halfSize.x, in.halfSize.y));
    float2 edge = abs(in.local) - in.halfSize + radius;
    float distance = length(max(edge, 0.0f)) + min(max(edge.x, edge.y), 0.0f) - radius;
    float coverage = saturate(0.5f - distance * uniforms.pixelsPerUnit);
    // Textures hold premultiplied color, so one factor scales all of it.
    return image.sample(imageSampler, in.local / in.halfSize * 0.5f + 0.5f) * (coverage * in.opacity);
}
