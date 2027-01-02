#pragma once

#import <Metal/Metal.h>

#include <string>
#include <string_view>
#include <vector>

namespace wallpaper
{
struct SceneMetalStage;

namespace metal
{
struct MetalPipelineKey;

/// Borrowed only for a synchronous lookup or compile. The requesting scene
/// supplies its own archive directory, even when displays share a device.
struct MetalPipelineRequest
{
    const MetalPipelineKey&             key;
    const std::vector<SceneMetalStage>& stages;
    MTLVertexDescriptor*                vertex_descriptor;
    std::string_view                    archive_root;
};

[[nodiscard]] id<MTLRenderPipelineState> CachedMetalPipeline(
    id<MTLDevice> device, const MetalPipelineRequest& request, std::string* error);
[[nodiscard]] bool ValidateMetalStage(id<MTLDevice> device, const SceneMetalStage& stage,
                                      std::string* error);
void PurgeCompiledMetalLibraries(id<MTLDevice> device);

} // namespace metal
} // namespace wallpaper
