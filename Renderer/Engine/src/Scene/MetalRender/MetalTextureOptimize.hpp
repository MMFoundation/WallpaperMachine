#pragma once

#import <Metal/Metal.h>

#include "Image.hpp"
#include "MetalRender/ScenePassDescription.hpp"

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace wallpaper
{
class Scene;
}

namespace wallpaper::metal
{

struct StaticImagePrepContext
{
    const Scene&                      scene;
    const std::string&                key;
    const std::vector<ScenePassDescription>& descriptions;
    id<MTLDevice>                     device { nil };
    const Image&                      image;
    double                            display_cover_scale { 1.0 };
    uint32_t                          output_width { 0 };
    uint32_t                          output_height { 0 };
    bool                              is_sprite { false };
    std::string_view                  cache_root;
};

struct RescaledTextureExtent
{
    uint32_t tex_w { 0 };
    uint32_t tex_h { 0 };
    uint32_t map_w { 0 };
    uint32_t map_h { 0 };
};

struct StaticImagePrepResult
{
    MTLPixelFormat                     format { MTLPixelFormatRGBA8Unorm };
    uint32_t                           bytes_per_pixel { 4 };
    uint32_t                           block_bytes { 0 };
    std::optional<RescaledTextureExtent> rescaled_extent;
};

bool IsAstcCandidateKey(std::string_view key);

std::filesystem::path AstcDiskCachePath(const Image::Slot& slot, std::string_view cache_root);

bool RescaleRgba8SlotTo(Image::Slot& slot, uint32_t target_w, uint32_t target_h,
                        std::size_t target_levels);

std::optional<std::pair<uint32_t, uint32_t>> ComputeDisplayRescaleTarget(const Image&       image,
                                                                         const Image::Slot& slot,
                                                                         double             tex_scale);

std::size_t ComputeDesiredMipLevels(const StaticImagePrepContext& ctx, const Image::Slot& slot);

Image::Slot BorrowImageSlot(const Image::Slot& src);

void PrepareStaticImageSlot(const StaticImagePrepContext& ctx, Image::Slot& slot,
                            StaticImagePrepResult& result);

} // namespace wallpaper::metal
