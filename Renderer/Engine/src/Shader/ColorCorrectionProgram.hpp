#pragma once

#include <string_view>

namespace wallpaper::shader
{

// A self-contained version of the scene colour pass for incomplete shared
// resources. Keep the full-screen card, texture slots and parameter layout
// of the ordinary pass so that live edits use the same material.
inline constexpr std::string_view kColorCorrectionVertex = R"(
uniform mat4 g_ModelViewProjectionMatrix;
attribute vec3 a_Position;
attribute vec2 a_TexCoord;
varying vec2 v_TexCoord;

void main() {
    v_TexCoord = a_TexCoord;
    gl_Position = mul(vec4(a_Position, 1.0), g_ModelViewProjectionMatrix);
}
)";

inline constexpr std::string_view kColorCorrectionFragment = R"(
varying vec2 v_TexCoord;
uniform sampler2D g_Texture0;

#if COL
uniform vec4 g_Params;

// Rotate hue in sixths of a turn, then scale chroma and value. Working
// with chroma directly avoids dividing a dark pixel by its brightness.
vec3 adjustColor(vec3 pixel) {
    vec3 c = (pixel - 0.5) * g_Params.y + 0.5;
    float peak = max(c.r, max(c.g, c.b));
    float chroma = peak - min(c.r, min(c.g, c.b));
    if (chroma == 0.0 || peak == 0.0) return vec3(peak, peak, peak) * g_Params.x;
    float sector;
    if (peak == c.r) sector = (c.g - c.b) / chroma;
    else if (peak == c.g) sector = (c.b - c.r) / chroma + 2.0;
    else sector = (c.r - c.g) / chroma + 4.0;
    float hue = sector / 6.0 + g_Params.w;
    vec3 wheel = frac(vec3(hue, hue, hue) + vec3(0.0, 2.0/3.0, 1.0/3.0));
    vec3 rgb = clamp(abs(wheel * 6.0 - 3.0) - 1.0, 0.0, 1.0);
    return (peak - (1.0 - rgb) * (chroma * g_Params.z)) * g_Params.x;
}
#endif

#if LUT
uniform sampler3D g_Texture1;
uniform float g_LutParams;
#endif

void main() {
    vec4 pixel = texSample2D(g_Texture0, v_TexCoord);
#if COL
    pixel.rgb = adjustColor(pixel.rgb);
#endif
#if LUT
    vec3 graded = texSample3D(g_Texture1, pixel.rgb).rgb;
#if HDR
    vec3 excess = max(pixel.rgb - 1.0, vec3(0.0, 0.0, 0.0));
    graded *= 1.0 + excess.r + excess.g + excess.b;
#endif
    pixel.rgb = mix(pixel.rgb, graded, g_LutParams);
#endif
    gl_FragColor = pixel;
}
)";

} // namespace wallpaper::shader
