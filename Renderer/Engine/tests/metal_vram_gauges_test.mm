// Atomic VRAM and EDR gauges on MetalRender:
// - Updated on graph compile, target resize, and graph release with zero per-frame work.
// - Match RenderTargetBytesForTests / GeometryBufferBytesForTests.
// - Stay completely unchanged across steady-state draws.
// - Populate RendererCounters slots even while per-frame event counting is off.

#include <gtest/gtest.h>

#import <Metal/Metal.h>

#include "Core/RendererCounters.hpp"
#include "MetalRender/MetalRender.hpp"
#include "MetalRender/MetalTextureCompression.hpp"
#include "Scene/MetalRender/MetalSharedImages.hpp"
#include "Scene/MetalRender/MetalTextureOptimize.hpp"
#include "Scene/Scene.h"
#include "Scene/SceneResolution.hpp"
#include "support/gpu_scene.hpp"
#include "support/pixels.hpp"
#include "support/scene_package.hpp"

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace
{
using namespace we_test;

constexpr uint32_t kWidth  = 512;
constexpr uint32_t kHeight = 288;

void MakeSimpleScene(ScenePackage& package)
{
    Image image { kWidth, kHeight, std::vector<uint8_t>(kWidth * kHeight * 4, 200) };
    TexOptions opts;
    opts.point_sampling = false;
    const std::string texture = package.AddTexture("solid", image, opts);
    ImageLayer layer;
    layer.model  = package.AddImageModel("solid", texture);
    layer.origin = { kWidth / 2.0f, kHeight / 2.0f, 0.0f };
    layer.size   = { static_cast<float>(kWidth), static_cast<float>(kHeight) };
    SceneGeneral general;
    general.canvas_width  = static_cast<int>(kWidth);
    general.canvas_height = static_cast<int>(kHeight);
    package.SetProject();
    package.SetScene(SceneJson(general, { ImageLayerJson(layer) }));
}

struct RestoreDisplayResolution {
    wallpaper::SceneResolution prev { wallpaper::CurrentSceneResolution() };
    RestoreDisplayResolution() { wallpaper::SetSceneResolution(wallpaper::SceneResolution::Display); }
    ~RestoreDisplayResolution() { wallpaper::SetSceneResolution(prev); }
};

uint64_t MeasureMipCardBytes(float card_edge, bool with_script, const std::string& tag)
{
    ScenePackage package;
    Image        img { 512, 512, std::vector<uint8_t>(512u * 512u * 4u, 170) };
    TexOptions   topts;
    topts.mip_levels      = 4;
    const std::string tex = package.AddTexture("mip_card_" + tag, img, topts);
    ImageLayer        layer;
    layer.model  = package.AddImageModel("quad_" + tag, tex);
    layer.origin = { 960.0f, 540.0f, 0.0f };
    layer.size   = { card_edge, card_edge };
    if (with_script) {
        layer.extra = Json { { "scale", ScriptedValue("export function update(v) { return v; }", "1 1 1") } };
    }
    SceneGeneral general;
    general.canvas_width  = 1920;
    general.canvas_height = 1080;
    package.SetProject();
    package.SetScene(SceneJson(general, { ImageLayerJson(layer) }));

    GpuSceneOptions options;
    options.width        = 1920;
    options.height       = 1080;
    options.render_scale = 1.0;

    const uint64_t before = wallpaper::metal::SharedImageCache::shared().liveBytes();
    GpuScene       scene(package, options);
    EXPECT_TRUE(scene.ok()) << scene.error();
    EXPECT_TRUE(scene.Step(1));
    const uint64_t after = wallpaper::metal::SharedImageCache::shared().liveBytes();
    return after > before ? (after - before) : 0u;
}
} // namespace

TEST(MetalVramGauges, TrackCompileResizeAndStayStableAcrossDraws)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    MakeSimpleScene(package);

    GpuSceneOptions options;
    options.width              = kWidth;
    options.height             = kHeight;
    options.render_scale       = 1.0;
    options.scene_optimization = false;

    GpuScene scene(package, options);
    ASSERT_TRUE(scene.ok()) << scene.error();

    auto& render = scene.renderer();
    const uint64_t compiled_targets  = render.RenderTargetBytes();
    const uint64_t compiled_geometry = render.GeometryBufferBytes();
    EXPECT_GT(compiled_targets, 0u);
    EXPECT_GT(compiled_geometry, 0u);
    EXPECT_EQ(compiled_targets, render.RenderTargetBytesForTests());
    EXPECT_EQ(compiled_geometry, render.GeometryBufferBytesForTests());
    EXPECT_FALSE(render.SurfaceEDRActive());

    // Gauges publish immediately to attached RendererCounters even with event counting off.
    wallpaper::RendererCounters counters;
    ASSERT_FALSE(wallpaper::RendererCounters::Enabled());
    render.SetCounters(&counters);
    EXPECT_EQ(counters.Get(OWE_RC_RENDER_TARGET_BYTES), compiled_targets);
    EXPECT_EQ(counters.Get(OWE_RC_GEOMETRY_BUFFER_BYTES), compiled_geometry);
    EXPECT_EQ(counters.Get(OWE_RC_EDR_ACTIVE), 0u);

    // Steady-state draws leave both atomic gauges and counter slots completely unchanged.
    ASSERT_TRUE(scene.Step(5));
    EXPECT_EQ(render.RenderTargetBytes(), compiled_targets);
    EXPECT_EQ(render.GeometryBufferBytes(), compiled_geometry);
    EXPECT_EQ(counters.Get(OWE_RC_RENDER_TARGET_BYTES), compiled_targets);
    EXPECT_EQ(counters.Get(OWE_RC_GEOMETRY_BUFFER_BYTES), compiled_geometry);

    // Resizing targets to half render scale drops render-target VRAM while keeping geometry intact.
    scene.scene().render_scale = 0.5;
    ASSERT_TRUE(render.ResizeRenderTargets(scene.scene()));
    const uint64_t half_targets = render.RenderTargetBytes();
    EXPECT_GT(half_targets, 0u);
    EXPECT_LT(half_targets, compiled_targets);
    EXPECT_EQ(half_targets, render.RenderTargetBytesForTests());
    EXPECT_EQ(render.GeometryBufferBytes(), compiled_geometry);
    EXPECT_EQ(counters.Get(OWE_RC_RENDER_TARGET_BYTES), half_targets);
    EXPECT_EQ(counters.Get(OWE_RC_GEOMETRY_BUFFER_BYTES), compiled_geometry);

    // Further draws at half scale leave the resized gauges stable.
    ASSERT_TRUE(scene.Step(3));
    EXPECT_EQ(render.RenderTargetBytes(), half_targets);
    EXPECT_EQ(render.GeometryBufferBytes(), compiled_geometry);

    // Resizing back to native restores the original render-target byte count.
    scene.scene().render_scale = 1.0;
    ASSERT_TRUE(render.ResizeRenderTargets(scene.scene()));
    EXPECT_EQ(render.RenderTargetBytes(), compiled_targets);
    EXPECT_EQ(counters.Get(OWE_RC_RENDER_TARGET_BYTES), compiled_targets);

    // Resetting event counters clears event slots while preserving always-live gauges.
    wallpaper::RendererCounters::SetEnabled(true);
    counters.Add(OWE_RC_DRAWS_EXECUTED, 7);
    counters.SetGauge(OWE_RC_EDR_ACTIVE, 1u);
    wallpaper::RendererCounters::SetEnabled(false);
    EXPECT_EQ(counters.Get(OWE_RC_DRAWS_EXECUTED), 7u);
    counters.Reset();
    EXPECT_EQ(counters.Get(OWE_RC_DRAWS_EXECUTED), 0u);
    EXPECT_EQ(counters.Get(OWE_RC_RENDER_TARGET_BYTES), compiled_targets);
    EXPECT_EQ(counters.Get(OWE_RC_GEOMETRY_BUFFER_BYTES), compiled_geometry);
    EXPECT_EQ(counters.Get(OWE_RC_EDR_ACTIVE), 1u);
    counters.SetGauge(OWE_RC_EDR_ACTIVE, 0u);

    // Releasing the graph zeros both gauges and the counter slots.
    ASSERT_TRUE(render.clearLastRenderGraph());
    EXPECT_EQ(render.RenderTargetBytes(), 0u);
    EXPECT_EQ(render.GeometryBufferBytes(), 0u);
    EXPECT_EQ(counters.Get(OWE_RC_RENDER_TARGET_BYTES), 0u);
    EXPECT_EQ(counters.Get(OWE_RC_GEOMETRY_BUFFER_BYTES), 0u);

    render.SetCounters(nullptr);
}

struct RestoreTextureCompression {
    bool prev { wallpaper::metal::MetalSceneTextureCompressionEnabled() };
    explicit RestoreTextureCompression(bool enabled)
    {
        wallpaper::metal::SetMetalSceneTextureCompressionEnabled(enabled);
    }
    ~RestoreTextureCompression() { wallpaper::metal::SetMetalSceneTextureCompressionEnabled(prev); }
};

void PopulateCompressionScene(ScenePackage& package, const std::string& tex_name)
{
    Image        image { 512, 512, std::vector<uint8_t>(512u * 512u * 4u, 180) };
    TexOptions   opts;
    opts.point_sampling = false;
    const std::string tex = package.AddTexture(tex_name, image, opts);
    ImageLayer layer;
    layer.model  = package.AddImageModel(tex_name, tex);
    layer.origin = { 512.0f, 320.0f, 0.0f };
    layer.size   = { 1024.0f, 640.0f };
    SceneGeneral general;
    general.canvas_width  = 1024;
    general.canvas_height = 640;
    package.SetProject();
    package.SetScene(SceneJson(general, { ImageLayerJson(layer) }));
}

uint64_t MeasureCompressionBytes(const std::string& tex_name)
{
    ScenePackage package;
    PopulateCompressionScene(package, tex_name);
    GpuSceneOptions options;
    options.width        = 1024;
    options.height       = 640;
    options.render_scale = 1.0;

    const uint64_t before = wallpaper::metal::SharedImageCache::shared().liveBytes();
    GpuScene       scene(package, options);
    EXPECT_TRUE(scene.ok()) << scene.error();
    EXPECT_TRUE(scene.Step(2));
    EXPECT_FALSE(scene.Picture().rgba.empty());
    const uint64_t after = wallpaper::metal::SharedImageCache::shared().liveBytes();
    return after > before ? (after - before) : 0u;
}

TEST(MetalVramGauges, SceneTextureCompressionDefaultsOffAndCompressesOptInExcludingNormals)
{
    WE_SKIP_WITHOUT_METAL();
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (! [device supportsFamily:MTLGPUFamilyApple2]) {
        GTEST_SKIP() << "ASTC 4x4 requires Apple2 GPU family";
    }
    EXPECT_FALSE(wallpaper::metal::MetalSceneTextureCompressionEnabled());
    RestoreDisplayResolution restore_resolution;

    // Off by default: static RGBA8 textures remain uncompressed (512x512 RGBA8 = 1,048,576 bytes).
    EXPECT_EQ(MeasureCompressionBytes("pr4_off_albedo_512"), 1048576u);

    {
        const RestoreTextureCompression enable_astc(true);
        const uint64_t albedo_bytes = MeasureCompressionBytes("pr4_astc_albedo_512");
        const uint64_t normal_bytes = MeasureCompressionBytes("pr4_astc_normal_512");
        // 512x512 RGBA8 = 1,048,576 bytes; ASTC 4x4 = 262,144 bytes (4x reduction).
        EXPECT_EQ(albedo_bytes, 262144u);
        EXPECT_EQ(normal_bytes, 1048576u);
    }

}

TEST(MetalVramGauges, LiveCompressionToggleRestoresOriginalPixels)
{
    WE_SKIP_WITHOUT_METAL();
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (! [device supportsFamily:MTLGPUFamilyApple2]) GTEST_SKIP() << "ASTC unavailable";
    RestoreDisplayResolution restore_resolution;
    ScenePackage    live_pkg;
    PopulateCompressionScene(live_pkg, "pr4_live_toggle_albedo_512");
    GpuSceneOptions options;
    options.width        = 1024;
    options.height       = 640;
    options.render_scale = 1.0;

    const uint64_t base_before = wallpaper::metal::SharedImageCache::shared().liveBytes();
    GpuScene       live_scene(live_pkg, options);
    ASSERT_TRUE(live_scene.ok()) << live_scene.error();
    ASSERT_TRUE(live_scene.Step(2));
    const auto baseline_pixels = live_scene.Picture().rgba;
    ASSERT_FALSE(baseline_pixels.empty());
    const uint64_t off_bytes = wallpaper::metal::SharedImageCache::shared().liveBytes() - base_before;
    EXPECT_EQ(off_bytes, 1048576u);

    {
        const RestoreTextureCompression enable_astc(true);
        ASSERT_TRUE(live_scene.Step(1));
        EXPECT_FALSE(live_scene.Picture().rgba.empty());
        const uint64_t on_bytes = wallpaper::metal::SharedImageCache::shared().liveBytes() - base_before;
        EXPECT_EQ(on_bytes, 262144u);
    }

    ASSERT_TRUE(live_scene.Step(1));
    const uint64_t restored_bytes = wallpaper::metal::SharedImageCache::shared().liveBytes() - base_before;
    EXPECT_EQ(restored_bytes, 1048576u);
    EXPECT_EQ(live_scene.Picture().rgba, baseline_pixels);
}

wallpaper::Image::Slot TwoMipSlot(uint8_t mip1_fill)
{
    wallpaper::Image::Slot slot;
    slot.width  = 512;
    slot.height = 512;
    wallpaper::ImageData m0;
    m0.width  = 512;
    m0.height = 512;
    m0.size   = 512 * 512 * 4;
    auto* p0  = new uint8_t[m0.size];
    std::memset(p0, 42, m0.size);
    m0.data = wallpaper::ImageDataPtr(p0, [](uint8_t* p) { delete[] p; });
    wallpaper::ImageData m1;
    m1.width  = 256;
    m1.height = 256;
    m1.size   = 256 * 256 * 4;
    auto* p1  = new uint8_t[m1.size];
    std::memset(p1, mip1_fill, m1.size);
    m1.data = wallpaper::ImageDataPtr(p1, [](uint8_t* p) { delete[] p; });
    slot.mipmaps.push_back(std::move(m0));
    slot.mipmaps.push_back(std::move(m1));
    return slot;
}

TEST(MetalVramGauges, AstcRejectsPartialLowerMips)
{
    WE_SKIP_WITHOUT_METAL();
    auto slot = TwoMipSlot(125);
    slot.mipmaps[1].width = 255;
    slot.mipmaps[1].height = 255;
    wallpaper::Image::Slot encoded;
    wallpaper::metal::StaticImagePrepResult result;
    EXPECT_FALSE(wallpaper::metal::TryEncodeAstcSlot(MTLCreateSystemDefaultDevice(), slot,
        MTLPixelFormatRGBA8Unorm, {}, encoded, result));
    EXPECT_EQ(result.format, MTLPixelFormatRGBA8Unorm);
}

TEST(MetalVramGauges, AstcKeyExclusionsAndMultiMipCacheDigest)
{
    using wallpaper::metal::AstcDiskCachePath;
    using wallpaper::metal::IsAstcCandidateKey;
    EXPECT_TRUE(IsAstcCandidateKey("materials/albedo_color"));
    EXPECT_FALSE(IsAstcCandidateKey("materials/maps/normal"));
    EXPECT_FALSE(IsAstcCandidateKey("materials/maps/light"));
    EXPECT_FALSE(IsAstcCandidateKey("materials/maps/emissive"));
    EXPECT_FALSE(IsAstcCandidateKey("materials/maps/lookup"));

    const auto s1 = TwoMipSlot(10);
    const auto s2 = TwoMipSlot(200);
    const auto p1 = AstcDiskCachePath(s1, "/tmp/astc-cache-test");
    EXPECT_EQ(p1.parent_path().filename(), "astc4x4-v2");
    EXPECT_NE(p1, AstcDiskCachePath(s2, "/tmp/astc-cache-test"));
}

TEST(MetalVramGauges, SlightMinificationKeepsTheNextAuthoredMip)
{
    WE_SKIP_WITHOUT_METAL();
    const RestoreDisplayResolution restore_resolution;
    ScenePackage package;
    package.Put("materials/striped.tex", MakeTexWithLevels({
        Image::Solid(512, 512, { 255, 0, 0, 255 }),
        Image::Solid(256, 256, { 0, 255, 0, 255 }),
    }, { .point_sampling = false }));
    ImageLayer layer;
    layer.model  = package.AddImageModel("card", "striped");
    layer.origin = { 960.0f, 540.0f, 0.0f };
    layer.size   = { 460.0f, 460.0f };
    SceneGeneral general;
    general.canvas_width  = 1920;
    general.canvas_height = 1080;
    package.SetProject();
    package.SetScene(SceneJson(general, { ImageLayerJson(layer) }));
    GpuSceneOptions options;
    options.width  = 1920;
    options.height = 1080;
    GpuScene scene(package, options);
    ASSERT_TRUE(scene.ok()) << scene.error();
    ASSERT_TRUE(scene.Step(2));
    const auto image = scene.Picture();
    ASSERT_FALSE(image.empty());
    EXPECT_GT(image.At(960, 540)[1], 0u);
}

TEST(MetalVramGauges, ProjectedMipFootprintPreservesMipsForSmallCard)
{
    WE_SKIP_WITHOUT_METAL();
    const RestoreDisplayResolution restore_resolution;

    const uint64_t native_card_bytes = MeasureMipCardBytes(512.0f, false, "native512");
    const uint64_t small_card_bytes  = MeasureMipCardBytes(64.0f, false, "small64");
    EXPECT_GT(native_card_bytes, 0u);
    if (wallpaper::metal::Trim2DMipmapsEnabled()) {
        EXPECT_GT(small_card_bytes, native_card_bytes);
    } else {
        EXPECT_EQ(small_card_bytes, native_card_bytes);
    }
}

TEST(MetalVramGauges, BorrowAndPrepareStaticSlotLeavesParsedSourceUntouched)
{
    WE_SKIP_WITHOUT_METAL();
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    const RestoreDisplayResolution restore_resolution;

    wallpaper::Image source_image;
    source_image.header.width         = 2048;
    source_image.header.height        = 2048;
    source_image.header.mapWidth      = 2048;
    source_image.header.mapHeight     = 2048;
    source_image.header.format        = wallpaper::TextureFormat::RGBA8;
    wallpaper::Image::Slot source_slot;
    source_slot.width  = 2048;
    source_slot.height = 2048;
    wallpaper::ImageData lvl;
    lvl.width  = 2048;
    lvl.height = 2048;
    lvl.size   = 2048 * 2048 * 4;
    lvl.data   = wallpaper::ImageDataPtr(new uint8_t[lvl.size], [](uint8_t* p) { delete[] p; });
    std::memset(lvl.data.get(), 180, static_cast<std::size_t>(lvl.size));
    source_slot.mipmaps.push_back(std::move(lvl));

    const RestoreTextureCompression enable_astc(true);
    wallpaper::Scene                          dummy_scene;
    dummy_scene.resolution = wallpaper::SceneResolution::Display;
    std::vector<wallpaper::metal::ScenePassDescription> dummy_descs;
    wallpaper::metal::StaticImagePrepContext prep_ctx {
        dummy_scene, "borrowed_albedo", dummy_descs, device, source_image, 1920, 1080, false, {}, true,
    };
    wallpaper::metal::StaticImagePrepResult prep_res {};
    wallpaper::Image::Slot                  borrowed = wallpaper::metal::BorrowImageSlot(source_slot);
    wallpaper::metal::PrepareStaticImageSlot(prep_ctx, borrowed, prep_res);

    EXPECT_EQ(borrowed.width, 2048);
    EXPECT_EQ(borrowed.height, 2048);
    if ([device supportsFamily:MTLGPUFamilyApple2]) {
        EXPECT_EQ(prep_res.format, MTLPixelFormatASTC_4x4_LDR);
        EXPECT_EQ(prep_res.block_bytes, 16u);
    }

    EXPECT_EQ(source_slot.width, 2048);
    EXPECT_EQ(source_slot.height, 2048);
    ASSERT_EQ(source_slot.mipmaps.size(), 1u);
    EXPECT_EQ(source_slot.mipmaps[0].width, 2048);
    EXPECT_EQ(source_slot.mipmaps[0].height, 2048);
    EXPECT_EQ(source_slot.mipmaps[0].size, 2048 * 2048 * 4);
    EXPECT_EQ(source_slot.mipmaps[0].data.get()[0], 180u);
    EXPECT_EQ(source_slot.mipmaps[0].data.get()[source_slot.mipmaps[0].size - 1], 180u);
}

TEST(MetalVramGauges, DynamicScriptDemandRetainsFullMipChainForMinification)
{
    WE_SKIP_WITHOUT_METAL();
    const RestoreDisplayResolution restore_resolution;

    const uint64_t static_bytes = MeasureMipCardBytes(512.0f, false, "dyn_static");
    const uint64_t script_bytes = MeasureMipCardBytes(512.0f, true, "dyn_script");
    EXPECT_GT(static_bytes, 0u);
    if (wallpaper::metal::Trim2DMipmapsEnabled()) {
        EXPECT_GT(script_bytes, static_bytes);
    } else {
        EXPECT_EQ(script_bytes, static_bytes);
    }
}

TEST(MetalVramGauges, TrimForSuspensionAndRestoreKeepRenderingAndVramIntact)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    MakeSimpleScene(package);

    GpuSceneOptions options;
    options.width              = kWidth;
    options.height             = kHeight;
    options.render_scale       = 1.0;
    options.scene_optimization = true;

    GpuScene scene(package, options);
    ASSERT_TRUE(scene.ok()) << scene.error();
    auto& render = scene.renderer();
    const uint64_t initial_targets = render.RenderTargetBytes();
    EXPECT_GT(initial_targets, 0u);

    ASSERT_TRUE(scene.Step(2));
    const auto before = scene.Picture().rgba;
    ASSERT_FALSE(before.empty());

    render.TrimForSuspension();
    ASSERT_TRUE(render.RestoreFromSuspension(scene.scene()));
    ASSERT_TRUE(scene.Step(3));

    EXPECT_EQ(render.RenderTargetBytes(), initial_targets);
    EXPECT_EQ(scene.Picture().rgba, before);
}

TEST(MetalVramGauges, ForcedPurgeSuspensionAndRecompileWithPurgedLibrariesWorkCleanly)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    constexpr uint32_t kLayerW = 256;
    constexpr uint32_t kLayerH = 256;
    Image              image { kLayerW, kLayerH, std::vector<uint8_t>(kLayerW * kLayerH * 4, 180) };
    TexOptions         opts;
    opts.point_sampling       = false;
    const std::string texture = package.AddTexture("solid", image, opts);
    ImageLayer        layer;
    layer.model   = package.AddImageModel("solid", texture);
    layer.origin  = { kWidth * 0.25f, kHeight * 0.5f, 0.0f };
    layer.size    = { static_cast<float>(kLayerW), static_cast<float>(kLayerH) };
    layer.effects = {
        EffectUse(package.AddTintEffect("warm"), { { "tint", "1 0.5 0.25" } }, 1),
        EffectUse(package.AddTintEffect("cool"), { { "tint", "0.5 0.8 1" } }, 2),
    };
    SceneGeneral general;
    general.canvas_width  = static_cast<int>(kWidth);
    general.canvas_height = static_cast<int>(kHeight);
    package.SetProject();
    package.SetScene(SceneJson(general, { ImageLayerJson(layer) }));

    GpuSceneOptions options;
    options.width              = kWidth;
    options.height             = kHeight;
    options.render_scale       = 1.0;
    options.scene_optimization = true;

    GpuScene scene(package, options);
    ASSERT_TRUE(scene.ok()) << scene.error();
    ASSERT_TRUE(scene.Step(2));
    const auto before = scene.Picture().rgba;
    ASSERT_FALSE(before.empty());

    auto& render = scene.renderer();
    render.TrimForSuspension();
    EXPECT_TRUE(render.PurgeNonOutputTargetsForTests());
    ASSERT_TRUE(render.RestoreFromSuspension(scene.scene()));
    ASSERT_TRUE(scene.Step(2));
    EXPECT_EQ(scene.Picture().rgba, before);

    // Second compile of the same scene reuses validated sources and cached pipelines without
    // triggering fresh Metal compiler invocations even after purgeCompiledLibraries.
    const uint64_t compiles_before = wallpaper::metal::MetalRender::ProgramCompilesForTests();
    GpuScene       second(package, options);
    ASSERT_TRUE(second.ok()) << second.error();
    ASSERT_TRUE(second.Step(1));
    EXPECT_EQ(wallpaper::metal::MetalRender::ProgramCompilesForTests(), compiles_before);
    EXPECT_EQ(second.Picture().rgba, before);
}
