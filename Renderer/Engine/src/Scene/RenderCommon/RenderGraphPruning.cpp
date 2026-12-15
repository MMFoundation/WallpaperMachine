#include "RenderGraphPruning.hpp"

#include "RenderCommon/ScenePass.hpp"
#include "Scene/Scene.h"
#include "Scene/SceneImageEffectLayer.h"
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
using ConsumerMap = std::unordered_map<i32, std::vector<std::shared_ptr<SceneNode>>>;
using NodeMap     = std::unordered_map<i32, std::shared_ptr<SceneNode>>;

bool ParseLayerSourceRef(std::string_view key, i32& out_id)
{
    if (IsSpecLinkTex(key)) {
        const uint32_t id = ParseLinkTex(key);
        if (id == 0) return false;
        out_id = static_cast<i32>(id);
        return true;
    }
    if (! StartsWithText(key, WE_IMAGE_LAYER_COMPOSITE_PREFIX)) return false;
    const std::string_view suffix = key.substr(WE_IMAGE_LAYER_COMPOSITE_PREFIX.size());
    if (suffix.empty()) return false;
    i32        parsed   = 0;
    const auto [end_ptr, ec] =
        std::from_chars(suffix.data(), suffix.data() + suffix.size(), parsed);
    if (ec != std::errc() || end_ptr != suffix.data() + suffix.size()) return false;
    if (parsed == 0) return false;
    out_id = parsed;
    return true;
}

void RecordMaterialLayerRefs(const Scene& scene, const SceneMaterial* material,
                             const std::shared_ptr<SceneNode>& consumer,
                             ConsumerMap&                      consumers)
{
    if (material == nullptr) return;
    for (const auto& tex : material->textures) {
        i32 source_id = 0;
        if (! ParseLayerSourceRef(tex, source_id)) continue;
        if (! scene.layer_texture_sources.contains(source_id)) continue;
        consumers[source_id].push_back(consumer);
    }
}

void CollectMeshLayerRefs(const Scene& scene, const SceneMesh* mesh,
                          const std::shared_ptr<SceneNode>& consumer, ConsumerMap& consumers)
{
    if (mesh == nullptr) return;
    for (const auto& slot : mesh->MaterialSlots()) {
        RecordMaterialLayerRefs(scene, slot.get(), consumer, consumers);
    }
}

void CollectEffectLayerRefs(const Scene& scene, const std::shared_ptr<SceneNode>& node,
                            ConsumerMap& consumers)
{
    const auto cam_it = scene.cameras.find(node->Camera());
    if (cam_it == scene.cameras.end() || cam_it->second == nullptr) return;
    if (! cam_it->second->HasImgEffect()) return;
    const auto effect_layer = cam_it->second->GetImgEffect();
    if (effect_layer == nullptr) return;
    const std::size_t count = effect_layer->EffectCount();
    for (std::size_t i = 0; i < count; ++i) {
        const auto& effect = effect_layer->GetEffect(i);
        if (effect == nullptr) continue;
        for (const auto& enode : effect->nodes) {
            if (enode.sceneNode == nullptr) continue;
            CollectMeshLayerRefs(scene, enode.sceneNode->Mesh(), node, consumers);
        }
    }
}

void CollectSceneNodes(const Scene& scene, const std::shared_ptr<SceneNode>& node,
                       NodeMap& node_by_id, ConsumerMap& consumers)
{
    if (node == nullptr) return;
    if (node->ID() != 0) node_by_id.try_emplace(node->ID(), node);
    CollectMeshLayerRefs(scene, node->Mesh(), node, consumers);
    CollectEffectLayerRefs(scene, node, consumers);
    for (const auto& child : node->GetChildren()) {
        CollectSceneNodes(scene, child, node_by_id, consumers);
    }
}

bool IsConsumerActive(SceneNode* node, const std::unordered_set<i32>& live_sources)
{
    for (SceneNode* cur = node; cur != nullptr; cur = cur->Parent()) {
        if (cur->ID() != 0 && live_sources.contains(cur->ID())) return true;
        if (! cur->Visible() && cur->VisibilitySettled()) return false;
    }
    return true;
}

void SeedAuthoredConsumers(const Scene& scene, const NodeMap& node_by_id, ConsumerMap& consumers,
                           std::unordered_set<i32>& out_live)
{
    for (const i32 source_id : scene.layer_texture_sources) {
        const auto found = scene.layer_texture_consumers.find(source_id);
        if (found == scene.layer_texture_consumers.end() || found->second.empty()) {
            out_live.insert(source_id);
            continue;
        }
        for (const i32 consumer_id : found->second) {
            if (consumer_id == 0) {
                out_live.insert(source_id);
                break;
            }
            const auto node_it = node_by_id.find(consumer_id);
            if (node_it == node_by_id.end()) {
                out_live.insert(source_id);
                break;
            }
            consumers[source_id].push_back(node_it->second);
        }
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

void RecordPrunedConsumers(Scene& scene, const ConsumerMap& consumers,
                           const std::unordered_set<i32>& live_sources)
{
    std::unordered_set<const SceneNode*> seen;
    for (const auto& weak : scene.render_excluded_nodes) {
        if (const auto node = weak.lock()) seen.insert(node.get());
    }
    for (const i32 source_id : scene.layer_texture_sources) {
        if (live_sources.contains(source_id)) continue;
        const auto found = consumers.find(source_id);
        if (found == consumers.end()) continue;
        for (const auto& consumer : found->second) {
            if (consumer == nullptr) continue;
            if (! seen.insert(consumer.get()).second) continue;
            scene.render_excluded_nodes.push_back(consumer);
        }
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
    if (rt == nullptr) return false;
    return rt->width > 0 && rt->height > 0 &&
           static_cast<int64_t>(rt->width) * static_cast<int64_t>(rt->height) >= 2000000LL;
}

bool ShouldSerializeLargeEffect(const Scene& scene, std::string_view first_target_key,
                                bool scene_pass_merge_enabled, bool reflection_pass,
                                int compose_depth)
{
    if (! LargeEffectSerializeEnabled() || ! scene_pass_merge_enabled) return false;
    if (scene.transparent_sorting || reflection_pass) return false;
    if (compose_depth != 0) return false;
    return IsLargeTransientEffectTarget(scene, first_target_key);
}

bool PassWritesDefault(const rg::Pass* pass, rg::NodeID pid, std::optional<rg::NodeID>& final_draw)
{
    if (const auto* draw = dynamic_cast<const DrawPass*>(pass)) {
        const bool is_default = draw->desc().output == SpecTex_Default;
        if (is_default) final_draw = pid;
        return is_default;
    }
    if (const auto* clear = dynamic_cast<const ClearPass*>(pass)) {
        return clear->desc().result == SpecTex_Default;
    }
    if (const auto* copy = dynamic_cast<const CopyPass*>(pass)) {
        return copy->desc().dst == SpecTex_Default;
    }
    return false;
}

} // namespace

bool IsHiddenForGood(const SceneNode* node)
{
    for (; node != nullptr; node = node->Parent()) {
        if (! node->Visible() && node->VisibilitySettled()) return true;
    }
    return false;
}

bool NodeSamplesReflection(SceneNode* node)
{
    if (node == nullptr || node->Mesh() == nullptr) return false;
    const auto& mesh = *node->Mesh();
    for (const auto& part : mesh.Submeshes()) {
        const auto* material = mesh.MaterialForSlot(part.material_slot);
        if (material == nullptr) continue;
        if (std::find(material->textures.begin(), material->textures.end(), kReflectionTarget) !=
            material->textures.end()) {
            return true;
        }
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
    if (scene.layer_texture_sources.empty()) {
        scene.active_layer_texture_sources.clear();
        scene.has_active_layer_texture_sources = true;
        return scene.transparent_sorting && ! custom_sort;
    }
    NodeMap     node_by_id;
    ConsumerMap consumers;
    CollectSceneNodes(scene, scene.sceneGraph, node_by_id, consumers);
    SeedAuthoredConsumers(scene, node_by_id, consumers, out_live);

    bool changed = true;
    while (changed) {
        changed = false;
        for (const i32 source_id : scene.layer_texture_sources) {
            if (out_live.contains(source_id)) continue;
            const auto found = consumers.find(source_id);
            if (found == consumers.end()) continue;
            if (SourceHasActiveConsumer(found->second, out_live)) {
                out_live.insert(source_id);
                changed = true;
            }
        }
    }
    scene.active_layer_texture_sources     = out_live;
    scene.has_active_layer_texture_sources = true;
    RecordPrunedConsumers(scene, consumers, out_live);
    if (! out_live.empty()) return true;
    return scene.transparent_sorting && ! custom_sort;
}

void MaybeSerializeLargeEffectPasses(const Scene& scene, rg::RenderGraph& graph,
                                     std::string_view first_target_key,
                                     bool scene_pass_merge_enabled, bool reflection_pass,
                                     int compose_depth, const std::vector<rg::NodeID>& passes,
                                     std::size_t first_idx,
                                     std::optional<rg::NodeID>& prev_final_draw)
{
    if (first_idx >= passes.size()) return;
    if (! ShouldSerializeLargeEffect(scene, first_target_key, scene_pass_merge_enabled,
                                     reflection_pass, compose_depth)) {
        return;
    }
    std::optional<rg::NodeID> final_default_draw;
    for (std::size_t k = first_idx; k < passes.size(); ++k) {
        const rg::NodeID pid            = passes[k];
        const bool       writes_default = PassWritesDefault(graph.getPass(pid), pid, final_default_draw);
        if (writes_default || ! prev_final_draw.has_value()) continue;
        if (pid == *prev_final_draw) continue;
        if (! graph.mustPrecede(pid, *prev_final_draw)) {
            graph.orderBefore(*prev_final_draw, pid);
        }
    }
    if (final_default_draw.has_value()) {
        prev_final_draw = *final_default_draw;
    }
}

} // namespace wallpaper::render
