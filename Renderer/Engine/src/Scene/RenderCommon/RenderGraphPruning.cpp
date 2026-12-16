#include "RenderGraphPruning.hpp"

#include "RenderCommon/ScenePass.hpp"
#include "Scene/Scene.h"
#include "Scene/SceneImageEffectLayer.h"
#include "Scene/SceneLight.hpp"
#include "Scene/SceneReflection.hpp"
#include "SpecTexs.hpp"

#include <charconv>
#include <memory>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>

namespace wallpaper::render
{
namespace
{

using rg::ClearPass;
using rg::CopyPass;
using rg::DrawPass;
using ConsumerMap  = std::unordered_map<i32, std::vector<std::shared_ptr<SceneNode>>>;
struct OrderedNode {
    std::shared_ptr<SceneNode> node;
    std::size_t rank;
};
using NodeMap = std::unordered_map<i32, OrderedNode>;
using ExcludedSet  = std::unordered_set<const SceneNode*>;

struct ConsumerScanState
{
    const Scene&             scene;
    NodeMap                  node_by_id;
    ConsumerMap              consumers;
    std::unordered_set<i32>& out_live;
};

bool ExactParseInt(std::string_view suffix, i32& out)
{
    i32        parsed        = 0;
    const auto [end_ptr, ec] = std::from_chars(suffix.data(), suffix.data() + suffix.size(), parsed);
    if (ec != std::errc() || end_ptr != suffix.data() + suffix.size()) return false;
    if (parsed == 0) return false;
    out = parsed;
    return true;
}

bool ParseCompositeLayerRef(std::string_view key, i32& out_id)
{
    if (! StartsWithText(key, WE_IMAGE_LAYER_COMPOSITE_PREFIX)) return false;
    const std::string_view suffix = key.substr(WE_IMAGE_LAYER_COMPOSITE_PREFIX.size());
    return ! suffix.empty() && ExactParseInt(suffix, out_id);
}

bool ParseLayerSourceRef(std::string_view key, i32& out_id)
{
    if (! IsSpecLinkTex(key)) return ParseCompositeLayerRef(key, out_id);
    const uint32_t id = ParseLinkTex(key);
    out_id            = static_cast<i32>(id);
    return id != 0;
}

void AddSourceConsumer(ConsumerScanState& state, i32 source_id,
                       const std::shared_ptr<SceneNode>& consumer)
{
    state.consumers[source_id].push_back(consumer);
}

void RecordSingleTexRef(ConsumerScanState& state, std::string_view tex,
                        const std::shared_ptr<SceneNode>& consumer)
{
    i32 source_id = 0;
    if (! ParseLayerSourceRef(tex, source_id)) return;
    if (state.scene.layer_texture_sources.contains(source_id)) {
        AddSourceConsumer(state, source_id, consumer);
    }
}

void RecordMaterialLayerRefs(ConsumerScanState& state, const SceneMaterial* material,
                             const std::shared_ptr<SceneNode>& consumer)
{
    if (material == nullptr) return;
    for (const auto& tex : material->textures) {
        RecordSingleTexRef(state, tex, consumer);
    }
}

void CollectMeshLayerRefs(ConsumerScanState& state, const SceneMesh* mesh,
                          const std::shared_ptr<SceneNode>& consumer)
{
    if (mesh == nullptr) return;
    for (const auto& slot : mesh->MaterialSlots()) {
        RecordMaterialLayerRefs(state, slot.get(), consumer);
    }
}

std::shared_ptr<SceneImageEffectLayer> ResolveNodeEffectLayer(const Scene&     scene,
                                                              const SceneNode& node)
{
    const auto cam_it = scene.cameras.find(node.Camera());
    if (cam_it == scene.cameras.end() || cam_it->second == nullptr) return nullptr;
    return cam_it->second->HasImgEffect() ? cam_it->second->GetImgEffect() : nullptr;
}

void CollectSingleEffectRefs(ConsumerScanState& state, const SceneImageEffect& effect,
                             const std::shared_ptr<SceneNode>& consumer)
{
    for (const auto& enode : effect.nodes) {
        if (enode.sceneNode != nullptr) {
            CollectMeshLayerRefs(state, enode.sceneNode->Mesh(), consumer);
        }
    }
}

void CollectEffectLayerRefs(ConsumerScanState& state, const std::shared_ptr<SceneNode>& node)
{
    const auto effect_layer = ResolveNodeEffectLayer(state.scene, *node);
    if (effect_layer == nullptr) return;
    const std::size_t count = effect_layer->EffectCount();
    for (std::size_t i = 0; i < count; ++i) {
        const auto& effect = effect_layer->GetEffect(i);
        if (effect != nullptr) CollectSingleEffectRefs(state, *effect, node);
    }
}

void CollectSceneNodes(ConsumerScanState& state, const std::shared_ptr<SceneNode>& node)
{
    if (node == nullptr) return;
    if (node->ID() != 0) {
        state.node_by_id.try_emplace(node->ID(), node, state.node_by_id.size());
    }
    CollectMeshLayerRefs(state, node->Mesh(), node);
    CollectEffectLayerRefs(state, node);
    for (const auto& child : node->GetChildren()) {
        CollectSceneNodes(state, child);
    }
}

bool NodeSettledHidden(const SceneNode* node)
{
    return ! node->Visible() && node->VisibilitySettled();
}

bool IsConsumerActive(SceneNode* node, const std::unordered_set<i32>& live_sources)
{
    for (SceneNode* cur = node; cur != nullptr; cur = cur->Parent()) {
        if (cur->ID() != 0 && live_sources.contains(cur->ID())) return true;
        if (NodeSettledHidden(cur)) return false;
    }
    return true;
}

std::shared_ptr<SceneNode> LookupConsumerNode(const NodeMap& node_by_id, i32 consumer_id)
{
    if (consumer_id == 0) return nullptr;
    const auto it = node_by_id.find(consumer_id);
    return it == node_by_id.end() ? nullptr : it->second.node;
}

void SeedSingleSourceConsumers(i32 source_id, const std::vector<i32>& consumer_ids,
                               ConsumerScanState& state)
{
    if (consumer_ids.empty()) {
        state.out_live.insert(source_id);
        return;
    }
    for (const i32 consumer_id : consumer_ids) {
        auto node = LookupConsumerNode(state.node_by_id, consumer_id);
        if (node == nullptr) {
            state.out_live.insert(source_id);
            return;
        }
        AddSourceConsumer(state, source_id, node);
    }
}

void RecordLightCookieRef(ConsumerScanState& state, const SceneLight* light)
{
    if (light == nullptr || light->cookie().empty()) return;
    i32 source_id = 0;
    if (! ParseLayerSourceRef(light->cookie(), source_id)) return;
    if (state.scene.layer_texture_sources.contains(source_id)) {
        state.out_live.insert(source_id);
    }
}

void SeedLightCookieConsumers(ConsumerScanState& state)
{
    for (const auto& light : state.scene.lights) {
        RecordLightCookieRef(state, light.get());
    }
}

void SeedAuthoredConsumers(ConsumerScanState& state)
{
    for (const i32 source_id : state.scene.layer_texture_sources) {
        const auto found = state.scene.layer_texture_consumers.find(source_id);
        if (found == state.scene.layer_texture_consumers.end()) {
            state.out_live.insert(source_id);
            continue;
        }
        SeedSingleSourceConsumers(source_id, found->second, state);
    }
}

bool SourceHasActiveConsumer(const std::vector<std::shared_ptr<SceneNode>>& entries,
                             const std::unordered_set<i32>&                 live_sources)
{
    for (const auto& node : entries) {
        if (node == nullptr || IsConsumerActive(node.get(), live_sources)) return true;
    }
    return false;
}

// An earlier reader can need the preceding frame on the first tick it
// becomes visible. Keep that history warm even while this reader is hidden.
bool MayReadPriorFrame(const ConsumerScanState& state, i32 source_id)
{
    if (state.scene.transparent_sorting) return true;
    const auto source = state.node_by_id.find(source_id);
    if (source == state.node_by_id.end()) return false;
    const auto readers = state.consumers.find(source_id);
    if (readers == state.consumers.end()) return false;
    for (const auto& node : readers->second) {
        const auto reader = state.node_by_id.find(node->ID());
        if (reader != state.node_by_id.end() && reader->second.rank <= source->second.rank) return true;
    }
    return false;
}

bool TryPropagateSource(ConsumerScanState& state, i32 source_id)
{
    if (state.out_live.contains(source_id)) return false;
    const auto found = state.consumers.find(source_id);
    if (found == state.consumers.end()) return false;
    if (! SourceHasActiveConsumer(found->second, state.out_live)) return false;
    state.out_live.insert(source_id);
    return true;
}

bool PropagateLivePass(ConsumerScanState& state)
{
    bool changed = false;
    for (const i32 source_id : state.scene.layer_texture_sources) {
        if (TryPropagateSource(state, source_id)) changed = true;
    }
    return changed;
}

ExcludedSet CollectExistingExcludedNodes(const Scene& scene)
{
    ExcludedSet seen;
    for (const auto& weak : scene.render_excluded_nodes) {
        if (const auto node = weak.lock()) seen.insert(node.get());
    }
    return seen;
}

void TryInsertExcludedNode(Scene& scene, const std::shared_ptr<SceneNode>& consumer,
                           ExcludedSet& seen)
{
    if (consumer == nullptr) return;
    if (seen.insert(consumer.get()).second) scene.render_excluded_nodes.push_back(consumer);
}

void AppendSourceExcludedConsumers(Scene& scene, const std::vector<std::shared_ptr<SceneNode>>& list,
                                   ExcludedSet& seen)
{
    for (const auto& consumer : list) {
        TryInsertExcludedNode(scene, consumer, seen);
    }
}

void RecordPrunedConsumers(Scene& scene, const ConsumerMap& consumers,
                           const std::unordered_set<i32>& live_sources)
{
    ExcludedSet seen = CollectExistingExcludedNodes(scene);
    for (const i32 source_id : scene.layer_texture_sources) {
        if (live_sources.contains(source_id)) continue;
        const auto found = consumers.find(source_id);
        if (found != consumers.end()) AppendSourceExcludedConsumers(scene, found->second, seen);
    }
}

bool LargeEffectSerializeEnabled()
{
    static const bool enabled = [] {
        const char* value = std::getenv("WALLPAPER_MACHINE_LARGE_EFFECT_SERIALIZE");
        return value == nullptr || std::string_view(value) != "0";
    }();
    return enabled;
}

bool IsLargeTransientEffectTarget(const Scene& scene, std::string_view first_target_key)
{
    if (first_target_key.empty()) return false;
    const SceneRenderTarget* rt = scene.FindRenderTarget(first_target_key);
    if (rt == nullptr || rt->width <= 0) return false;
    if (rt->height <= 0) return false;
    return static_cast<int64_t>(rt->width) * static_cast<int64_t>(rt->height) >= 2000000LL;
}

bool ShouldSerializeLargeEffect(const LargeEffectSerializeArgs& args)
{
    if (! LargeEffectSerializeEnabled() || ! args.scene_pass_merge_enabled) return false;
    if (args.scene.transparent_sorting || args.reflection_pass) return false;
    if (args.compose_depth != 0) return false;
    return IsLargeTransientEffectTarget(args.scene, args.first_target_key);
}

bool DrawPassWritesDefault(const rg::Pass* pass, rg::NodeID pid,
                           std::optional<rg::NodeID>& final_draw)
{
    const auto* draw = dynamic_cast<const DrawPass*>(pass);
    if (draw == nullptr || draw->desc().output != SpecTex_Default) return false;
    final_draw = pid;
    return true;
}

bool ClearPassWritesDefault(const rg::Pass* pass)
{
    const auto* clear = dynamic_cast<const ClearPass*>(pass);
    return clear != nullptr && clear->desc().result == SpecTex_Default;
}

bool CopyPassWritesDefault(const rg::Pass* pass)
{
    const auto* copy = dynamic_cast<const CopyPass*>(pass);
    return copy != nullptr && copy->desc().dst == SpecTex_Default;
}

bool PassWritesDefault(const rg::Pass* pass, rg::NodeID pid, std::optional<rg::NodeID>& final_draw)
{
    if (DrawPassWritesDefault(pass, pid, final_draw)) return true;
    if (ClearPassWritesDefault(pass)) return true;
    return CopyPassWritesDefault(pass);
}

bool ShouldOrderPassAfter(const LargeEffectSerializeArgs& args, rg::NodeID pid)
{
    if (! args.prev_final_draw.has_value() || pid == *args.prev_final_draw) return false;
    return ! args.graph.mustPrecede(pid, *args.prev_final_draw);
}

void OrderEffectPassAfterPrevious(const LargeEffectSerializeArgs& args, rg::NodeID pid,
                                  std::optional<rg::NodeID>& final_default_draw)
{
    if (PassWritesDefault(args.graph.getPass(pid), pid, final_default_draw)) return;
    if (ShouldOrderPassAfter(args, pid)) {
        args.graph.orderBefore(*args.prev_final_draw, pid);
    }
}

bool MaterialSamplesReflection(const SceneMaterial* material)
{
    if (material == nullptr) return false;
    return std::find(material->textures.begin(), material->textures.end(), kReflectionTarget) !=
           material->textures.end();
}

} // namespace

bool IsHiddenForGood(const SceneNode* node)
{
    for (; node != nullptr; node = node->Parent()) {
        if (NodeSettledHidden(node)) return true;
    }
    return false;
}

bool NodeSamplesReflection(SceneNode* node)
{
    if (node == nullptr || node->Mesh() == nullptr) return false;
    const auto& mesh = *node->Mesh();
    for (const auto& part : mesh.Submeshes()) {
        if (MaterialSamplesReflection(mesh.MaterialForSlot(part.material_slot))) return true;
    }
    return false;
}

bool SceneReflectionRequested(SceneNode* node)
{
    if (node == nullptr) return false;
    if (node->PlanarReflectionKind() == SceneNode::ReflectionKind::Model &&
        NodeSamplesReflection(node)) {
        return true;
    }
    for (const auto& child : node->GetChildren()) {
        if (SceneReflectionRequested(child.get())) return true;
    }
    return false;
}

bool IsDirectLayerProducer(const Scene& scene, SceneNode* node,
                           const std::unordered_set<i32>& live_sources)
{
    const i32 id = node->ID();
    if (id != 0 && scene.layer_texture_sources.contains(id)) {
        return live_sources.contains(id);
    }
    if (node->MustProduce()) return true;
    return id != 0 && live_sources.contains(id);
}

bool ComputeLiveLayerTextureSources(Scene& scene, bool custom_sort,
                                    std::unordered_set<i32>& out_live)
{
    scene.render_excluded_nodes.clear();
    out_live.clear();
    ConsumerScanState state { scene, {}, {}, out_live };
    if (! scene.layer_texture_sources.empty()) {
        CollectSceneNodes(state, scene.sceneGraph);
        SeedAuthoredConsumers(state);
        SeedLightCookieConsumers(state);
        for (const auto id : scene.layer_texture_sources)
            if (MayReadPriorFrame(state, id)) out_live.insert(id);
        while (PropagateLivePass(state)) {}
        RecordPrunedConsumers(scene, state.consumers, out_live);
    }
    scene.active_layer_texture_sources     = out_live;
    scene.has_active_layer_texture_sources = true;
    if (! out_live.empty()) return true;
    return scene.transparent_sorting && ! custom_sort;
}

void PreserveLightCookieTargets(Scene& scene)
{
    scene.light_cookie_targets.clear();
    for (const auto& light : scene.lights) {
        if (!light || light->cookie().empty()) continue;
        auto* target = scene.FindRenderTarget(light->cookie());
        if (!target) continue;
        target->carriesPreviousFrame = true;
        scene.light_cookie_targets.insert(scene.ResolveRenderTargetName(light->cookie()));
    }
}

void MaybeSerializeLargeEffectPasses(const LargeEffectSerializeArgs& args)
{
    if (args.first_idx >= args.passes.size()) return;
    if (! ShouldSerializeLargeEffect(args)) return;
    std::optional<rg::NodeID> final_default_draw;
    for (std::size_t k = args.first_idx; k < args.passes.size(); ++k) {
        OrderEffectPassAfterPrevious(args, args.passes[k], final_default_draw);
    }
    if (final_default_draw.has_value()) {
        args.prev_final_draw = *final_default_draw;
    }
}

} // namespace wallpaper::render
