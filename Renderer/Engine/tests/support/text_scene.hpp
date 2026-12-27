// Scenes with text layers, parsed in memory, and the small measuring helpers the text tests share.
//
// `TextWorld` is a scratch tree with two mounts (`/assets`, the wallpaper's own files, and
// `/provided`, a second root such as a user font folder) plus the engine's built-in assets. It
// parses a scene document the way the host does and hands back the scene with its runtime; nothing
// draws and no window or Metal device is involved.
#pragma once

#include "Project/ProjectProperties.hpp"
#include "Runtime/SceneRuntimeContext.hpp"
#include "Scene/Scene.h"

#include <nlohmann/json.hpp>

#include <filesystem>
#include <initializer_list>
#include <map>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace wallpaper::audio
{
class SoundManager;
}

namespace we_test
{

using Json = nlohmann::json;

/// How the scenes of a world read one file: how often, and where the last read put its bytes.
struct FileReads {
    int         opened { 0 };
    const void* read_into { nullptr };
    /// What the file shrinks to under the next read; 0 leaves it whole.
    std::size_t cut_next_to { 0 };
};

class TextWorld {
public:
    TextWorld();
    ~TextWorld();
    TextWorld(const TextWorld&)            = delete;
    TextWorld& operator=(const TextWorld&) = delete;

    /// Writes a file the scene reads as `/assets/<path>`.
    void PutAsset(const std::string& path, std::string_view bytes);
    /// Writes a file the scene reads as `/provided/<path>`.
    void PutProvided(const std::string& path, std::string_view bytes);

    /// The reads of a file so far, by the path scenes know it by (`/assets/<path>`).
    FileReads ReadsOf(const std::string& path) const;
    /// Cuts the next read of a file short after `bytes` bytes, as when it shrinks meanwhile: its
    /// size is `bytes` from then on, until it is opened again.
    void CutNextRead(const std::string& path, std::size_t bytes);

    /// Parses `scene_json`; null when the parser refuses it.
    std::shared_ptr<wallpaper::Scene> Load(const Json& document, wallpaper::ProjectProperties properties = {});
    /// Parses `scene_json` with no property table, which makes a scene without a runtime.
    std::shared_ptr<wallpaper::Scene> LoadWithoutRuntime(const Json& document);

private:
    std::shared_ptr<wallpaper::Scene> Parse(const Json& document, const wallpaper::ProjectProperties* properties);

    std::filesystem::path                  root_;
    std::shared_ptr<std::map<std::string, FileReads>> reads_;
    std::unique_ptr<wallpaper::audio::SoundManager> sound_;
};

// ---- scene documents -----------------------------------------------------------------------

/// A scene file: camera, quiet `general`, and `objects`. Canvas defaults to 640x360.
Json SceneDocument(std::vector<Json> objects, int width = 640, int height = 360);

/// A text object. `text` is whatever the file holds for the property (a string or an object);
/// `extra` keys replace the defaults (Arial, 20 pt, origin 0, centred, visible).
Json TextObject(int id, const std::string& name, const Json& text, const Json& extra = Json::object());

/// A group layer other layers can name as `parent`.
Json GroupObject(int id, const std::string& name);

// ---- looking at the parsed scene -----------------------------------------------------------

struct Box {
    float min_x { 0 }, max_x { 0 }, min_y { 0 }, max_y { 0 };
    [[nodiscard]] float W() const { return max_x - min_x; }
    [[nodiscard]] float H() const { return max_y - min_y; }
    [[nodiscard]] float CX() const { return (min_x + max_x) * 0.5f; }
    [[nodiscard]] float CY() const { return (min_y + max_y) * 0.5f; }
};

/// The local x/y extent of a mesh's vertices.
Box PositionBox(const wallpaper::SceneMesh& mesh);
/// The extent of its texture coordinates (u as x, v as y).
Box TexCoordBox(const wallpaper::SceneMesh& mesh);

/// A direct child of the scene graph root with this name, or null.
wallpaper::SceneNode* RootChild(wallpaper::Scene& scene, std::string_view name);
/// The first texture key of material slot 0 of the node's mesh ("" when there is none).
std::string CardTexture(wallpaper::SceneNode& node);

/// How many glyph quads the layer's mono/MSDF glyph submesh draws.
std::size_t GlyphQuads(wallpaper::SceneNode& node);

/// Pumps the text worker until none of `names` is dirty; false if that never happens.
bool PumpUntilClean(wallpaper::SceneRuntimeContext& runtime, std::initializer_list<std::string> names);
bool PumpUntilClean(wallpaper::SceneRuntimeContext& runtime, const std::vector<std::string>& names);

/// Counts texels of an atlas mip with coverage above zero (R8 coverage, or RGBA8 alpha).
std::size_t InkTexels(const wallpaper::Image& image);

} // namespace we_test
