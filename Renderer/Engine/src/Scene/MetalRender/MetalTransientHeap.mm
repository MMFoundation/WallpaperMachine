#include "MetalTransientHeap.hpp"

#include <algorithm>

namespace wallpaper::metal
{
namespace
{

struct PlacedInterval
{
    std::size_t first { 0 };
    std::size_t last { 0 };
    NSUInteger  offset { 0 };
    NSUInteger  size { 0 };
};

struct ByteRange
{
    NSUInteger start { 0 };
    NSUInteger end { 0 };
};

NSUInteger AlignUp(NSUInteger value, NSUInteger alignment)
{
    const NSUInteger rem = value % alignment;
    return rem == 0 ? value : value + (alignment - rem);
}

bool SpansOverlap(const PlacedInterval& a, const TransientTargetSpan& b)
{
    return a.last >= b.first && b.last >= a.first;
}

bool BytesOverlap(const TransientTargetCandidate& a, const TransientTargetCandidate& b)
{
    const NSUInteger a_end = a.offset + a.size;
    const NSUInteger b_end = b.offset + b.size;
    return a.offset < b_end && b.offset < a_end;
}

bool LessCandidate(const TransientTargetCandidate& a, const TransientTargetCandidate& b)
{
    if (a.size != b.size) return a.size > b.size;
    if (a.span.first != b.span.first) return a.span.first < b.span.first;
    return a.canonical_key < b.canonical_key;
}

bool LessRange(const ByteRange& a, const ByteRange& b)
{
    return a.start != b.start ? a.start < b.start : a.end < b.end;
}

void CollectConflicts(const std::vector<PlacedInterval>& placed, const TransientTargetSpan& span,
                      std::vector<ByteRange>& conflicts)
{
    conflicts.clear();
    for (const auto& interval : placed) {
        if (SpansOverlap(interval, span)) {
            conflicts.push_back({ interval.offset, interval.offset + interval.size });
        }
    }
    std::sort(conflicts.begin(), conflicts.end(), LessRange);
}

NSUInteger FindFreeOffset(const std::vector<ByteRange>& conflicts, NSUInteger size, NSUInteger align)
{
    NSUInteger offset = 0;
    for (const auto& range : conflicts) {
        offset = AlignUp(offset, align);
        if (offset + size <= range.start) return offset;
        offset = std::max(offset, range.end);
    }
    return AlignUp(offset, align);
}

bool PlaceAllCandidates(std::vector<TransientTargetCandidate>& candidates, NSUInteger& heap_size)
{
    std::sort(candidates.begin(), candidates.end(), LessCandidate);
    std::vector<PlacedInterval> placed;
    std::vector<ByteRange>      conflicts;
    placed.reserve(candidates.size());
    heap_size                 = 0;
    uint64_t total_standalone = 0;
    for (auto& candidate : candidates) {
        total_standalone += candidate.standalone_bytes;
        CollectConflicts(placed, candidate.span, conflicts);
        candidate.offset = FindFreeOffset(conflicts, candidate.size, candidate.align);
        heap_size        = std::max(heap_size, candidate.offset + candidate.size);
        placed.push_back({ candidate.span.first, candidate.span.last, candidate.offset, candidate.size });
    }
    return heap_size > 0 && heap_size < total_standalone;
}

id<MTLHeap> CreatePlacementHeap(id<MTLDevice> device, NSUInteger heap_size)
{
    MTLHeapDescriptor* heap_desc = [MTLHeapDescriptor new];
    heap_desc.type               = MTLHeapTypePlacement;
    heap_desc.storageMode        = MTLStorageModePrivate;
    heap_desc.cpuCacheMode       = MTLCPUCacheModeDefaultCache;
    heap_desc.hazardTrackingMode = MTLHazardTrackingModeTracked;
    heap_desc.size               = heap_size;
    id<MTLHeap> heap             = [device newHeapWithDescriptor:heap_desc];
    if (heap != nil) heap.label = @"scene transient targets";
    return heap;
}

bool AllocateTexturesFromHeap(id<MTLHeap> heap, std::vector<TransientTargetCandidate>& candidates)
{
    for (auto& candidate : candidates) {
        candidate.new_texture = [heap newTextureWithDescriptor:candidate.desc offset:candidate.offset];
        if (candidate.new_texture == nil) return false;
        candidate.new_texture.label = candidate.old_texture.label;
    }
    return true;
}

bool HasOverlappingPeer(const std::vector<TransientTargetCandidate>& candidates, std::size_t index)
{
    for (std::size_t j = 0; j < candidates.size(); ++j) {
        if (j != index && BytesOverlap(candidates[index], candidates[j])) return true;
    }
    return false;
}

void RecordAliasedTextures(const std::vector<TransientTargetCandidate>& candidates,
                           std::unordered_set<const void*>&             aliased)
{
    for (std::size_t i = 0; i < candidates.size(); ++i) {
        if (HasOverlappingPeer(candidates, i)) {
            aliased.insert((__bridge const void*)candidates[i].new_texture);
        }
    }
}

} // namespace

TransientHeapPlan BuildTransientHeapPlan(id<MTLDevice>                         device,
                                         std::vector<TransientTargetCandidate> candidates)
{
    TransientHeapPlan plan;
    if (device == nil || candidates.size() < 2) return plan;
    NSUInteger heap_size = 0;
    if (! PlaceAllCandidates(candidates, heap_size)) return plan;
    id<MTLHeap> heap = CreatePlacementHeap(device, heap_size);
    if (heap == nil || ! AllocateTexturesFromHeap(heap, candidates)) return plan;
    RecordAliasedTextures(candidates, plan.aliased_textures);
    if (! plan.aliased_textures.empty()) {
        plan.fence = [device newFence];
        if (plan.fence == nil) return TransientHeapPlan {};
    }
    plan.heap   = heap;
    plan.placed = std::move(candidates);
    return plan;
}

} // namespace wallpaper::metal
