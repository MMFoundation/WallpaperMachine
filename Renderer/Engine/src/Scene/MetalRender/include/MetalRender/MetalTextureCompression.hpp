#pragma once

namespace wallpaper::metal
{

/// Opt-in experimental ASTC 4x4 GPU texture compression (`scene_texture_compression`
/// under `[experimental]`): compresses eligible large uncompressed RGBA8 scene textures
/// to Apple GPU hardware ASTC 4x4 format and caches them on disk.
///
/// Process-wide and off by default. `WALLPAPER_MACHINE_ASTC_TEXTURES=1` or `=0`
/// overrides it either way for A/B testing. A running scene picks up changes on its
/// next draw by refreshing its static textures in place. The getter returns the
/// saved setting, not the override.
void SetMetalSceneTextureCompressionEnabled(bool enabled);
[[nodiscard]] bool MetalSceneTextureCompressionEnabled();

} // namespace wallpaper::metal
