#pragma once
#include <memory>
#include <cstdint>
#include <functional>
#include <string>
#include "Utils/Logging.h"
#include "Core/NoCopyMove.hpp"

namespace wallpaper
{

namespace fs
{
class IBinaryStream;
}
namespace audio
{

class SoundStream : NoCopy, NoMove {
public:
    struct Desc {
        uint32_t channels;
        uint32_t sampleRate;
    };
    struct Options {
        bool loop { true };
    };

public:
    SoundStream()          = default;
    virtual ~SoundStream() = default;

    virtual uint64_t NextPcmData(void* pData, uint32_t frameCount) = 0;
    virtual void     PassDesc(const Desc&)                         = 0;
    // End of a finite stream, distinct from a temporary short read.
    virtual bool     Finished() const { return false; }
};
std::unique_ptr<SoundStream> CreateSoundStream(std::shared_ptr<fs::IBinaryStream>,
                                               const SoundStream::Desc&,
                                               SoundStream::Options options = {});

class SoundManager : NoCopy, NoMove {
public:
    // Null discards output on miniaudio's null backend (headless tests).
    enum class OutputBackend
    {
        System,
        Null,
    };

    explicit SoundManager(OutputBackend backend = OutputBackend::System);
    ~SoundManager();
    void MountStream(std::unique_ptr<SoundStream>&&);
    void MountStream(std::shared_ptr<SoundStream>);
    // A script can add and remove sounds while a scene plays. The returned
    // handle owns just that mount. UnMountAll invalidates the old scene's factory.
    class SceneChannel {
    public:
        virtual ~SceneChannel() = default;
        virtual void Pause() = 0;
        virtual bool Resume() = 0;
        virtual bool Playing() const = 0;
    };
    using SceneMount = std::function<std::shared_ptr<SceneChannel>(std::shared_ptr<SoundStream>)>;
    SceneMount MountForCurrentScene();
    void UnMountAll();
    void Play();
    void Pause();
    // True while the output device is started (IO running).
    bool OutputStarted() const;
    // How many times the output device has started, so a start that was stopped again
    // before anyone looked still shows.
    uint64_t OutputStarts() const;

    float Volume() const;
    bool  Muted() const;
    void  SetMuted(bool);
    void  SetVolume(float);

private:
    class impl;
    std::shared_ptr<impl> pImpl;
};
} // namespace audio
} // namespace wallpaper
