// Exercise thisScene.createLayer through the parser and the real script bridge.
// ParseRig supplies a private file space and the null audio backend.
#include "support/schema_fixtures.hpp"
#include "audio/sound_test_support.hpp"

#include <gtest/gtest.h>

#include <chrono>
#include <thread>

namespace
{
using namespace we_schema;

FileMap SoundAssets()
{
    using namespace wallpaper::audio::testing;
    FileMap assets = BasicAssets();
    const auto data = MakeWav(WavFormat::Int16, 1, 48000, 24000);
    assets["/sounds/cue.wav"] = std::string(reinterpret_cast<const char*>(data.data()), data.size());
    return assets;
}

std::shared_ptr<wallpaper::Scene> Stage(ParseRig& rig, const std::string& script, const std::string& front = {})
{
    Json layers = Json::array({ { { "id", 1 }, { "name", "owner" }, { "image", "image.json" },
                                  { "visible", { { "value", true }, { "script", script } } } } });
    if (!front.empty()) layers.push_back({ { "id", 2 }, { "name", front }, { "image", "image.json" } });
    return rig.Parse(QuietScene(layers, { { "bloom", false } }), ParseOptions { .live = true });
}

TEST(ScriptMadeSound, ANewSoundPlaysByNameAndLeavesTheOtherLayersAloneWhenDestroyed)
{
    ParseRig rig(SoundAssets());
    auto scene = Stage(rig, R"JS(
        let sound;
        export function init() {
            sound = thisScene.createLayer({name: 'effect', sound: ['sounds/cue.wav'],
                playbackmode: 'single', startsilent: true, muteineditor: true, volume: 0});
            if (sound.isPlaying() || !sound.muteineditor) throw new Error('wrong initial sound state');
            sound.volume = 0.45;
            sound.play();
        }
        let ticks = 0;
        export function update() {
            if (++ticks === 2) {
                sound.stop();
                thisScene.destroyLayer(sound);
            }
            return true;
        }
    )JS");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(1.0 / 60.0);
    ASSERT_EQ(rt.scriptErrorCount(), 0u);
    const auto sound = rt.ResolveLayerName("effect");
    ASSERT_TRUE(rt.HasSoundLayer(sound));
    EXPECT_EQ(rt.SoundLayerPlaybackMode(sound), "single");
    EXPECT_TRUE(rt.SoundLayerPlaying(sound));
    EXPECT_FLOAT_EQ(rt.SoundLayerVolume(sound), 0.45f);
    EXPECT_EQ(rt.LayerCount(), 2u);
    rt.ConsumeSceneGraphMutationFlag();
    rt.Tick(1.0 / 60.0);
    EXPECT_EQ(rt.scriptErrorCount(), 0u);
    EXPECT_FALSE(rt.HasSoundLayer(sound));
    EXPECT_EQ(rt.LayerCount(), 1u);
    EXPECT_FALSE(rt.ConsumeSceneGraphMutationFlag()) << "an audio-only change needs no render graph";
}

TEST(ScriptMadeSound, AStartSilentLayerOpensItsChannelOnlyForPlayback)
{
    ParseRig rig(SoundAssets());
    rig.sound().Play();
    auto scene = Stage(rig, R"JS(
        export function init() {
            thisScene.createLayer({name: 'cue', sound: ['sounds/cue.wav'], startsilent: true});
        }
    )JS");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(0);
    const auto key = rt.ResolveLayerName("cue");
    ASSERT_TRUE(rt.HasSoundLayer(key));
    EXPECT_EQ(rig.sound().OutputStarts(), 0u);
    ASSERT_TRUE(rt.PlaySoundLayer(key));
    EXPECT_TRUE(rig.sound().OutputStarted());
    ASSERT_TRUE(rt.PauseSoundLayer(key));
    EXPECT_FALSE(rt.SoundLayerPlaying(key));
    EXPECT_FALSE(rig.sound().OutputStarted());
    ASSERT_TRUE(rt.PlaySoundLayer(key));
    EXPECT_TRUE(rt.SoundLayerPlaying(key));
    ASSERT_TRUE(rt.StopSoundLayer(key));
    EXPECT_FALSE(rig.sound().OutputStarted());
    ASSERT_TRUE(rt.PlaySoundLayer(key));
    ASSERT_TRUE(rt.DestroyLayer(key));
    EXPECT_FALSE(rig.sound().OutputStarted());
}

TEST(ScriptMadeSound, AOneShotDrainsRetiresAndCanPlayAgainWithoutFurtherSceneTicks)
{
    using namespace std::chrono_literals;
    ParseRig rig(SoundAssets());
    rig.sound().Play();
    auto scene = Stage(rig, R"JS(
        export function init() {
            thisScene.createLayer({name:'tap', sound:['sounds/cue.wav'], playbackmode:'single'});
        }
    )JS");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(0);
    const auto key = rt.ResolveLayerName("tap");
    ASSERT_TRUE(rt.HasSoundLayer(key));
    for (unsigned play = 1; play <= 2; ++play) {
        if (play == 2) ASSERT_TRUE(rt.PlaySoundLayer(key));
        ASSERT_TRUE(rt.SoundLayerPlaying(key));
        EXPECT_EQ(rig.sound().OutputStarts(), play);
        const auto until = std::chrono::steady_clock::now() + 3s;
        while (rig.sound().OutputStarted() && std::chrono::steady_clock::now() < until) {
            std::this_thread::sleep_for(10ms);
        }
        EXPECT_FALSE(rig.sound().OutputStarted());
        EXPECT_FALSE(rt.SoundLayerPlaying(key));
    }
}

TEST(ScriptMadeSound, DestroyingTheParentAlsoRetiresItsSound)
{
    ParseRig rig(SoundAssets());
    rig.sound().Play();
    auto scene = Stage(rig, R"JS(
        export function init() {
            const parent = thisScene.createLayer({image: 'image.json', name:'group'});
            thisScene.createLayer({name:'child', sound:['sounds/cue.wav'], parent});
        }
    )JS");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(0);
    const auto child = rt.ResolveLayerName("child");
    const auto group = rt.ResolveLayerName("group");
    ASSERT_TRUE(rt.HasSoundLayer(child));
    EXPECT_EQ(rt.NodeParentName(child), group);
    EXPECT_TRUE(rig.sound().OutputStarted());
    ASSERT_TRUE(rt.DestroyLayer(group));
    EXPECT_FALSE(rt.HasSoundLayer(child));
    EXPECT_FALSE(rig.sound().OutputStarted());
}

TEST(ScriptLayerPosition, TopLevelCreationSurvivesTheFinalAuthoredLayerOrder)
{
    ParseRig rig(SoundAssets());
    auto scene = Stage(rig, R"JS(
        thisScene.createLayer({name:'back', sound:['sounds/cue.wav'], startsilent:true}, IScene.BEFORE);
        thisScene.createLayer({name:'middle', sound:['sounds/cue.wav'], startsilent:true}, IScene.AFTER);
        export function update(value) { return value; }
    )JS", "front");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(0);
    ASSERT_EQ(rt.scriptErrorCount(), 0u);
    ASSERT_EQ(rt.LayerCount(), 4u);
    EXPECT_EQ(rt.LayerIndex("back"), 0);
    EXPECT_EQ(rt.LayerIndex("owner"), 1);
    EXPECT_EQ(rt.LayerIndex("middle"), 2);
    EXPECT_EQ(rt.LayerIndex("front"), 3);
}

TEST(ScriptLayerPosition, ATopLevelSortOfAnAuthoredLayerCanOverrideAnEarlierInsertion)
{
    ParseRig rig(SoundAssets());
    auto scene = Stage(rig, R"JS(
        thisScene.createLayer({name:'cue', sound:['sounds/cue.wav'], startsilent:true}, IScene.BEFORE);
        thisScene.sortLayer('owner', 0);
        export function update(value) { return value; }
    )JS", "front");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(0);
    ASSERT_EQ(rt.scriptErrorCount(), 0u);
    EXPECT_EQ(rt.LayerIndex("owner"), 0);
    EXPECT_EQ(rt.LayerIndex("cue"), 1);
    EXPECT_EQ(rt.LayerIndex("front"), 2);
}

TEST(ScriptLayerPosition, RelativeInsertionUsesTheOwnerPositionAfterReadingOptions)
{
    ParseRig rig(SoundAssets());
    auto scene = Stage(rig, R"JS(
        export function init() {
            const cue = {name:'outer', sound:['sounds/cue.wav'], startsilent:true,
                get playbackmode() {
                    thisScene.createLayer({name:'inner', sound:['sounds/cue.wav'], startsilent:true},
                                          IScene.BEFORE);
                    return 'single';
                }};
            thisScene.createLayer(cue, IScene.AFTER);
        }
    )JS", "front");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(0);
    ASSERT_EQ(rt.scriptErrorCount(), 0u);
    EXPECT_EQ(rt.LayerIndex("inner"), 0);
    EXPECT_EQ(rt.LayerIndex("owner"), 1);
    EXPECT_EQ(rt.LayerIndex("outer"), 2);
    EXPECT_EQ(rt.LayerIndex("front"), 3);
}

TEST(ScriptLayerPosition, AnEarlierSortCanMoveTheOwnerPastItsFutureSiblings)
{
    ParseRig rig(SoundAssets());
    auto scene = Stage(rig, R"JS(
        thisScene.sortLayer('owner', 999);
        thisScene.createLayer({name:'back', sound:['sounds/cue.wav'], startsilent:true}, IScene.BEFORE);
        thisScene.createLayer({name:'ahead', sound:['sounds/cue.wav'], startsilent:true}, IScene.AFTER);
        export function update(value) { return value; }
    )JS", "front");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(0);
    ASSERT_EQ(rt.scriptErrorCount(), 0u);
    EXPECT_EQ(rt.LayerIndex("front"), 0);
    EXPECT_EQ(rt.LayerIndex("back"), 1);
    EXPECT_EQ(rt.LayerIndex("owner"), 2);
    EXPECT_EQ(rt.LayerIndex("ahead"), 3);
}

TEST(ScriptLayerPosition, InsertBeforeAnExistingImageByIndex)
{
    ParseRig rig(BasicAssets());
    auto scene = Stage(rig, R"JS(
        export function init() {
            const at = thisScene.getLayerIndex('foreground');
            thisScene.createLayer({image:'image.json', name:'inserted'}, at);
        }
    )JS", "foreground");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(1.0 / 60.0);
    ASSERT_EQ(rt.scriptErrorCount(), 0u);
    const auto key = rt.ResolveLayerName("inserted");
    ASSERT_FALSE(key.empty());
    EXPECT_EQ(rt.LayerIndex(key), 1);
    EXPECT_LT(rt.NodeSiblingIndex(key), rt.NodeSiblingIndex("foreground"));
    EXPECT_EQ(rt.LayerIndex("foreground"), 2);
}

TEST(ScriptLayerPosition, RelativeAndInvalidIndicesAreHandledBeforePublishingTheLayer)
{
    ParseRig rig(BasicAssets());
    auto scene = Stage(rig, R"JS(
        export function init() {
            const make = name => ({image:'image.json', name});
            thisScene.createLayer(make('behind'), IScene.BEFORE);
            thisScene.createLayer(make('ahead'), IScene.AFTER);
            thisScene.createLayer(make('end'), -1);
            if (thisScene.createLayer(make('bad'), 'oops') !== null) throw new Error('invalid placement');
            if (thisScene.createLayer({sound: []}) !== null) throw new Error('no paths');
            if (thisScene.createLayer({sound: ['../other.wav']}) !== null) throw new Error('not a scene path');
        }
    )JS", "front");
    ASSERT_TRUE(scene && scene->runtime);
    auto& rt = *scene->runtime;
    rt.Tick(1.0 / 60.0);
    EXPECT_EQ(rt.scriptErrorCount(), 0u);
    ASSERT_EQ(rt.LayerCount(), 5u);
    EXPECT_EQ(rt.LayerIndex("behind"), 0);
    EXPECT_EQ(rt.LayerIndex("owner"), 1);
    EXPECT_EQ(rt.LayerIndex("ahead"), 2);
    EXPECT_EQ(rt.LayerIndex("front"), 3);
    EXPECT_EQ(rt.LayerIndex("end"), 4);
}

} // namespace
