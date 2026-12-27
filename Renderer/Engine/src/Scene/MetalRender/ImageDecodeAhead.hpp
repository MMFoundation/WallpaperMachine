#pragma once

#include <condition_variable>
#include <cstddef>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace wallpaper
{
class IImageParser;
struct Image;
} // namespace wallpaper

namespace wallpaper::metal
{

/// Decodes a scene's pictures on a few threads while the thread that uploads them works through
/// the list. Decoding is most of what building a graph costs, and each picture is independent.
///
/// At most `threads` decoded pictures exist that nobody has taken, so the memory this needs over
/// decoding them one at a time is that many pictures, however long the list is.
class ImageDecodeAhead {
public:
    /// `names` in the order they are expected to be taken, each once. The parser must allow
    /// `Parse` from several threads, and must outlive this.
    ImageDecodeAhead(IImageParser& parser, std::vector<std::string> names, std::size_t threads);
    /// Waits for the pictures being decoded and drops what was not taken.
    ~ImageDecodeAhead();
    ImageDecodeAhead(const ImageDecodeAhead&)            = delete;
    ImageDecodeAhead& operator=(const ImageDecodeAhead&) = delete;

    /// What `IImageParser::Parse` gives for `name`. A picture no thread has begun, one taken
    /// before and one that was not listed are decoded here.
    [[nodiscard]] std::shared_ptr<Image> take(const std::string& name);

private:
    enum class Stage { Waiting, Decoding, Ready, Taken };
    struct Entry {
        Stage                  stage { Stage::Waiting };
        std::shared_ptr<Image> image;
    };

    std::shared_ptr<Image> decode(const std::string& name);
    void work();

    IImageParser&                          m_parser;
    const std::vector<std::string>         m_names;
    const std::size_t                      m_ahead_limit;
    std::mutex                             m_mutex;
    std::condition_variable                m_changed;
    std::unordered_map<std::string, Entry> m_entries;
    /// The first name in `m_names` that may still be waiting.
    std::size_t                            m_next { 0 };
    /// Pictures being decoded or decoded and not taken.
    std::size_t                            m_ahead { 0 };
    bool                                   m_stopping { false };
    std::vector<std::thread>               m_threads;
};

} // namespace wallpaper::metal
