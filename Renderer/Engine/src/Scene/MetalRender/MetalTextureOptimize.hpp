#pragma once

#import <Metal/Metal.h>

#include "Image.hpp"
#include "MetalRender/ScenePassDescription.hpp"

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace wallpaper
{
class Scene;
}

namespace wallpaper::metal
{

struct StaticImagePrepContext
{
    const Scene&                             scene;
    const std::string&                       key;
    const std::vector<ScenePassDescription>& descriptions;
    id<MTLDevice>                            device { nil };
    const Image&                             image;
    uint32_t                                 output_width { 0 };
    uint32_t                                 output_height { 0 };
    bool                                     is_sprite { false };
    std::string_view                         cache_root;
    bool                                     compress { false };
};

struct StaticImagePrepResult
{
    MTLPixelFormat format { MTLPixelFormatRGBA8Unorm };
    uint32_t       bytes_per_pixel { 4 };
    uint32_t       block_bytes { 0 };
};

bool EffectiveSceneTextureCompressionEnabled();
bool Trim2DMipmapsEnabled();

bool IsAstcCandidateKey(std::string_view key);
bool MayChangeCompression(std::string_view key, id<MTLTexture> texture);

std::filesystem::path AstcDiskCachePath(const Image::Slot& slot, std::string_view cache_root);

std::size_t ComputeDesiredMipLevels(const StaticImagePrepContext& ctx, const Image::Slot& slot);

Image::Slot BorrowImageSlot(const Image::Slot& src);

bool TryEncodeAstcSlot(id<MTLDevice> device, const Image::Slot& src,
                       MTLPixelFormat base_format, std::string_view cache_root,
                       Image::Slot& out_slot, StaticImagePrepResult& out_res);

void PrepareStaticImageSlot(const StaticImagePrepContext& ctx, Image::Slot& slot,
                            StaticImagePrepResult& result);

} // namespace wallpaper::metal
