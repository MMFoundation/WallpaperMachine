#pragma once

#include "RenderGraph/RenderGraph.hpp"
#include "Type.hpp"

#include <cstddef>
#include <optional>
#include <string_view>
#include <unordered_set>
#include <vector>

namespace wallpaper
{

class Scene;
class SceneImageEffectLayer;
class SceneNode;

namespace render
{

struct LargeEffectSerializeArgs
{
    const Scene&                     scene;
    rg::RenderGraph&                 graph;
    std::string_view                 first_target_key;
    bool                             scene_pass_merge_enabled { false };
    bool                             reflection_pass { false };
    int                              compose_depth { 0 };
    const std::vector<rg::NodeID>&   passes;
    std::size_t                      first_idx { 0 };
    std::optional<rg::NodeID>&       prev_final_draw;
};

/// True if `node` or an ancestor is hidden with settled visibility.
bool IsHiddenForGood(const SceneNode* node);

/// True if `node` samples the planar reflection target.
bool NodeSamplesReflection(SceneNode* node);

/// True if `node` or any descendant requests planar reflection.
bool SceneReflectionRequested(SceneNode* node);

/// True if `node` produces output directly rather than only through a descendant.
bool IsDirectLayerProducer(const Scene& scene, SceneNode* node,
                           const std::unordered_set<i32>& live_sources);

/// Computes the set of `scene.layer_texture_sources` reachable from any non-settled-hidden
/// consumer (including script-created layers and runtime material mutations), writes
/// `scene.active_layer_texture_sources`, registers pruned in-graph consumers in
/// `scene.render_excluded_nodes`, and returns whether object ordering is required.
bool ComputeLiveLayerTextureSources(Scene& scene, bool custom_sort,
                                    std::unordered_set<i32>& out_live);

/// Keep the pictures a spotlight may select, including a previous-frame read.
void PreserveLightCookieTargets(Scene& scene);

/// Orders a large transient effect chain strictly after the preceding large effect's
/// default-target draw so their intermediate targets never have overlapping lifetimes.
void MaybeSerializeLargeEffectPasses(const LargeEffectSerializeArgs& args);

} // namespace render
} // namespace wallpaper
