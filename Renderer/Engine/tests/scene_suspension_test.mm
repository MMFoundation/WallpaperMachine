// A scene that stays paused lets go of everything it is drawn with, and playing it again builds
// that back. What is held to here is that nothing of it is left meanwhile, and that the picture
// goes on as if the scene had never been paused: byte for byte against a run that was not,
// including scenes whose every frame starts from the one before and layers that play a sheet of
// pictures.

#include <gtest/gtest.h>

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include "Interface/IImageParser.h"
#include "MetalRender/MetalRender.hpp"
#include "RenderCommon/SceneToRenderGraph.hpp"
#include "RenderGraph/RenderGraph.hpp"
#include "Scene/Scene.h"
#include "Scene/SpecTexs.hpp"
#include "Scene/MetalRender/ImageDecodeAhead.hpp"
#include "Scene/MetalRender/MetalSharedImages.hpp"
#include "support/gpu_scene.hpp"
#include "support/pixels.hpp"
#include "support/scene_package.hpp"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace
{
using namespace we_test;
using namespace std::chrono_literals;
using wallpaper::metal::ImageDecodeAhead;
using wallpaper::metal::SharedImageCache;

constexpr uint32_t kWidth  = 256;
constexpr uint32_t kHeight = 144;

/// A picture no two rows or columns of which are the same.
Image Gradient(uint32_t width, uint32_t height)
{
    Image image { width, height, std::vector<uint8_t>(std::size_t { width } * height * 4) };
    for (uint32_t y = 0; y < height; ++y) {
        for (uint32_t x = 0; x < width; ++x) {
            uint8_t* pixel = image.rgba.data() + (std::size_t { y } * width + x) * 4;
            pixel[0]       = static_cast<uint8_t>(x * 255 / width);
            pixel[1]       = static_cast<uint8_t>(y * 255 / height);
            pixel[2]       = static_cast<uint8_t>((x * 7 + y * 13) % 256);
            pixel[3]       = 255;
        }
    }
    return image;
}

/// A card that moves by a few pixels on every frame.
ImageLayer MovingCard(ScenePackage& package)
{
    ImageLayer card;
    card.id     = 1;
    card.name   = "card";
    card.model  = package.AddImageModel("card", package.AddTexture("gradient", Gradient(64, 64)));
    card.size   = { 48.0f, 48.0f };
    card.origin = { 40.0f, 72.0f, 0.0f };
    card.extra  = { { "origin", ScriptedValue("export function update(v) { v.x += 5; return v; }", "40 72 0") } };
    return card;
}

/// The moving card beside a layer that shows the frame before this one.
void MakeEchoScene(ScenePackage& package)
{
    ImageLayer echo;
    echo.id     = 2;
    echo.name   = "echo";
    echo.model  = package.AddImageModel("echo", "_rt_MipMappedFrameBuffer");
    echo.size   = { 120.0f, 66.0f };
    echo.origin = { 190.0f, 36.0f, 0.0f };
    package.SetProject();
    package.SetScene(SceneJson(SceneGeneral {}, { ImageLayerJson(MovingCard(package)), ImageLayerJson(echo) }));
}

/// The moving card, half seen through, over a canvas that is never cleared: it leaves a trail, and
/// drawing it again where it stands changes the picture.
void MakeTrailScene(ScenePackage& package)
{
    SceneGeneral general;
    general.extra   = { { "clearenabled", false } };
    ImageLayer card = MovingCard(package);
    card.alpha      = 0.5;
    package.SetProject();
    package.SetScene(SceneJson(general, { ImageLayerJson(card) }));
}

/// Two layers that play one sheet of pictures, the second from the fifth frame on: each stands at
/// a frame of its own.
void MakeSheetScene(ScenePackage& package)
{
    package.AddShader("sheet", StandardVertexShader(),
                      "varying vec2 v_TexCoord;\n"
                      "uniform sampler2D g_Texture0;\n"
                      "uniform vec4 g_Texture0Rotation;\n"
                      "uniform vec2 g_Texture0Translation;\n"
                      "void main() {\n"
                      "vec2 at = v_TexCoord.x * g_Texture0Rotation.xy + v_TexCoord.y * g_Texture0Rotation.zw;\n"
                      "gl_FragColor = texSample2D(g_Texture0, g_Texture0Translation + at);\n"
                      "}\n");
    package.Put("materials/sheet.tex", MakeSpriteSheetTex(Gradient(256, 32), 8, 1, 0.03f));
    ModelOptions options;
    options.shader = "sheet";
    ImageLayer first;
    first.id     = 1;
    first.name   = "first";
    first.model  = package.AddImageModel("sheet", "sheet", options);
    first.size   = { 96.0f, 96.0f };
    first.origin = { 64.0f, 72.0f, 0.0f };
    ImageLayer late = first;
    late.id         = 2;
    late.name       = "late";
    late.origin     = { 192.0f, 72.0f, 0.0f };
    const char* appears = "let ticks = 0; export function update(v) { return ++ticks > 4; }";
    late.extra          = { { "visible", ScriptedValue(appears, false) } };
    package.SetProject();
    package.SetScene(SceneJson(SceneGeneral {}, { ImageLayerJson(first), ImageLayerJson(late) }));
}

/// The last frame before `interrupt` and the ones after it.
std::vector<Image> Play(const ScenePackage& package, GpuSceneOptions options,
                        const std::function<bool(GpuScene&)>& interrupt)
{
    GpuScene scene(package, options);
    EXPECT_TRUE(scene.ok()) << scene.error();
    std::vector<Image> frames;
    if (! scene.ok() || ! scene.Step(6)) return frames;
    frames.push_back(scene.Picture());
    EXPECT_TRUE(interrupt(scene)) << scene.error();
    for (int i = 0; i < 3; ++i) frames.push_back(scene.Run(1));
    return frames;
}

struct HistoryCase {
    const char* name;
    void (*make)(ScenePackage&);
    int msaa;
};

struct Interruption {
    const char* what;
    bool (*run)(GpuScene&);
};

bool SuspendAndResume(GpuScene& scene) { return scene.Suspend() && scene.Resume(); }

constexpr Interruption kInterruptions[] = {
    { "suspended", &SuspendAndResume },
    { "suspended twice",
      [](GpuScene& scene) { return SuspendAndResume(scene) && SuspendAndResume(scene); } },
    // A script that changes the layers on its first tick back asks for a new graph before
    // anything was drawn with the one that brought the scene back.
    { "rebuilt before its first frame back",
      [](GpuScene& scene) { return SuspendAndResume(scene) && scene.Rebuild(); } },
    { "suspended right after a rebuild",
      [](GpuScene& scene) { return scene.Rebuild() && SuspendAndResume(scene); } },
    // The host may ask for pictures of a scene that stays paused, which draws it.
    { "asked for pictures while suspended",
      [](GpuScene& scene) {
          if (! scene.Suspend()) return false;
          const auto first  = scene.PictureWhileSuspended().rgba;
          const auto second = scene.PictureWhileSuspended().rgba;
          EXPECT_EQ(first, second) << "a picture nobody saw moved the scene on";
          return ! first.empty() && scene.Resume();
      } },
};

void ExpectSameFrames(const std::vector<Image>& frames, const std::vector<Image>& plain)
{
    ASSERT_EQ(frames.size(), plain.size());
    for (std::size_t i = 0; i < plain.size(); ++i) {
        EXPECT_EQ(frames[i].rgba, plain[i].rgba) << "frame " << i << " after the pause";
    }
}

class SceneSuspensionHistory : public ::testing::TestWithParam<HistoryCase> {};

} // namespace

TEST(SceneSuspension, ASuspendedSceneHoldsNoTargetsBuffersOrPicturesAndComesBackWithTheSame)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    ImageLayer   layer;
    layer.model   = package.AddImageModel("still", package.AddTexture("still", Gradient(kWidth, kHeight)));
    layer.effects = { EffectUse(package.AddTintEffect("warm"), { { "tint", "1 0.5 0.25" } }, 1) };
    package.SetProject();
    package.SetScene(SceneJson(SceneGeneral {}, { ImageLayerJson(layer) }));

    const uint64_t pictures_before = SharedImageCache::shared().liveBytes();
    GpuScene       scene(package);
    ASSERT_TRUE(scene.ok()) << scene.error();
    ASSERT_TRUE(scene.Step(3));
    auto&          render   = scene.renderer();
    const auto     picture  = scene.Picture().rgba;
    const uint64_t targets  = render.RenderTargetBytes();
    const uint64_t geometry = render.GeometryBufferBytes();
    const uint64_t pictures = SharedImageCache::shared().liveBytes();
    ASSERT_GT(targets, 0u);
    ASSERT_GT(geometry, 0u);
    ASSERT_GT(pictures, pictures_before);

    for (int pause = 0; pause < 3; ++pause) {
        SCOPED_TRACE("pause " + std::to_string(pause));
        ASSERT_TRUE(scene.Suspend()) << scene.error();
        EXPECT_EQ(render.RenderTargetBytes(), 0u);
        EXPECT_EQ(render.GeometryBufferBytes(), 0u);
        EXPECT_EQ(SharedImageCache::shared().liveBytes(), pictures_before);

        ASSERT_TRUE(scene.Resume()) << scene.error();
        ASSERT_TRUE(scene.Step(2)) << scene.error();
        EXPECT_EQ(scene.Picture().rgba, picture);
        EXPECT_EQ(render.RenderTargetBytes(), targets);
        EXPECT_EQ(render.GeometryBufferBytes(), geometry);
        EXPECT_EQ(SharedImageCache::shared().liveBytes(), pictures);
    }
}

// A new renderer lifetime has no prior frame, even when it loads the same graph at the same size.
TEST(SceneSuspension, DestroyDropsHeldHistoryBeforeTheRendererIsInitializedAgain)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    MakeTrailScene(package);
    GpuScene scene(package);
    ASSERT_TRUE(scene.ok()) << scene.error();
    const auto output = scene.scene().ResolveRenderTargetName(wallpaper::SpecTex_Default);
    const auto empty  = scene.RenderTarget(output).rgba;
    ASSERT_FALSE(empty.empty());
    ASSERT_TRUE(scene.Step(4));
    ASSERT_NE(scene.RenderTarget(output).rgba, empty);
    ASSERT_TRUE(scene.Suspend());

    auto& render = scene.renderer();
    ASSERT_GT(render.RenderTargetBytes(), 0u);
    render.destroy();
    EXPECT_EQ(render.RenderTargetBytes(), 0u);

    CAMetalLayer* layer = [CAMetalLayer layer];
    layer.device        = MTLCreateSystemDefaultDevice();
    layer.drawableSize  = CGSizeMake(kWidth, kHeight);
    wallpaper::metal::MetalRenderInitInfo info;
    info.metal_layer    = (__bridge void*)layer;
    info.width          = kWidth;
    info.height         = kHeight;
    ASSERT_TRUE(render.init(info)) << render.lastError();
    ASSERT_TRUE(scene.Resume()) << scene.error();
    EXPECT_EQ(scene.RenderTarget(output).rgba, empty) << "the new surface inherited the old picture";
}

TEST_P(SceneSuspensionHistory, FramesThatStartFromTheOneBeforeGoOnAsIfThereHadBeenNoPause)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    GetParam().make(package);
    GpuSceneOptions options;
    options.width        = kWidth;
    options.height       = kHeight;
    options.quality.msaa = GetParam().msaa;

    const auto plain = Play(package, options, [](GpuScene&) { return true; });
    ASSERT_EQ(plain.size(), 4u);
    ASSERT_NE(plain[0].rgba, plain[1].rgba) << "nothing moves, so nothing is shown here";

    for (const auto& interruption : kInterruptions) {
        SCOPED_TRACE(interruption.what);
        ExpectSameFrames(Play(package, options, interruption.run), plain);
    }
}

TEST(SceneSuspension, APosterRepeatsTheDrawnShaderClockAndLeavesTheNextFrameAlone)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    package.AddShader("clock", StandardVertexShader(),
                      "uniform float g_Time;\nuniform float g_Frametime;\n"
                      "void main() { gl_FragColor = vec4(frac(g_Time), g_Frametime, 0.0, 1.0); }\n");
    ImageLayer card;
    card.model = package.AddImageModel("clock", "util/white", { .shader = "clock" });
    package.SetProject();
    package.SetScene(SceneJson(SceneGeneral {}, { ImageLayerJson(card) }));

    GpuSceneOptions options;
    options.time_step = 0.1;
    const auto plain = Play(package, options, [](GpuScene&) { return true; });
    ASSERT_EQ(plain.size(), 4u);
    ASSERT_NE(plain.front().rgba, plain[1].rgba);
    const auto asked = Play(package, options, [&](GpuScene& scene) {
        if (! scene.Suspend()) return false;
        const double elapsed = scene.scene().elapsingTime;
        const double step    = scene.scene().frameTime;
        for (int request = 0; request < 2; ++request) {
            EXPECT_EQ(scene.PictureWhileSuspended().rgba, plain.front().rgba);
            EXPECT_EQ(scene.scene().elapsingTime, elapsed);
            EXPECT_EQ(scene.scene().frameTime, step);
        }
        return scene.Resume();
    });
    ExpectSameFrames(asked, plain);
}

TEST(SceneSuspension, AScaleChangeKeepsEachSpriteAtItsOwnFrame)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    MakeSheetScene(package);
    const auto plain = Play(package, {}, [](GpuScene&) { return true; });
    const auto scaled = Play(package, {}, [](GpuScene& scene) {
        auto graph = wallpaper::sceneToRenderGraph(scene.scene());
        if (! graph) return false;
        for (const double scale : { 0.5, 1.0 }) {
            if (! scene.renderer().ApplyRenderScale(scene.scene(), *graph, scale, scene.scene().resolution)) {
                return false;
            }
        }
        return true;
    });
    ExpectSameFrames(scaled, plain);
}

TEST(SceneSuspension, APictureOfASuspendedSceneIsTheOneItStoppedOn)
{
    WE_SKIP_WITHOUT_METAL();
    for (const auto make : { &MakeTrailScene, &MakeSheetScene }) {
        ScenePackage package;
        make(package);
        GpuScene scene(package);
        ASSERT_TRUE(scene.ok()) << scene.error();
        ASSERT_TRUE(scene.Step(8)) << scene.error();
        const auto stopped = scene.Picture().rgba;
        ASSERT_FALSE(stopped.empty());
        ASSERT_TRUE(scene.Suspend()) << scene.error();
        EXPECT_EQ(scene.PictureWhileSuspended().rgba, stopped) << scene.error();
    }
}

// A picture that fails half way, here because the scene's own pictures cannot be read, leaves
// nothing of the attempt behind, and the scene goes on as if nobody had asked.
TEST(SceneSuspension, APictureThatCannotBeDrawnLeavesNothingBehind)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    MakeEchoScene(package);
    const auto plain = Play(package, {}, [](GpuScene&) { return true; });
    const auto asked = Play(package, {}, [](GpuScene& scene) {
        if (! scene.Suspend()) return false;
        auto&          render   = scene.renderer();
        const uint64_t targets  = render.RenderTargetBytes();
        const uint64_t geometry = render.GeometryBufferBytes();
        const uint64_t pictures = SharedImageCache::shared().liveBytes();

        auto parser = std::exchange(scene.scene().imageParser, nullptr);
        EXPECT_TRUE(render.BeginPosterWhileReleased(scene.scene()));
        auto graph = wallpaper::sceneToRenderGraph(scene.scene());
        EXPECT_FALSE(render.compileRenderGraph(scene.scene(), *graph));
        EXPECT_GT(render.RenderTargetBytes(), targets) << "it failed before it had made anything";
        render.EndPosterWhileReleased(scene.scene());
        scene.scene().imageParser = std::move(parser);

        EXPECT_EQ(render.RenderTargetBytes(), targets);
        EXPECT_EQ(render.GeometryBufferBytes(), geometry);
        EXPECT_EQ(SharedImageCache::shared().liveBytes(), pictures);
        return scene.Resume();
    });
    ExpectSameFrames(asked, plain);
}

INSTANTIATE_TEST_SUITE_P(Scenes, SceneSuspensionHistory,
                         ::testing::Values(HistoryCase { "Echo", &MakeEchoScene, 0 },
                                           HistoryCase { "Trail", &MakeTrailScene, 0 },
                                           HistoryCase { "TrailMultisampled", &MakeTrailScene, 4 },
                                           HistoryCase { "Sheets", &MakeSheetScene, 0 }),
                         [](const auto& info) { return std::string(info.param.name); });

// ---- decoding ahead -----------------------------------------------------------------------

namespace
{

/// Hands out one picture per name, slowly, and notes how it was asked.
class SlowParser final : public wallpaper::IImageParser {
public:
    std::shared_ptr<wallpaper::Image> Parse(const std::string& name) override
    {
        const int now = ++running_;
        for (int seen = most_at_once_; now > seen && ! most_at_once_.compare_exchange_weak(seen, now);) {}
        std::this_thread::sleep_for(5ms);
        {
            std::scoped_lock lock(mutex_);
            ++parses_[name];
            parsed_.notify_all();
        }
        --running_;
        if (name == "broken") return nullptr;
        if (name == "throws") throw std::runtime_error("image decode failed");
        auto image = std::make_shared<wallpaper::Image>();
        image->key = name;
        return image;
    }
    wallpaper::ImageHeader ParseHeader(const std::string&) override { return {}; }

    int Parses(const std::string& name)
    {
        std::scoped_lock lock(mutex_);
        return parses_[name];
    }
    int Total()
    {
        std::scoped_lock lock(mutex_);
        int              total = 0;
        for (const auto& [name, count] : parses_) total += count;
        return total;
    }
    bool WaitForTotal(int count)
    {
        std::unique_lock lock(mutex_);
        return parsed_.wait_for(lock, 10s, [&] {
            int total = 0;
            for (const auto& [name, parses] : parses_) total += parses;
            return total >= count;
        });
    }
    int MostAtOnce() const { return most_at_once_; }

private:
    std::mutex                 mutex_;
    std::condition_variable    parsed_;
    std::map<std::string, int> parses_;
    std::atomic<int>           running_ { 0 };
    std::atomic<int>           most_at_once_ { 0 };
};

std::vector<std::string> Names(int count)
{
    std::vector<std::string> names;
    for (int i = 0; i < count; ++i) names.push_back("picture " + std::to_string(i));
    return names;
}

} // namespace

TEST(ImageDecodeAhead, GivesEachPictureOnceInWhateverOrderTheyAreTaken)
{
    SlowParser parser;
    auto       names = Names(24);
    names.push_back("broken");
    ImageDecodeAhead decodes(parser, names, 4);
    auto             order = names;
    std::rotate(order.begin(), order.begin() + 7, order.end());
    std::reverse(order.begin(), order.begin() + 5);
    for (const auto& name : order) {
        const auto image = decodes.take(name);
        EXPECT_EQ(parser.Parses(name), 1) << name;
        if (name == "broken") {
            EXPECT_EQ(image, nullptr);
        } else {
            ASSERT_NE(image, nullptr) << name;
            EXPECT_EQ(image->key, name);
        }
    }
    // What was not listed, and what was taken before, is decoded like without this.
    EXPECT_NE(decodes.take("another"), nullptr);
    EXPECT_NE(decodes.take(names.front()), nullptr);
    EXPECT_EQ(parser.Parses(names.front()), 2);
}

TEST(ImageDecodeAhead, AnExceptionDoesNotStrandTheCallerOrStopLaterImages)
{
    SlowParser       parser;
    ImageDecodeAhead decodes(parser, { "throws", "next" }, 1);
    ASSERT_TRUE(parser.WaitForTotal(1)) << "the worker never started";
    EXPECT_EQ(decodes.take("throws"), nullptr);
    ASSERT_TRUE(parser.WaitForTotal(2)) << "the worker did not continue";
    EXPECT_NE(decodes.take("next"), nullptr);
    EXPECT_EQ(decodes.take("throws"), nullptr) << "a later, synchronous retry must fail safely too";
}

TEST(ImageDecodeAhead, NeverHoldsMorePicturesNobodyTookThanItHasThreads)
{
    SlowParser       parser;
    ImageDecodeAhead decodes(parser, Names(24), 3);
    ASSERT_TRUE(parser.WaitForTotal(3));
    // Time enough for a fourth, if one were on its way.
    std::this_thread::sleep_for(50ms);
    EXPECT_EQ(parser.Total(), 3) << "it decoded on with nobody taking anything";
    EXPECT_LE(parser.MostAtOnce(), 3);
    EXPECT_NE(decodes.take("picture 0"), nullptr);
    ASSERT_TRUE(parser.WaitForTotal(4));
    std::this_thread::sleep_for(50ms);
    EXPECT_EQ(parser.Total(), 4);
}

TEST(ImageDecodeAhead, GoingAwayDropsWhatWasNotTaken)
{
    SlowParser parser;
    { ImageDecodeAhead decodes(parser, Names(24), 4); }
    const int total = parser.Total();
    EXPECT_LE(total, 4);
    std::this_thread::sleep_for(50ms);
    EXPECT_EQ(parser.Total(), total) << "a thread outlived it";
}
