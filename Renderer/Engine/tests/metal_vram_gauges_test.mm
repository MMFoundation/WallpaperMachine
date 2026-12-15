// Atomic VRAM and EDR gauges on MetalRender:
// - Updated on graph compile, target resize, and graph release with zero per-frame work.
// - Match RenderTargetBytesForTests / GeometryBufferBytesForTests.
// - Stay completely unchanged across steady-state draws.
// - Populate RendererCounters slots even while per-frame event counting is off.

#include <gtest/gtest.h>

#import <Metal/Metal.h>

#include "Core/RendererCounters.hpp"
#include "MetalRender/MetalRender.hpp"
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

TEST(MetalVramGauges, DisplayModeCompressesStaticRgbaTexturesToAstcAndExcludesNormals)
{
    WE_SKIP_WITHOUT_METAL();
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (! [device supportsFamily:MTLGPUFamilyApple2]) {
        GTEST_SKIP() << "ASTC 4x4 requires Apple2 GPU family";
    }
    struct RestoreResolution {
        wallpaper::SceneResolution prev { wallpaper::CurrentSceneResolution() };
        ~RestoreResolution() { wallpaper::SetSceneResolution(prev); }
    } restore_resolution;
    wallpaper::SetSceneResolution(wallpaper::SceneResolution::Display);

    const auto run_texture = [](const std::string& tex_name) -> uint64_t {
        ScenePackage package;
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
    };

    const uint64_t albedo_bytes = run_texture("pr4_astc_albedo_512");
    const uint64_t normal_bytes = run_texture("pr4_astc_normal_512");
    // 512x512 RGBA8 = 1,048,576 bytes; ASTC 4x4 = 262,144 bytes (4x reduction).
    EXPECT_EQ(albedo_bytes, 262144u);
    EXPECT_EQ(normal_bytes, 1048576u);
}

TEST(MetalVramGauges, DisplayModeScalesAuthorRenderTargetsToDisplayCover)
{
    WE_SKIP_WITHOUT_METAL();
    struct RestoreResolution {
        wallpaper::SceneResolution prev { wallpaper::CurrentSceneResolution() };
        ~RestoreResolution() { wallpaper::SetSceneResolution(prev); }
    } restore_resolution;

    const auto measure_targets = [](wallpaper::SceneResolution res) -> uint64_t {
        wallpaper::SetSceneResolution(res);
        ScenePackage package;
        Image        image { 256, 256, std::vector<uint8_t>(256u * 256u * 4u, 150) };
        const std::string tex  = package.AddTexture("bg", image);
        const std::string tint = package.AddTintEffect("tint");
        ImageLayer        layer;
        layer.model   = package.AddImageModel("bg", tex);
        layer.origin  = { 1920.0f, 1080.0f, 0.0f };
        layer.size    = { 3840.0f, 2160.0f };
        layer.effects = { EffectUse(tint, { { "tint", "1 0.9 0.8" } }) };
        SceneGeneral general;
        general.canvas_width  = 3840;
        general.canvas_height = 2160;
        package.SetProject();
        package.SetScene(SceneJson(general, { ImageLayerJson(layer) }));

        GpuSceneOptions options;
        options.width        = 1920;
        options.height       = 1080;
        options.render_scale = 1.0;

        GpuScene scene(package, options);
        EXPECT_TRUE(scene.ok()) << scene.error();
        EXPECT_TRUE(scene.Step(2));
        EXPECT_FALSE(scene.Picture().rgba.empty());
        return scene.renderer().RenderTargetBytes();
    };

    const uint64_t canvas_rt_bytes  = measure_targets(wallpaper::SceneResolution::Canvas);
    const uint64_t display_rt_bytes = measure_targets(wallpaper::SceneResolution::Display);
    EXPECT_GT(canvas_rt_bytes, 0u);
    EXPECT_GT(display_rt_bytes, 0u);
    EXPECT_LT(display_rt_bytes * 2u, canvas_rt_bytes);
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

    auto make_two_mip_slot = [](uint8_t mip1_fill) {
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
    };
    const auto s1 = make_two_mip_slot(10);
    const auto s2 = make_two_mip_slot(200);
    EXPECT_NE(AstcDiskCachePath(s1, "/tmp/astc-cache-test"),
              AstcDiskCachePath(s2, "/tmp/astc-cache-test"));
}

TEST(MetalVramGauges, DisplayRescalePreventsDoubleDownscaleAndPreservesPaddedExtent)
{
    WE_SKIP_WITHOUT_METAL();
    wallpaper::Image authored;
    authored.header.width  = 3840;
    authored.header.height = 2160;
    wallpaper::Image::Slot pre_downscaled;
    pre_downscaled.width  = 1920;
    pre_downscaled.height = 1080;
    EXPECT_FALSE(wallpaper::metal::ComputeDisplayRescaleTarget(authored, pre_downscaled, 0.5)
                     .has_value());
    wallpaper::Image::Slot full_slot;
    full_slot.width  = 3840;
    full_slot.height = 2160;
    const auto target = wallpaper::metal::ComputeDisplayRescaleTarget(authored, full_slot, 0.5);
    ASSERT_TRUE(target.has_value());
    EXPECT_EQ(target->first, 1920u);
    EXPECT_EQ(target->second, 1080u);

    // Unpadded container whose nominal header (2048x2048) exceeds level-0 (1024x1600):
    // must scale map extent (768x1200), never enlarge width toward nominal 1536.
    wallpaper::Image unpadded;
    unpadded.header.width         = 2048;
    unpadded.header.height        = 2048;
    unpadded.header.mapWidth      = 1024;
    unpadded.header.mapHeight     = 1600;
    unpadded.header.mipmap_larger = false;
    wallpaper::Image::Slot unpadded_slot;
    unpadded_slot.width  = 1024;
    unpadded_slot.height = 1600;
    const auto unpadded_target =
        wallpaper::metal::ComputeDisplayRescaleTarget(unpadded, unpadded_slot, 0.75);
    ASSERT_TRUE(unpadded_target.has_value());
    EXPECT_EQ(unpadded_target->first, 768u);
    EXPECT_EQ(unpadded_target->second, 1200u);

    // Padded texture (1920x1080 packed in 2048x2048 POT): PrepareStaticImageSlot preserves
    // the scaled map extent (960x540) inside rescaled_extent for shader uniforms.
    wallpaper::Image padded;
    padded.header.width         = 2048;
    padded.header.height        = 2048;
    padded.header.mapWidth      = 1920;
    padded.header.mapHeight     = 1080;
    padded.header.mipmap_larger = true;
    padded.header.format        = wallpaper::TextureFormat::RGBA8;
    wallpaper::Image::Slot padded_slot;
    padded_slot.width  = 2048;
    padded_slot.height = 2048;
    wallpaper::ImageData padded_lvl;
    padded_lvl.width  = 2048;
    padded_lvl.height = 2048;
    padded_lvl.size   = 2048 * 2048 * 4;
    padded_lvl.data   = wallpaper::ImageDataPtr(new uint8_t[padded_lvl.size](),
                                                [](uint8_t* p) { delete[] p; });
    padded_slot.mipmaps.push_back(std::move(padded_lvl));
    wallpaper::Scene                          dummy_scene;
    std::vector<wallpaper::metal::ScenePassDescription> dummy_descs;
    wallpaper::metal::StaticImagePrepContext prep_ctx {
        dummy_scene, "padded_mask", dummy_descs, nil, padded, 0.5, 1920, 1080, false, {},
    };
    wallpaper::metal::StaticImagePrepResult prep_res {};
    wallpaper::metal::PrepareStaticImageSlot(prep_ctx, padded_slot, prep_res);
    ASSERT_TRUE(prep_res.rescaled_extent.has_value());
    EXPECT_EQ(prep_res.rescaled_extent->tex_w, 1024u);
    EXPECT_EQ(prep_res.rescaled_extent->tex_h, 1024u);
    EXPECT_EQ(prep_res.rescaled_extent->map_w, 960u);
    EXPECT_EQ(prep_res.rescaled_extent->map_h, 540u);
}

TEST(MetalVramGauges, DisplayRescaleUpdatesTexelUniform)
{
    WE_SKIP_WITHOUT_METAL();
    struct RestoreResolution {
        wallpaper::SceneResolution prev { wallpaper::CurrentSceneResolution() };
        ~RestoreResolution() { wallpaper::SetSceneResolution(prev); }
    } restore_resolution;
    wallpaper::SetSceneResolution(wallpaper::SceneResolution::Display);

    ScenePackage package;
    package.AddShader("texel_probe", StandardVertexShader(),
                      "varying vec2 v_TexCoord;\n"
                      "uniform sampler2D g_Texture0;\n"
                      "uniform vec4 g_Texture0Texel;\n"
                      "void main() {\n"
                      "    vec4 c = texSample2D(g_Texture0, v_TexCoord);\n"
                      "    gl_FragColor = vec4(g_Texture0Texel.z / 2048.0, c.a * 0.0 + 1.0, 0.0, 1.0);\n"
                      "}\n");
    Image             large { 2048, 2048, std::vector<uint8_t>(2048u * 2048u * 4u, 200) };
    const std::string tex = package.AddTexture("big_static_tex", large);
    ModelOptions      mopts;
    mopts.shader   = "texel_probe";
    mopts.blending = "disabled";
    ImageLayer layer;
    layer.model  = package.AddImageModel("probe_quad", tex, mopts);
    layer.origin = { 1920.0f, 1080.0f, 0.0f };
    layer.size   = { 3840.0f, 2160.0f };
    SceneGeneral general;
    general.canvas_width  = 3840;
    general.canvas_height = 2160;
    package.SetProject();
    package.SetScene(SceneJson(general, { ImageLayerJson(layer) }));

    GpuSceneOptions options;
    options.width        = 1920;
    options.height       = 1080;
    options.render_scale = 1.0;

    GpuScene scene(package, options);
    ASSERT_TRUE(scene.ok()) << scene.error();
    ASSERT_TRUE(scene.Step(2));
    const Image pic = scene.Picture();
    ASSERT_FALSE(pic.empty());
    // Rescaled from 2048 to 1024: g_Texture0Texel.z / 2048.0 == 0.5 (~128), not 1.0 (255).
    const uint8_t red = pic.rgba[0];
    EXPECT_GE(red, 115);
    EXPECT_LE(red, 140);
}

TEST(MetalVramGauges, ProjectedMipFootprintPreservesMipsForSmallCard)
{
    WE_SKIP_WITHOUT_METAL();
    struct RestoreResolution {
        wallpaper::SceneResolution prev { wallpaper::CurrentSceneResolution() };
        ~RestoreResolution() { wallpaper::SetSceneResolution(prev); }
    } restore_resolution;
    wallpaper::SetSceneResolution(wallpaper::SceneResolution::Display);

    const auto measure_card_bytes = [](float card_edge, const std::string& tag) -> uint64_t {
        ScenePackage package;
        Image        img { 512, 512, std::vector<uint8_t>(512u * 512u * 4u, 170) };
        TexOptions   topts;
        topts.mip_levels      = 4;
        const std::string tex = package.AddTexture("mip_test_" + tag, img, topts);
        ImageLayer        layer;
        layer.model  = package.AddImageModel("quad_" + tag, tex);
        layer.origin = { 960.0f, 540.0f, 0.0f };
        layer.size   = { card_edge, card_edge };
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
    };

    const uint64_t native_card_bytes = measure_card_bytes(512.0f, "native512");
    const uint64_t small_card_bytes  = measure_card_bytes(64.0f, "small64");
    EXPECT_GT(native_card_bytes, 0u);
    EXPECT_GT(small_card_bytes, native_card_bytes);
}

TEST(MetalVramGauges, BorrowAndPrepareStaticSlotLeavesParsedSourceUntouched)
{
    WE_SKIP_WITHOUT_METAL();
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    struct RestoreResolution {
        wallpaper::SceneResolution prev { wallpaper::CurrentSceneResolution() };
        ~RestoreResolution() { wallpaper::SetSceneResolution(prev); }
    } restore_resolution;
    wallpaper::SetSceneResolution(wallpaper::SceneResolution::Display);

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

    wallpaper::Scene dummy_scene;
    dummy_scene.resolution = wallpaper::SceneResolution::Display;
    std::vector<wallpaper::metal::ScenePassDescription> dummy_descs;
    wallpaper::metal::StaticImagePrepContext prep_ctx {
        dummy_scene, "borrowed_albedo", dummy_descs, device, source_image, 0.5, 1920, 1080, false, {},
    };
    wallpaper::metal::StaticImagePrepResult prep_res {};
    wallpaper::Image::Slot                  borrowed = wallpaper::metal::BorrowImageSlot(source_slot);
    wallpaper::metal::PrepareStaticImageSlot(prep_ctx, borrowed, prep_res);

    EXPECT_EQ(borrowed.width, 1024);
    EXPECT_EQ(borrowed.height, 1024);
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
    struct RestoreResolution {
        wallpaper::SceneResolution prev { wallpaper::CurrentSceneResolution() };
        ~RestoreResolution() { wallpaper::SetSceneResolution(prev); }
    } restore_resolution;
    wallpaper::SetSceneResolution(wallpaper::SceneResolution::Display);

    const auto measure_bytes = [](bool with_script, const std::string& tag) -> uint64_t {
        ScenePackage package;
        Image        img { 512, 512, std::vector<uint8_t>(512u * 512u * 4u, 170) };
        TexOptions   topts;
        topts.mip_levels      = 4;
        const std::string tex = package.AddTexture("dyn_mip_" + tag, img, topts);
        ImageLayer        layer;
        layer.model  = package.AddImageModel("quad_" + tag, tex);
        layer.origin = { 960.0f, 540.0f, 0.0f };
        layer.size   = { 512.0f, 512.0f };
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
    };

    const uint64_t static_bytes = measure_bytes(false, "static");
    const uint64_t script_bytes = measure_bytes(true, "script");
    EXPECT_GT(static_bytes, 0u);
    EXPECT_GT(script_bytes, static_bytes);
}
