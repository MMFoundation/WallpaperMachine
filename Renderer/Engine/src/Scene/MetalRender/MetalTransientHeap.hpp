#pragma once

#import <Metal/Metal.h>

#include <cstddef>
#include <cstdint>
#include <string>
#include <unordered_set>
#include <vector>

namespace wallpaper::metal
{

struct TransientTargetSpan
{
    std::size_t first { 0 };
    std::size_t last { 0 };
};

struct TransientTargetCandidate
{
    id<MTLTexture>            old_texture { nil };
    id<MTLTexture>            new_texture { nil };
    MTLTextureDescriptor*     desc { nil };
    std::vector<std::string>  keys;
    std::string               canonical_key;
    TransientTargetSpan       span;
    NSUInteger                offset { 0 };
    NSUInteger                size { 0 };
    NSUInteger                align { 1 };
    uint64_t                  standalone_bytes { 0 };
};

struct TransientHeapPlan
{
    id<MTLHeap>                       heap { nil };
    id<MTLFence>                      fence { nil };
    std::vector<TransientTargetCandidate> placed;
    std::unordered_set<const void*>   aliased_textures;
};

/// Packs eligible transient targets onto a placement `MTLHeap` by non-overlapping frame spans
/// and returns a synchronized plan (with an `MTLFence` whenever any two textures share heap bytes).
TransientHeapPlan BuildTransientHeapPlan(id<MTLDevice>                        device,
                                         std::vector<TransientTargetCandidate> candidates);

} // namespace wallpaper::metal
