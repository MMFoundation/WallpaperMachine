#include "Audio/SoundManager.h"

#include <gtest/gtest.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <memory>
#include <thread>

namespace wallpaper::audio
{
namespace
{

using namespace std::chrono_literals;

// Counts how many frames the output pipeline pulled, so the test can see
// whether playback advanced.
class CountingStream final : public SoundStream {
public:
    uint64_t NextPcmData(void* data, uint32_t frame_count) override {
        auto* out = static_cast<float*>(data);
        for (uint32_t i = 0; i < frame_count * m_channels; i++) out[i] = 0.25f;
        m_frames.fetch_add(frame_count, std::memory_order_relaxed);
        return frame_count;
    }
    void PassDesc(const Desc& desc) override { m_channels = desc.channels; }

    uint64_t Frames() const { return m_frames.load(std::memory_order_relaxed); }

private:
    uint32_t              m_channels { 0 };
    std::atomic<uint64_t> m_frames { 0 };
};

// The sound-manager calls MainHandler::loadScene makes for a scene
// (primeSoundPlayback on the first load, then UnMountAll).
void LoadScene(SoundManager& sm, bool first_load) {
    if (first_load) sm.Play();
    sm.UnMountAll();
}

// Waits until the stream stops being read (ring buffer full, nothing
// consuming it). Returns false if it keeps advancing.
bool StreamSettles(const CountingStream& stream) {
    uint64_t last = stream.Frames();
    for (int i = 0; i < 40; i++) {
        std::this_thread::sleep_for(50ms);
        const uint64_t now = stream.Frames();
        if (now == last) return true;
        last = now;
    }
    return false;
}

bool StreamAdvances(const CountingStream& stream) {
    const uint64_t start = stream.Frames();
    for (int i = 0; i < 40; i++) {
        std::this_thread::sleep_for(50ms);
        if (stream.Frames() > start) return true;
    }
    return false;
}

TEST(SoundOutputLifecycleTest, DeviceRunsOnlyWithChannelsWhilePlayingUnmuted) {
    SoundManager sm(SoundManager::OutputBackend::Null);
    EXPECT_FALSE(sm.OutputStarted()) << "after construction";

    sm.SetMuted(true);
    EXPECT_FALSE(sm.OutputStarted()) << "muted with no channels";
    sm.SetMuted(false);
    EXPECT_FALSE(sm.OutputStarted()) << "unmuted with no channels";

    LoadScene(sm, true);
    EXPECT_FALSE(sm.OutputStarted()) << "load without sound layers";

    auto stream = std::make_shared<CountingStream>();
    sm.MountStream(stream);
    EXPECT_TRUE(sm.OutputStarted()) << "mounted, playing, unmuted";
    EXPECT_TRUE(StreamAdvances(*stream));

    sm.Pause();
    EXPECT_FALSE(sm.OutputStarted()) << "paused";
    ASSERT_TRUE(StreamSettles(*stream));
    const auto paused_frames = stream->Frames();
    std::this_thread::sleep_for(150ms);
    EXPECT_EQ(stream->Frames(), paused_frames) << "stream position frozen while paused";

    sm.Play();
    EXPECT_TRUE(sm.OutputStarted()) << "resumed";
    EXPECT_TRUE(StreamAdvances(*stream));

    sm.SetMuted(true);
    EXPECT_FALSE(sm.OutputStarted()) << "muted";
    ASSERT_TRUE(StreamSettles(*stream));
    const auto muted_frames = stream->Frames();
    std::this_thread::sleep_for(150ms);
    EXPECT_EQ(stream->Frames(), muted_frames) << "stream position frozen while muted";

    sm.SetMuted(false);
    EXPECT_TRUE(sm.OutputStarted()) << "unmuted";

    sm.UnMountAll();
    EXPECT_FALSE(sm.OutputStarted()) << "after UnMountAll";
    sm.Pause();
    sm.Play();
    EXPECT_FALSE(sm.OutputStarted()) << "play with no channels";

    sm.MountStream(std::make_shared<CountingStream>());
    EXPECT_TRUE(sm.OutputStarted()) << "remount while playing";
    LoadScene(sm, false);
    EXPECT_FALSE(sm.OutputStarted()) << "reload unmounts previous layers";
}

TEST(SoundOutputLifecycleTest, ScriptSoundsRetireIndividuallyAndCannotSurviveASceneChange) {
    SoundManager sm(SoundManager::OutputBackend::Null);
    sm.Play();
    auto mount = sm.MountForCurrentScene();
    auto first = std::make_shared<CountingStream>();
    auto second = std::make_shared<CountingStream>();
    auto firstMount = mount(first);
    auto secondMount = mount(second);
    ASSERT_TRUE(firstMount && secondMount);
    EXPECT_TRUE(StreamAdvances(*first));
    firstMount.reset();
    EXPECT_EQ(first.use_count(), 1);
    EXPECT_TRUE(sm.OutputStarted());
    EXPECT_TRUE(StreamAdvances(*second));
    secondMount.reset();
    EXPECT_EQ(second.use_count(), 1);
    EXPECT_FALSE(sm.OutputStarted());

    auto stale = mount(first);
    sm.UnMountAll();
    EXPECT_EQ(first.use_count(), 1);
    EXPECT_FALSE(mount(first)) << "the former scene cannot add channels to its replacement";
    auto next = sm.MountForCurrentScene()(second);
    ASSERT_TRUE(next);
    stale.reset();
    EXPECT_TRUE(sm.OutputStarted());
    EXPECT_TRUE(StreamAdvances(*second));
}

TEST(SoundOutputLifecycleTest, ScriptPausePreservesTheUnreadBlocksAndStopsOnSceneChange) {
    SoundManager sm(SoundManager::OutputBackend::Null);
    auto stream = std::make_shared<CountingStream>();
    auto cue = sm.MountForCurrentScene()(stream);
    ASSERT_TRUE(cue);
    // The device is stopped. Two full blocks are queued without consuming any samples.
    ASSERT_TRUE(StreamSettles(*stream));
    const auto buffered = stream->Frames();
    ASSERT_GT(buffered, 0u);
    cue->Pause();
    EXPECT_FALSE(cue->Playing());
    ASSERT_TRUE(cue->Resume());
    ASSERT_TRUE(StreamSettles(*stream));
    EXPECT_EQ(stream->Frames(), buffered) << "resume must not skip the queued audio";
    sm.Play();
    EXPECT_TRUE(StreamAdvances(*stream));
    cue->Pause();
    EXPECT_FALSE(sm.OutputStarted());
    sm.UnMountAll();
    EXPECT_FALSE(cue->Resume());
    EXPECT_FALSE(sm.OutputStarted());
}

TEST(SoundOutputLifecycleTest, ScriptMountHandlesDoNotKeepAnOutputDeviceAlive) {
    SoundManager::SceneMount mount;
    auto stream = std::make_shared<CountingStream>();
    std::shared_ptr<void> handle;
    {
        SoundManager sm(SoundManager::OutputBackend::Null);
        mount = sm.MountForCurrentScene();
        handle = mount(stream);
        ASSERT_TRUE(handle);
    }
    EXPECT_EQ(stream.use_count(), 1);
    EXPECT_FALSE(mount(stream));
    handle.reset();
}

TEST(SoundOutputLifecycleTest, MutedHostNeverStartsOutput) {
    // Lock-screen extension: muted before the scene loads.
    SoundManager sm(SoundManager::OutputBackend::Null);
    sm.SetMuted(true);
    EXPECT_FALSE(sm.OutputStarted());
    LoadScene(sm, true);
    sm.MountStream(std::make_shared<CountingStream>());
    EXPECT_FALSE(sm.OutputStarted());
    sm.Pause();
    sm.Play();
    EXPECT_FALSE(sm.OutputStarted());
}

TEST(SoundOutputLifecycleTest, PausedBeforeMountDoesNotStartOutput) {
    SoundManager sm(SoundManager::OutputBackend::Null);
    auto         stream = std::make_shared<CountingStream>();
    sm.MountStream(stream);
    EXPECT_FALSE(sm.OutputStarted()) << "never played";
    sm.Play();
    EXPECT_TRUE(sm.OutputStarted());
}

TEST(SoundOutputLifecycleTest, ZeroVolumeStopsAndAvoidsStartingOutput) {
    SoundManager sm(SoundManager::OutputBackend::Null);
    sm.SetVolume(0.0f);
    LoadScene(sm, true);
    auto stream = std::make_shared<CountingStream>();
    sm.MountStream(stream);
    EXPECT_FALSE(sm.OutputStarted()) << "volume 0 must not start CoreAudio output";

    sm.SetVolume(0.5f);
    EXPECT_TRUE(sm.OutputStarted()) << "raising volume above 0 starts output";
    EXPECT_TRUE(StreamAdvances(*stream));

    sm.SetVolume(0.0f);
    EXPECT_FALSE(sm.OutputStarted()) << "lowering volume to 0 stops output";
    ASSERT_TRUE(StreamSettles(*stream));
    const auto silent_frames = stream->Frames();
    std::this_thread::sleep_for(150ms);
    EXPECT_EQ(stream->Frames(), silent_frames) << "stream position frozen at volume 0";

    sm.SetVolume(0.25f);
    EXPECT_TRUE(sm.OutputStarted()) << "restoring volume restarts output";
}

} // namespace
} // namespace wallpaper::audio
