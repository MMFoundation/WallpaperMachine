// The JavaScript host that runs property scripts and scene scripts: layer wrapper identity, text
// layers, timers, the payload a cursor event hands a handler, a vec3 constant bound to a user
// property, and `sortLayer`. Programs are driven frame by frame with hand-chosen clocks.

#include "Runtime/DynamicValue.hpp"
#include "Runtime/SceneRuntimeContext.hpp"
#include "Runtime/SceneSettingResolver.hpp"
#include "Scene/Scene.h"
#include "Scene/SceneNode.h"
#include "Scripting/ScriptEngine.hpp"

#include <gtest/gtest.h>
#include <nlohmann/json.hpp>

#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace wallpaper
{
namespace
{

constexpr double kFrame = 1.0 / 60.0;

std::unique_ptr<SceneRuntimeContext> MakeRuntime(int w = 0, int h = 0, ProjectProperties properties = {})
{
    return CreateSceneRuntimeContext(SceneRuntimeBootstrap { .canvas_width = w,
                                                            .canvas_height = h,
                                                            .project_properties = std::move(properties) });
}

std::unique_ptr<PropertyScriptProgram> Start(ScriptEngine& engine, SceneRuntimeContext* runtime,
                                             const std::string& source, const std::string& layer = {},
                                             double clock = 0.0)
{
    ScriptHostContext host {};
    host.runtime_seconds = clock;
    auto program = engine.CreatePropertyScriptProgram(runtime, source, layer, {}, DynamicValue(0.0f), host);
    EXPECT_NE(program, nullptr);
    if (program != nullptr) EXPECT_TRUE(program->Valid());
    return program;
}

// One frame at scene clock `clock`; the script's number result.
float Frame(PropertyScriptProgram& program, double clock)
{
    ScriptHostContext host {};
    host.runtime_seconds = clock;
    const auto result = program.Evaluate(host, DynamicValue(0.0f));
    EXPECT_NE(result, nullptr);
    return result == nullptr ? -1000.0f : result->getFloat();
}

// ---- layer wrappers --------------------------------------------------------------------------

TEST(ScriptHost, EveryLookupOfALayerReturnsTheSameObject)
{
    auto rt = MakeRuntime();
    SceneNode node;
    rt->RegisterNode("probe", &node);
    auto program = Start(rt->scriptEngine(), rt.get(), R"js(
        var stored = thisScene.getObject('probe');
        export function update(value) {
            var mask = 0;
            if (stored === thisScene.getLayer('probe')) { mask += 1; }
            if (stored === thisLayer) { mask += 2; }
            if (thisScene.getSprite('probe') === thisLayer) { mask += 4; }
            if (thisScene.getObject('probe') === stored) { mask += 8; }
            return mask;
        }
    )js", "probe");
    ASSERT_NE(program, nullptr);

    const float mask = Frame(*program, 0.0);
    EXPECT_NE(static_cast<int>(mask) & 1, 0) << "getLayer differs from getObject";
    EXPECT_NE(static_cast<int>(mask) & 2, 0) << "thisLayer differs from the looked-up wrapper";
    EXPECT_NE(static_cast<int>(mask) & 4, 0) << "getSprite differs from thisLayer";
    EXPECT_NE(static_cast<int>(mask) & 8, 0) << "a repeated lookup builds a new wrapper";
    EXPECT_FLOAT_EQ(mask, 15.0f);
    EXPECT_EQ(rt->scriptErrorCount(), 0u);
}

// ---- text layers ------------------------------------------------------------------------------

TEST(ScriptHost, AScriptWritesATextLayerThroughEitherWrapper)
{
    auto rt = MakeRuntime();
    SceneNode node;
    rt->RegisterNode("caption", &node);
    TextLayerState state;
    state.text = "before";
    state.font_key = "Arial";
    state.point_size = 12.0f;
    rt->RegisterTextLayer("caption", state);
    ASSERT_EQ(rt->NodeText("caption"), "before");

    auto program = Start(rt->scriptEngine(), rt.get(), R"js(
        export function update(value) {
            thisLayer.text = 'after';
            var other = thisScene.getLayer('caption');
            other.text = other.text + ' indirect';
            return thisLayer.text === 'after indirect' ? 1 : -1;
        }
    )js", "caption");
    ASSERT_NE(program, nullptr);
    EXPECT_EQ(rt->NodeText("caption"), "before") << "nothing is written before the script runs";

    EXPECT_FLOAT_EQ(Frame(*program, 0.0), 1.0f);
    EXPECT_EQ(rt->NodeText("caption"), "after indirect");
    EXPECT_EQ(rt->scriptErrorCount(), 0u);

    // A number is converted to its text.
    auto numberRt = MakeRuntime();
    SceneNode numberNode;
    numberRt->RegisterNode("caption", &numberNode);
    numberRt->RegisterTextLayer("caption", state);
    auto numeric = Start(numberRt->scriptEngine(), numberRt.get(),
                         "export function update(value) { thisLayer.text = 42; return 0; }", "caption");
    ASSERT_NE(numeric, nullptr);
    Frame(*numeric, 0.0);
    EXPECT_EQ(numberRt->NodeText("caption"), "42");
}

// ---- timers -----------------------------------------------------------------------------------

constexpr const char* kOneShotAndCancel = R"js(
    var a = 0, b = 0;
    setTimeout(function () { a += 1; }, 100);
    var handle = engine.setTimeout(function () { b += 1; }, 100);
    clearTimeout(handle);
    export function update(value) { return a * 10 + b; }
)js";

TEST(ScriptTimers, AOneShotFiresOnceThroughEverySpellingAndACanceledOneNeverFires)
{
    ScriptEngine engine;
    auto program = Start(engine, nullptr, kOneShotAndCancel);
    ASSERT_NE(program, nullptr);
    EXPECT_FLOAT_EQ(Frame(*program, 0.05), 0.0f) << "nothing is due yet";
    EXPECT_FLOAT_EQ(Frame(*program, 0.15), 10.0f) << "one fired, the canceled one did not";
    EXPECT_FLOAT_EQ(Frame(*program, 0.30), 10.0f) << "a one-shot fires once";

    // Due exactly at its deadline.
    auto exact = Start(engine, nullptr, kOneShotAndCancel);
    ASSERT_NE(exact, nullptr);
    EXPECT_FLOAT_EQ(Frame(*exact, 0.10), 10.0f);

    // Either spelling of clear cancels either spelling of set.
    auto engineSpelling = Start(engine, nullptr, R"js(
        var n = 0;
        var h = engine.setInterval(function () { n += 1; }, 100);
        engine.clearInterval(h);
        export function update(value) { return n; }
    )js");
    ASSERT_NE(engineSpelling, nullptr);
    EXPECT_FLOAT_EQ(Frame(*engineSpelling, 0.5), 0.0f);

    auto mixed = Start(engine, nullptr, R"js(
        var n = 0;
        var h = setInterval(function () { n += 1; }, 100);
        clearTimeout(h);
        export function update(value) { return n; }
    )js");
    ASSERT_NE(mixed, nullptr);
    EXPECT_FLOAT_EQ(Frame(*mixed, 0.5), 0.0f);
}

TEST(ScriptTimers, AThrowingOneShotNeitherFiresAgainNorBlocksALaterTimer)
{
    auto rt = MakeRuntime();
    auto program = Start(rt->scriptEngine(), rt.get(), R"js(
        var landed = 0;
        setTimeout(function () { throw new Error('boom'); }, 100);
        setTimeout(function () { landed += 1; }, 150);
        export function update(value) { return landed; }
    )js");
    ASSERT_NE(program, nullptr);

    EXPECT_FLOAT_EQ(Frame(*program, 0.12), 0.0f);
    ASSERT_EQ(rt->scriptErrorCount(), 1u);
    EXPECT_FLOAT_EQ(Frame(*program, 0.20), 1.0f);
    ASSERT_EQ(rt->scriptErrorCount(), 1u);
    EXPECT_FLOAT_EQ(Frame(*program, 0.30), 1.0f);
    EXPECT_EQ(rt->scriptErrorCount(), 1u) << "the thrown one-shot is gone";

    // One error per pass, however many callbacks throw, and the healthy one in the pass still runs.
    auto crowded = MakeRuntime();
    auto together = Start(crowded->scriptEngine(), crowded.get(), R"js(
        var landed = 0;
        setTimeout(function () { throw new Error('one'); }, 100);
        setTimeout(function () { throw new Error('two'); }, 100);
        setTimeout(function () { landed += 1; }, 100);
        export function update(value) { return landed; }
    )js");
    ASSERT_NE(together, nullptr);
    EXPECT_FLOAT_EQ(Frame(*together, 0.2), 1.0f);
    EXPECT_EQ(crowded->scriptErrorCount(), 1u);
}

TEST(ScriptTimers, AThrowingIntervalKeepsItsScheduleAndDoesNotBlockLaterTimers)
{
    auto rt = MakeRuntime();
    auto program = Start(rt->scriptEngine(), rt.get(), R"js(
        var ticks = 0, landed = 0;
        setInterval(function () { ticks += 1; if (ticks === 1) { throw new Error('first run'); } }, 100);
        setTimeout(function () { landed += 1; }, 150);
        export function update(value) { return landed * 100 + ticks; }
    )js");
    ASSERT_NE(program, nullptr);

    EXPECT_FLOAT_EQ(Frame(*program, 0.12), 1.0f);
    ASSERT_EQ(rt->scriptErrorCount(), 1u);
    EXPECT_FLOAT_EQ(Frame(*program, 0.16), 101.0f);
    ASSERT_EQ(rt->scriptErrorCount(), 1u);
    EXPECT_FLOAT_EQ(Frame(*program, 0.18), 101.0f) << "next due at 0.2";
    ASSERT_EQ(rt->scriptErrorCount(), 1u);

    EXPECT_FLOAT_EQ(Frame(*program, 0.25), 102.0f) << "due at 0.2, and this run does not throw";
    EXPECT_FLOAT_EQ(Frame(*program, 0.90), 103.0f) << "a late interval fires once, without catching up";
    EXPECT_FLOAT_EQ(Frame(*program, 0.95), 103.0f) << "the next one is a period after the late run";
    EXPECT_FLOAT_EQ(Frame(*program, 1.05), 104.0f);
    EXPECT_EQ(rt->scriptErrorCount(), 1u);
}

// ---- cursor payload ---------------------------------------------------------------------------

constexpr const char* kCursorProbe = R"js(
    var count = 0, mask = 0, button = -1;
    function cursorDown(event) {
        count += 1;
        button = event.button;
        if (event.button === 1) { mask |= 1; }
        if (event.normalizedPosition.x === 0.25) { mask |= 2; }
        if (event.normalizedPosition.y === 0.75) { mask |= 4; }
        if (event.position.x === 480) { mask |= 8; }
        if (event.position.y === 270) { mask |= 16; }
        if (event.worldPosition.x === 480) { mask |= 32; }
        if (event.worldPosition.y === 270) { mask |= 64; }
    }
    function update() {
        var probe = scene.getObject('probe');
        probe.origin = new Vec3(mask, count, button);
        if (count === 1) { probe.visible = true; }
    }
)js";

struct CursorStage {
    std::unique_ptr<SceneRuntimeContext> rt = MakeRuntime(1920, 1080);
    SceneNode                            probe;

    CursorStage()
    {
        probe.SetVisible(false);
        rt->RegisterNode("probe", &probe);
        rt->RegisterSceneScript(kCursorProbe, "");
        rt->SetCursorInput(0.25f, 0.75f);
    }
};

TEST(ScriptHost, ACursorDownHandsTheButtonAndThePointerInEverySpelling)
{
    CursorStage stage;
    ASSERT_FALSE(stage.rt->NodeVisible("probe"));
    stage.rt->SetCursorButton(1, true);
    stage.rt->DispatchCursorDown(1);
    stage.rt->Tick(kFrame);

    const auto origin = stage.rt->NodeTranslate("probe");
    const int  mask = static_cast<int>(origin[0]);
    EXPECT_NE(mask & 1, 0) << "button";
    EXPECT_NE(mask & 2, 0) << "normalizedPosition.x";
    EXPECT_NE(mask & 4, 0) << "normalizedPosition.y";
    EXPECT_NE(mask & 8, 0) << "position.x";
    EXPECT_NE(mask & 16, 0) << "position.y";
    EXPECT_NE(mask & 32, 0) << "worldPosition.x";
    EXPECT_NE(mask & 64, 0) << "worldPosition.y";
    EXPECT_EQ(mask, 127);
    EXPECT_FLOAT_EQ(origin[1], 1.0f) << "the handler ran once";
    EXPECT_TRUE(stage.rt->NodeVisible("probe"));
    EXPECT_EQ(stage.rt->scriptErrorCount(), 0u);
}

TEST(ScriptHost, ACursorDownWithoutAButtonArgumentIsThePrimaryButton)
{
    CursorStage stage;
    stage.rt->DispatchCursorDown();
    stage.rt->Tick(kFrame);
    const auto origin = stage.rt->NodeTranslate("probe");
    EXPECT_FLOAT_EQ(origin[1], 1.0f);
    EXPECT_FLOAT_EQ(origin[2], 0.0f) << "event.button";
}

TEST(ScriptHost, EachDispatchRunsTheHandlerOnce)
{
    CursorStage stage;
    stage.rt->DispatchCursorDown(1);
    stage.rt->DispatchCursorDown(1);
    stage.rt->SetNodeVisible("probe", false);
    stage.rt->Tick(kFrame);
    EXPECT_FLOAT_EQ(stage.rt->NodeTranslate("probe")[1], 2.0f);
    EXPECT_FALSE(stage.rt->NodeVisible("probe")) << "the update rule only fires at exactly one";
}

// ---- a vec3 constant bound to a user property ---------------------------------------------------

TEST(ScriptHost, AVec3ConstantFollowsAUserPropertyHoldingThreeNumbers)
{
    auto rt = MakeRuntime(0, 0, { { "tintprop", RuntimeScalarValue::String("0.25 0.5 0.75") } });
    auto material = std::make_shared<SceneMaterial>();
    rt->RegisterMaterialConstant(
        material, "g_Tint",
        ResolveVec3Setting(*rt, { { "user", "tintprop" }, { "value", { 1.0, 1.0, 1.0 } } }));

    auto expect = [&](float x, float y, float z) {
        const auto found = material->customShader.constValues.find("g_Tint");
        ASSERT_NE(found, material->customShader.constValues.end());
        ASSERT_EQ(found->second.size(), 3u);
        EXPECT_FLOAT_EQ(found->second[0], x);
        EXPECT_FLOAT_EQ(found->second[1], y);
        EXPECT_FLOAT_EQ(found->second[2], z);
    };

    rt->Tick(kFrame);
    expect(0.25f, 0.5f, 0.75f);  // never the authored 1 1 1

    rt->ApplyProjectPropertyOverride({ { "tintprop", RuntimeScalarValue::String("0.1 0.2 0.3") } });
    rt->Tick(kFrame);
    expect(0.1f, 0.2f, 0.3f);

    // A document that adds an unrelated property leaves this one where the document put it.
    rt->ApplyProjectPropertyOverride({ { "tintprop", RuntimeScalarValue::String("0.1 0.2 0.3") },
                                       { "other", RuntimeScalarValue::String("9 9 9") } });
    rt->Tick(kFrame);
    expect(0.1f, 0.2f, 0.3f);

    // Whole documents: leaving the name out returns it to the value the runtime was built with.
    rt->ApplyProjectPropertyOverride({ { "other", RuntimeScalarValue::String("9 9 9") } });
    rt->Tick(kFrame);
    expect(0.25f, 0.5f, 0.75f);
}

// ---- sortLayer --------------------------------------------------------------------------------

struct Siblings {
    Scene                                scene;
    std::unique_ptr<SceneRuntimeContext> rt = MakeRuntime(1920, 1080);
    std::vector<std::shared_ptr<SceneNode>> nodes;

    Siblings()
    {
        rt->AttachScene(&scene);
        for (const char* name : { "first", "second", "third" }) {
            auto node = std::make_shared<SceneNode>(linalg::Vector3f(0, 0, 0), linalg::Vector3f(1, 1, 1),
                                                    linalg::Vector3f(0, 0, 0), name);
            scene.sceneGraph->AppendChild(node);
            rt->RegisterNode(name, node.get());
            nodes.push_back(node);
        }
    }
    int Index(const char* name) const { return rt->NodeSiblingIndex(name); }
};

TEST(ScriptHost, SortLayerFromAScriptMovesTheLayerOnceWhateverTheFrameCount)
{
    Siblings f;
    EXPECT_EQ(f.Index("first"), 0);
    EXPECT_EQ(f.Index("second"), 1);
    EXPECT_EQ(f.Index("third"), 2);
    f.rt->RegisterSceneScript("function update() { scene.sortLayer('first', 2); }", "");

    f.rt->Tick(kFrame);
    EXPECT_TRUE(f.rt->ConsumeSceneGraphMutationFlag());
    EXPECT_EQ(f.Index("first"), 2);
    EXPECT_EQ(f.Index("second"), 0);
    EXPECT_EQ(f.Index("third"), 1);

    f.rt->Tick(kFrame);
    EXPECT_FALSE(f.rt->ConsumeSceneGraphMutationFlag()) << "repeating the same sort changes nothing";
    EXPECT_EQ(f.Index("first"), 2);
    EXPECT_EQ(f.rt->scriptErrorCount(), 0u);
}

TEST(ScriptHost, SortLayerThroughTheRuntimeReportsWhetherAnythingMoved)
{
    Siblings f;
    EXPECT_TRUE(f.rt->SortLayer("third", 0));
    EXPECT_EQ(f.Index("third"), 0);
    EXPECT_EQ(f.Index("first"), 1);
    EXPECT_EQ(f.Index("second"), 2);
    EXPECT_FALSE(f.rt->SortLayer("third", 0));

    Siblings clamped;
    EXPECT_TRUE(clamped.rt->SortLayer("first", 99));
    EXPECT_EQ(clamped.Index("first"), 2);
    EXPECT_EQ(clamped.rt->LayerIndex("first"), 2);

    Siblings floored;
    EXPECT_TRUE(floored.rt->SortLayer("third", -5));
    EXPECT_EQ(floored.Index("third"), 0);
    EXPECT_EQ(floored.rt->LayerIndex("third"), 0);

    Siblings unknown;
    unknown.rt->ConsumeSceneGraphMutationFlag();
    EXPECT_FALSE(unknown.rt->SortLayer("missing", 0));
    EXPECT_FALSE(unknown.rt->ConsumeSceneGraphMutationFlag());
    EXPECT_EQ(unknown.Index("first"), 0);
    EXPECT_EQ(unknown.Index("second"), 1);
    EXPECT_EQ(unknown.Index("third"), 2);
}

TEST(ScriptHost, BrokenUpdateScriptIsDisabledAfterConsecutiveErrors)
{
    auto rt = MakeRuntime();
    ScriptLimits limits = rt->scriptEngine().Limits();
    limits.max_consecutive_errors = 4;
    rt->scriptEngine().SetLimits(limits);

    auto broken = Start(rt->scriptEngine(), rt.get(), R"js(
        export function update(value) {
            let undef = undefined;
            undef.visible = false;
            return value;
        }
    )js", "broken");
    ASSERT_NE(broken, nullptr);
    for (int i = 0; i < 4; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = i * kFrame;
        EXPECT_TRUE(broken->Valid());
        (void)broken->Evaluate(host, DynamicValue(0.0f));
    }
    EXPECT_FALSE(broken->Valid());
    const auto errors_when_disabled = rt->scriptErrorCount();
    EXPECT_EQ(errors_when_disabled, 5u);
    for (int i = 4; i < 12; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = i * kFrame;
        EXPECT_EQ(broken->Evaluate(host, DynamicValue(0.0f)), nullptr);
    }
    EXPECT_EQ(rt->scriptErrorCount(), errors_when_disabled);
}

TEST(ScriptHost, TransientUpdateErrorResetsConsecutiveErrorStreakOnSuccess)
{
    auto rt = MakeRuntime();
    ScriptLimits limits = rt->scriptEngine().Limits();
    limits.max_consecutive_errors = 4;
    rt->scriptEngine().SetLimits(limits);

    auto transient = Start(rt->scriptEngine(), rt.get(), R"js(
        var n = 0;
        export function update(value) {
            ++n;
            if (n % 4 !== 0 && n < 7) {
                throw new Error("transient");
            }
            return n;
        }
    )js", "transient");
    ASSERT_NE(transient, nullptr);
    for (int i = 0; i < 6; ++i) {
        EXPECT_TRUE(transient->Valid());
        (void)Frame(*transient, i * kFrame);
    }
    EXPECT_TRUE(transient->Valid());
    EXPECT_FLOAT_EQ(Frame(*transient, 6 * kFrame), 7.0f);
}

TEST(ScriptHost, SharedUpdateListenerErrorDisablesOwnerWithoutDisablingHealthyProgram)
{
    auto rt = MakeRuntime();
    ScriptLimits limits = rt->scriptEngine().Limits();
    limits.max_consecutive_errors = 4;
    rt->scriptEngine().SetLimits(limits);

    ProjectProperties props;
    ScriptHostContext init_host {};
    auto bad = rt->scriptEngine().CreateSceneScriptProgram(
        *rt, R"js(
            shared.badIntervals = 0;
            engine.setInterval(function () { shared.badIntervals += 1; }, 10);
            engine.on('update', function () {
                let missing = undefined;
                return missing.x;
            });
            export function init() {}
        )js", "bad_layer", props, init_host);
    auto good = rt->scriptEngine().CreateSceneScriptProgram(
        *rt, R"js(
            shared.goodTicks = 0;
            export function update() { shared.goodTicks += 1; }
        )js", "good_layer", props, init_host);
    ASSERT_NE(bad, nullptr);
    ASSERT_NE(good, nullptr);

    for (int i = 0; i < 10; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = (i + 1) * 0.02;
        if (bad->Valid()) bad->Tick(host);
        if (good->Valid()) good->Tick(host);
    }
    EXPECT_FALSE(bad->Valid());
    EXPECT_TRUE(good->Valid());

    auto probe = Start(rt->scriptEngine(), rt.get(), R"js(
        export function update() { return shared.goodTicks * 100 + shared.badIntervals; }
    )js", "probe");
    ASSERT_NE(probe, nullptr);
    EXPECT_FLOAT_EQ(Frame(*probe, 1.0), 1002.0f);
}

TEST(ScriptHost, SuccessfulSharedListenerRunsBreakItsOwnErrorStreak)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.max_consecutive_errors = 2;
    engine.SetLimits(limits);
    auto owner = Start(engine, rt.get(), R"js(
        var runs = 0;
        engine.on('update', function () {
            if (++runs % 2) throw new Error("intermittent");
        });
    )js");
    auto ticker = engine.CreateSceneScriptProgram(*rt, "export function update() {}", "ticker", {}, {});
    ASSERT_NE(owner, nullptr);
    ASSERT_NE(ticker, nullptr);
    for (int i = 0; i < 6; ++i) ticker->Tick({});
    EXPECT_TRUE(owner->Valid());
    EXPECT_EQ(rt->scriptErrorCount(), 3u);
}

TEST(ScriptHost, SuccessfulPropertyUpdatesDoNotMaskARepeatingListenerFailure)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.max_consecutive_errors = 2;
    engine.SetLimits(limits);
    auto owner = Start(engine, rt.get(), R"js(
        engine.on('update', function () { throw new Error("persistent"); });
        export function update(value) { return value; }
    )js");
    auto ticker = engine.CreateSceneScriptProgram(*rt, "export function update() {}", "ticker", {}, {});
    ASSERT_NE(owner, nullptr);
    ASSERT_NE(ticker, nullptr);
    for (int i = 0; i < 4; ++i) {
        if (owner->Valid()) (void)Frame(*owner, i * kFrame);
        ticker->Tick({});
    }
    EXPECT_FALSE(owner->Valid());
    EXPECT_TRUE(ticker->Valid());
    EXPECT_EQ(rt->scriptErrorCount(), 3u);
}

TEST(ScriptHost, AThrowingListenerRegisteredAfterAwaitCannotBlockLaterListenersForever)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.max_consecutive_errors = 2;
    engine.SetLimits(limits);
    auto owner = Start(engine, rt.get(), R"js(
        (async function () {
            await Promise.resolve();
            engine.on('update', function () { throw new Error("after await"); });
        })();
    )js");
    ASSERT_NE(owner, nullptr);
    auto ticker = engine.CreateSceneScriptProgram(*rt, R"js(
        shared.runs = 0;
        engine.on('update', function () { ++shared.runs; });
    )js", "ticker", {}, {});
    ASSERT_NE(ticker, nullptr);
    for (int i = 0; i < 5; ++i) ticker->Tick({});
    EXPECT_TRUE(ticker->Valid());
    auto probe = Start(engine, rt.get(), "export function update() { return shared.runs; }");
    ASSERT_NE(probe, nullptr);
    EXPECT_FLOAT_EQ(Frame(*probe, 1.0), 3.0f);
}

TEST(ScriptHost, APropertyListenerKeepsRunningWhenTheOnlySceneUpdateIsDisabled)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.max_consecutive_errors = 2;
    engine.SetLimits(limits);
    auto listener = Start(engine, rt.get(), R"js(
        shared.ticks = 0;
        engine.on('update', function () { ++shared.ticks; });
        export function update() { return shared.ticks; }
    )js");
    auto scene = engine.CreateSceneScriptProgram(*rt,
        "export function update() { throw new Error('broken'); }", "ticker", {}, {});
    ASSERT_NE(listener, nullptr);
    ASSERT_NE(scene, nullptr);
    for (int i = 0; i < 5; ++i) scene->Tick({});
    EXPECT_FALSE(scene->Valid());
    EXPECT_EQ(rt->scriptErrorCount(), 3u);
    EXPECT_FLOAT_EQ(Frame(*listener, 1.0), 5.0f);
}

TEST(ScriptHost, ASharedListenerTimeoutRetiresItsOwnerAndLeavesTheTickerAlone)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.call_budget_ms = 10;
    limits.max_consecutive_interrupts = 2;
    engine.SetLimits(limits);
    auto listener = Start(engine, rt.get(),
        "engine.on('update', function () { for (;;) {} });", "listener");
    auto scene = engine.CreateSceneScriptProgram(*rt,
        "export function update() {}", "ticker", {}, {});
    ASSERT_NE(listener, nullptr);
    ASSERT_NE(scene, nullptr);
    for (int i = 0; i < 4; ++i) scene->Tick({});
    EXPECT_FALSE(listener->Valid());
    EXPECT_TRUE(scene->Valid());
    EXPECT_EQ(rt->scriptErrorCount(), 3u);
}

TEST(ScriptHost, ASharedRegistrationHelperPreservesTheActiveCaller)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.max_consecutive_errors = 2;
    engine.SetLimits(limits);
    auto helper = Start(engine, rt.get(), R"js(
        async function later() { await Promise.resolve(); }
        shared.register = function () {
            engine.on('update', function () { throw new Error("caller"); });
        };
    )js", "helper");
    auto caller = engine.CreateSceneScriptProgram(*rt,
        "export function init() { shared.register(); }", "caller", {}, {});
    ASSERT_NE(helper, nullptr);
    ASSERT_NE(caller, nullptr);
    caller->Tick({});
    caller->Tick({});
    EXPECT_TRUE(helper->Valid());
    EXPECT_FALSE(caller->Valid());
}

TEST(ScriptHost, AsyncRegistrationKeepsTheSharedSceneAndWorksWithFrozenEngineMethods)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto first = Start(engine, rt.get(), "shared.original = scene; Object.freeze(engine);");
    ASSERT_NE(first, nullptr);
    auto next = Start(engine, rt.get(), R"js(
        shared.fired = 0;
        (async function () {
            await Promise.resolve();
            engine.setTimeout(function () { ++shared.fired; }, 1);
        })();
        export function update() { return scene === shared.original ? shared.fired : -1; }
    )js");
    ASSERT_NE(next, nullptr);
    EXPECT_FLOAT_EQ(Frame(*next, 1.0), 1.0f);
}

TEST(ScriptHost, TimersAndListenersRegisteredAfterAwaitRetireWithTheirProgram)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.max_consecutive_errors = 2;
    engine.SetLimits(limits);
    auto scene = engine.CreateSceneScriptProgram(*rt, R"js(
        shared.calls = 0;
        (async function () {
            await Promise.resolve();
            engine.setInterval(function () { shared.calls++; }, 1);
            setInterval(function () { shared.calls++; }, 1);
            engine.on('update', function () { shared.calls++; });
            thisScene.on('update', function () { shared.calls++; });
            scene.on('update', function () { shared.calls++; });
            shared.sameFactory = scene.createLayer === globalThis.scene.createLayer;
        })();
        export function update() { throw new Error("retire"); }
    )js", "owner", {}, {});
    ASSERT_NE(scene, nullptr);
    auto other = Start(engine, rt.get(), R"js(
        shared.peerTicks = 0;
        thisScene.on('update', function () { ++shared.peerTicks; });
        export function update() { return shared.peerTicks; }
    )js");
    ASSERT_NE(other, nullptr);
    for (int i = 1; i <= 5; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = i * kFrame;
        scene->Tick(host);
    }
    ASSERT_FALSE(scene->Valid());
    auto probe = Start(engine, rt.get(), "export function update() { return shared.sameFactory ? shared.calls : -1; }");
    ASSERT_NE(probe, nullptr);
    EXPECT_FLOAT_EQ(Frame(*probe, 1.0), 10.0f);
    EXPECT_FLOAT_EQ(Frame(*other, 1.0), 5.0f);
}

TEST(ScriptHost, ADisabledSceneStillDeliversAnotherProgramsDueTimer)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.max_consecutive_errors = 2;
    engine.SetLimits(limits);
    auto owner = Start(engine, rt.get(), R"js(
        shared.timer = 0;
        engine.setTimeout(function () { ++shared.timer; }, 200);
    )js");
    auto scene = engine.CreateSceneScriptProgram(*rt,
        "export function update() { throw new Error('broken'); }", "ticker", {}, {});
    ASSERT_NE(owner, nullptr);
    ASSERT_NE(scene, nullptr);
    scene->Tick({});
    scene->Tick({});
    ASSERT_FALSE(scene->Valid());
    ScriptHostContext later {};
    later.runtime_seconds = 0.5;
    scene->Tick(later);
    // Read at an earlier clock so the probe itself cannot deliver the timer.
    auto probe = Start(engine, rt.get(), "export function update() { return shared.timer; }");
    ASSERT_NE(probe, nullptr);
    EXPECT_FLOAT_EQ(Frame(*probe, 0.0), 1.0f);
}

TEST(ScriptHost, ARepeatingTimerCannotExhaustAnotherProgramsTickForever)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.call_budget_ms = 10;
    limits.max_consecutive_interrupts = 2;
    engine.SetLimits(limits);
    auto timer = Start(engine, rt.get(),
        "engine.setInterval(function () { for (;;) {} }, 1);", "timer");
    auto scene = engine.CreateSceneScriptProgram(*rt, R"js(
        shared.ticks = 0;
        engine.on('update', function () { ++shared.ticks; });
    )js", "ticker", {}, {});
    ASSERT_NE(timer, nullptr);
    ASSERT_NE(scene, nullptr);
    for (int i = 1; i <= 5; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = i * kFrame;
        scene->Tick(host);
    }
    EXPECT_FALSE(timer->Valid());
    EXPECT_TRUE(scene->Valid());
    auto probe = Start(engine, rt.get(), "export function update() { return shared.ticks; }");
    ASSERT_NE(probe, nullptr);
    EXPECT_FLOAT_EQ(Frame(*probe, 1.0), 3.0f);
}

// Advance on QuickJS budget polls, independent of machine load. Measure one
// unit of script work so one unit fits a call but two together exceed it.
void InstallSharedBudgetWork(SceneRuntimeContext& rt)
{
    auto& engine = rt.scriptEngine();
    const auto clock = std::make_shared<int64_t>(0);
    auto limits = engine.Limits();
    limits.clock_nanoseconds = [clock] { return *clock += 10000; };
    limits.max_consecutive_interrupts = 2;
    engine.SetLimits(limits);
    auto probe = Start(engine, &rt, R"js(
        shared.spend = function (units) {
            let total = 0;
            for (let i = 0; i < units * 100000; ++i) total += i;
            return total;
        };
        export function update() { return shared.spend(1); }
    )js");
    ASSERT_NE(probe, nullptr);
    (void)Frame(*probe, 0.0);
    const int64_t before = *clock;
    (void)Frame(*probe, 0.0);
    limits.call_budget_ms = 1.5 * static_cast<double>(*clock - before) / 1e6;
    ASSERT_GT(limits.call_budget_ms, 0.0);
    engine.SetLimits(limits);
}

TEST(ScriptHost, PropertyInitGetsTheCreationBudgetButUpdateKeepsTheCallBudget)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    ASSERT_NO_FATAL_FAILURE(InstallSharedBudgetWork(*rt));
    auto limits = engine.Limits();
    limits.creation_budget_ms = 2 * limits.call_budget_ms;
    engine.SetLimits(limits);

    // Two units fit the creation budget only. Four exceed even that budget.
    auto program = Start(engine, rt.get(), R"js(
        export function init() { shared.spend(2); return 42; }
        export function update() { shared.spend(2); return 99; }
    )js");
    ASSERT_NE(program, nullptr);
    const auto result = program->RunInit({}, DynamicValue(0.0f));
    ASSERT_NE(result, nullptr);
    EXPECT_FLOAT_EQ(result->getFloat(), 42.0f);
    EXPECT_EQ(rt->scriptErrorCount(), 0u);
    EXPECT_FLOAT_EQ(Frame(*program, kFrame), 0.0f);
    EXPECT_EQ(rt->scriptErrorCount(), 1u);

    auto slow = Start(engine, rt.get(), "export function init() { shared.spend(4); return 42; }");
    ASSERT_NE(slow, nullptr);
    EXPECT_EQ(slow->RunInit({}, DynamicValue(0.0f)), nullptr);
    EXPECT_EQ(rt->scriptErrorCount(), 2u);
}

TEST(ScriptHost, AListenerThatFitsItsOwnBudgetSurvivesASlowPrecedingUpdate)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    ASSERT_NO_FATAL_FAILURE(InstallSharedBudgetWork(*rt));
    auto listener = Start(engine, rt.get(), R"js(
        engine.on('update', function () { shared.spend(1); });
    )js", "listener");
    auto scene = engine.CreateSceneScriptProgram(*rt, R"js(
        export function update() { shared.spend(1); }
    )js", "ticker", {}, {});
    ASSERT_NE(listener, nullptr);
    ASSERT_NE(scene, nullptr);
    for (int i = 0; i < 4; ++i) scene->Tick({});
    EXPECT_GT(rt->scriptErrorCount(), 0u);
    EXPECT_TRUE(listener->Valid());
    EXPECT_TRUE(scene->Valid());
}

TEST(ScriptHost, ACallbackWithoutItsRequestedRetryBudgetDoesNotTakeASecondStrike)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    ASSERT_NO_FATAL_FAILURE(InstallSharedBudgetWork(*rt));
    // Tick one interrupts the listener. Tick two interrupts the timer before
    // the listener runs. On tick three both need a retry, but only the timer
    // gets it. Tick four finally lets the listener run with its full budget.
    auto timer = Start(engine, rt.get(), R"js(
        const work = [0, 3, 1, 0];
        engine.setInterval(function () { shared.spend(work.shift()); }, 1);
    )js", "early");
    auto listener = Start(engine, rt.get(), R"js(
        const work = [3, 1, 1];
        engine.on('update', function () { shared.spend(work.shift()); });
    )js", "late");
    auto scene = engine.CreateSceneScriptProgram(*rt, "export function update() {}", "ticker", {}, {});
    ASSERT_NE(timer, nullptr);
    ASSERT_NE(listener, nullptr);
    ASSERT_NE(scene, nullptr);
    for (int i = 1; i <= 4; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = i * kFrame;
        scene->Tick(host);
    }
    EXPECT_TRUE(listener->Valid());
    EXPECT_TRUE(timer->Valid());
    EXPECT_EQ(rt->scriptErrorCount(), 3u);
}

TEST(ScriptHost, AnAlternatingIntervalCannotStarveALaterRetry)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    ASSERT_NO_FATAL_FAILURE(InstallSharedBudgetWork(*rt));
    auto early = Start(engine, rt.get(), R"js(
        let n = 0;
        engine.setInterval(function () { shared.spend(++n % 2 ? 0 : 3); }, 1);
    )js", "early");
    auto late = Start(engine, rt.get(),
        "engine.setInterval(function () { shared.spend(3); }, 1);", "late");
    auto scene = engine.CreateSceneScriptProgram(*rt,
        "shared.steps = 0; export function update() { ++shared.steps; }", "ticker", {}, {});
    ASSERT_NE(early, nullptr);
    ASSERT_NE(late, nullptr);
    ASSERT_NE(scene, nullptr);
    for (int i = 1; i <= 12; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = i * kFrame;
        scene->Tick(host);
    }
    EXPECT_TRUE(early->Valid());
    EXPECT_FALSE(late->Valid());
    auto probe = Start(engine, rt.get(), "export function update() { return shared.steps; }");
    ASSERT_NE(probe, nullptr);
    EXPECT_GT(Frame(*probe, 0.0), 0.0f);
}

TEST(ScriptHost, AThrowingTimerFormatsItsErrorBeforeAnotherTimerSpendsTheBudget)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    ASSERT_NO_FATAL_FAILURE(InstallSharedBudgetWork(*rt));
    auto early = Start(engine, rt.get(), R"js(
        engine.setInterval(function () {
            throw {get message() { shared.spend(0.5); return "early"; }};
        }, 1);
    )js", "early");
    auto late = Start(engine, rt.get(),
        "engine.setInterval(function () { shared.spend(1); }, 1);", "late");
    auto scene = engine.CreateSceneScriptProgram(*rt, "export function update() {}", "ticker", {}, {});
    ASSERT_NE(early, nullptr);
    ASSERT_NE(late, nullptr);
    ASSERT_NE(scene, nullptr);
    for (int i = 1; i <= 4; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = i * kFrame;
        scene->Tick(host);
    }
    EXPECT_TRUE(early->Valid());
    EXPECT_TRUE(late->Valid());
    EXPECT_TRUE(scene->Valid());
}

TEST(ScriptHost, AnInterruptedListenerDoesNotHideASuccessfulDirectUpdate)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.call_budget_ms = 10;
    limits.max_consecutive_errors = 2;
    engine.SetLimits(limits);
    auto scene = engine.CreateSceneScriptProgram(*rt, R"js(
        var tick = 0;
        export function update() { if (++tick !== 2) throw new Error("transient"); }
        engine.on('update', function () { if (tick === 2) for (;;) {} });
    )js", "ticker", {}, {});
    ASSERT_NE(scene, nullptr);
    for (int i = 0; i < 3; ++i) scene->Tick({});
    EXPECT_TRUE(scene->Valid());
    EXPECT_EQ(rt->scriptErrorCount(), 3u);
}

TEST(ScriptHost, ARetiredTickerStillDeliversPeerCursorAndMediaListeners)
{
    auto rt = MakeRuntime();
    auto& engine = rt->scriptEngine();
    auto limits = engine.Limits();
    limits.max_consecutive_errors = 1;
    engine.SetLimits(limits);
    auto owner = Start(engine, rt.get(), R"js(
        shared.events = 0;
        engine.on('cursorClick', function () { shared.events += 1; });
        engine.on('mediaThumbnailChanged', function () { shared.events += 10; });
        export function update() { return shared.events; }
    )js");
    auto scene = engine.CreateSceneScriptProgram(*rt, R"js(
        export function update() { throw new Error("stop"); }
        export function cursorClick() { shared.events += 100; }
    )js", "ticker", {}, {});
    ASSERT_NE(owner, nullptr);
    ASSERT_NE(scene, nullptr);
    scene->Tick({});
    ASSERT_FALSE(scene->Valid());
    scene->DispatchCursorClick({});
    scene->DispatchMediaEventJson(R"({"type":"mediaThumbnailChanged"})");
    EXPECT_FLOAT_EQ(Frame(*owner, 1.0), 11.0f);
}

TEST(ScriptHost, FailedScriptLoadCleansUpRegisteredListenersAndTimers)
{
    auto rt = MakeRuntime();
    ProjectProperties props;
    ScriptHostContext init_host {};
    auto failed = rt->scriptEngine().CreateSceneScriptProgram(
        *rt, R"js(
            shared.orphanTicks = 0;
            engine.setInterval(function () { shared.orphanTicks += 1; }, 5);
            engine.on('update', function () {
                throw new Error("orphan update listener");
            });
            throw new Error("top-level load failure");
        )js", "failed_layer", props, init_host);
    EXPECT_EQ(failed, nullptr);

    auto healthy = rt->scriptEngine().CreateSceneScriptProgram(
        *rt, R"js(
            shared.healthyTicks = 0;
            export function update() { shared.healthyTicks += 1; }
        )js", "healthy_layer", props, init_host);
    ASSERT_NE(healthy, nullptr);

    const auto errors_before_ticks = rt->scriptErrorCount();
    for (int i = 0; i < 5; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = (i + 1) * 0.02;
        healthy->Tick(host);
    }
    EXPECT_TRUE(healthy->Valid());
    EXPECT_EQ(rt->scriptErrorCount(), errors_before_ticks);

    auto probe = Start(rt->scriptEngine(), rt.get(), R"js(
        export function update() { return shared.healthyTicks * 100 + shared.orphanTicks; }
    )js", "probe");
    ASSERT_NE(probe, nullptr);
    EXPECT_FLOAT_EQ(Frame(*probe, 1.0), 500.0f);
}

TEST(ScriptHost, FailedScriptLoadPrunesCanceledTimerAndClearsWakeDeadline)
{
    struct RestoreIdleSkip {
        bool prev { ScriptEngine::SetIdleEvaluationSkipForTests(true) };
        ~RestoreIdleSkip() { ScriptEngine::SetIdleEvaluationSkipForTests(prev); }
    } restore_idle_skip;

    auto rt = MakeRuntime();
    ProjectProperties props;
    ScriptHostContext init_host {};
    auto failed = rt->scriptEngine().CreateSceneScriptProgram(
        *rt, R"js(
            shared.failedTimerFired = 0;
            engine.setTimeout(function () { shared.failedTimerFired += 1; }, 5);
            throw new Error("top-level load failure");
        )js", "failed_timer_layer", props, init_host);
    EXPECT_EQ(failed, nullptr);

    auto idle_value = Start(rt->scriptEngine(), rt.get(), R"js(
        export function init() {}
    )js", "idle_value");
    ASSERT_NE(idle_value, nullptr);

    const float current = 7.0f;
    ASSERT_NO_FATAL_FAILURE((void)idle_value->Evaluate(init_host, DynamicValue(current)));

    ScriptEngine::ResetCallCounts();
    ScriptHostContext eval_host {};
    eval_host.runtime_seconds = 1.0;
    auto out = idle_value->Evaluate(eval_host, DynamicValue(current));
    EXPECT_EQ(out, nullptr);
    const auto counts = ScriptEngine::GetCallCounts();
    EXPECT_LE(counts.library_calls, 1u);
    EXPECT_EQ(counts.skipped_evaluations, 1u);

    auto probe = Start(rt->scriptEngine(), rt.get(), R"js(
        export function update() { return shared.failedTimerFired; }
    )js", "probe");
    ASSERT_NE(probe, nullptr);
    EXPECT_FLOAT_EQ(Frame(*probe, 2.0), 0.0f);
}

TEST(ScriptHost, UpdateLessPropertyScriptFailingSharedListenerStillDisables)
{
    struct RestoreIdleSkip {
        bool prev { ScriptEngine::SetIdleEvaluationSkipForTests(true) };
        ~RestoreIdleSkip() { ScriptEngine::SetIdleEvaluationSkipForTests(prev); }
    } restore_idle_skip;

    auto rt = MakeRuntime();
    ScriptLimits limits = rt->scriptEngine().Limits();
    limits.max_consecutive_errors = 4;
    rt->scriptEngine().SetLimits(limits);

    auto prop = Start(rt->scriptEngine(), rt.get(), R"js(
        export function init() {
            engine.on('update', function () {
                let missing = undefined;
                return missing.x;
            });
        }
    )js", "prop_listener_owner");
    ASSERT_NE(prop, nullptr);

    ProjectProperties props;
    ScriptHostContext init_host {};
    auto healthy = rt->scriptEngine().CreateSceneScriptProgram(
        *rt, R"js(
            shared.healthyCount = 0;
            export function update() { shared.healthyCount += 1; }
        )js", "healthy_scene_script", props, init_host);
    ASSERT_NE(healthy, nullptr);

    for (int i = 0; i < 8; ++i) {
        ScriptHostContext host {};
        host.runtime_seconds = (i + 1) * kFrame;
        if (prop->Valid()) (void)prop->Evaluate(host, DynamicValue(0.0f));
        if (healthy->Valid()) healthy->Tick(host);
    }
    EXPECT_FALSE(prop->Valid());
    EXPECT_TRUE(healthy->Valid());
}

} // namespace
} // namespace wallpaper
