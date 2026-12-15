#include "MetalTextureOptimize.hpp"

#include "Runtime/SceneRuntimeContext.hpp"
#include "Scene/Scene.h"
#include "Scene/include/Scene/SceneCamera.h"
#include "Scene/include/Scene/SceneMesh.h"
#include "Scene/include/Scene/SceneNode.h"
#include "Scene/include/Scene/SceneUpdateDemand.hpp"
#include "SpecTexs.hpp"

#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>

#ifdef __APPLE__
#include <Accelerate/Accelerate.h>
#include <CommonCrypto/CommonDigest.h>
#include <sys/mman.h>
#include <unistd.h>
#endif

#include <algorithm>
#include <array>
#include <atomic>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <limits>
#include <new>

namespace wallpaper::metal
{
namespace
{

struct PixelSize {
    uint32_t w { 0 };
    uint32_t h { 0 };
};

struct RescaleScratch {
    ImageDataPtr buf {};
    std::size_t  cap { 0 };
};

struct Extent2DFloat {
    double width { 0.0 };
    double height { 0.0 };
};

bool EnvEnabled(const char* name)
{
    const char* value = std::getenv(name);
    return value == nullptr || std::string_view(value) != "0";
}

bool DisplayCapEnabled()
{
    static const bool enabled = EnvEnabled("WALLPAPER_MACHINE_DISPLAY_CAP_TEXTURES");
    return enabled;
}

bool Trim2DMipmapsEnabled()
{
    static const bool enabled = EnvEnabled("WALLPAPER_MACHINE_TRIM_2D_MIPMAPS");
    return enabled;
}

bool AstcCompressionEnabled()
{
    static const bool enabled = EnvEnabled("WALLPAPER_MACHINE_ASTC_TEXTURES");
    return enabled;
}

ImageDataPtr AllocateRescaledImageBytes(std::size_t bytes)
{
    if (bytes == 0) return {};
#ifdef __APPLE__
    if (bytes >= 256u * 1024u) {
        void* mapped = mmap(nullptr, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (mapped != MAP_FAILED) {
            return ImageDataPtr(static_cast<uint8_t*>(mapped), [bytes](uint8_t* ptr) {
                if (ptr != nullptr) munmap(ptr, bytes);
            });
        }
    }
#endif
    return ImageDataPtr(new (std::nothrow) uint8_t[bytes], [](uint8_t* ptr) { delete[] ptr; });
}

std::size_t Rgba8MipLevelLimit(uint32_t width, uint32_t height)
{
    std::size_t levels = 1;
    for (uint32_t side = std::max(width, height); side > 1; side >>= 1) ++levels;
    return levels;
}

bool HasValidTargetExtent(uint32_t target_w, uint32_t target_h)
{
    return target_w > 0 && target_h > 0;
}

bool HasValidRgba8Base(const Image::Slot& slot)
{
    if (slot.depth > 1 || slot.mipmaps.empty()) return false;
    if (slot.width <= 0 || slot.height <= 0) return false;
    const auto& base = slot.mipmaps[0];
    if (base.data == nullptr || base.width != slot.width) return false;
    if (base.height != slot.height) return false;
    const std::size_t min_bytes = static_cast<std::size_t>(slot.width) * slot.height * 4u;
    return base.size >= static_cast<isize>(min_bytes);
}

#ifdef __APPLE__
vImage_Buffer MakeVImageBuf(void* data, uint32_t w, uint32_t h)
{
    return vImage_Buffer { data, static_cast<vImagePixelCount>(h),
                           static_cast<vImagePixelCount>(w), static_cast<std::size_t>(w) * 4u };
}

bool EnsureScaleTempBuffer(const vImage_Buffer& src, const vImage_Buffer& dst,
                           RescaleScratch& scratch)
{
    const ssize_t needed = vImageScale_ARGB8888(
        &src, &dst, nullptr, kvImageHighQualityResampling | kvImageGetTempBufferSize);
    if (needed < 0) return false;
    const std::size_t bytes = static_cast<std::size_t>(needed);
    if (bytes <= scratch.cap) return true;
    scratch.buf = AllocateRescaledImageBytes(bytes);
    if (! scratch.buf) return false;
    scratch.cap = bytes;
    return true;
}

bool ScaleRgba8Level(const ImageData& src, PixelSize dst_size, ImageData& dst,
                     RescaleScratch& scratch)
{
    const std::size_t dst_bytes = static_cast<std::size_t>(dst_size.w) * dst_size.h * 4u;
    ImageDataPtr      dst_data  = AllocateRescaledImageBytes(dst_bytes);
    if (! dst_data) return false;
    vImage_Buffer src_buf = MakeVImageBuf(src.data.get(), static_cast<uint32_t>(src.width),
                                          static_cast<uint32_t>(src.height));
    vImage_Buffer dst_buf = MakeVImageBuf(dst_data.get(), dst_size.w, dst_size.h);
    if (! EnsureScaleTempBuffer(src_buf, dst_buf, scratch)) return false;
    if (vImageScale_ARGB8888(&src_buf, &dst_buf, scratch.buf.get(),
                             kvImageHighQualityResampling) != kvImageNoError) {
        return false;
    }
    dst.width  = static_cast<i32>(dst_size.w);
    dst.height = static_cast<i32>(dst_size.h);
    dst.depth  = 1;
    dst.size   = static_cast<isize>(dst_bytes);
    dst.data   = std::move(dst_data);
    return true;
}

struct AstcMmapConsumerBuf {
    uint8_t*    data { nullptr };
    std::size_t capacity { 0 };
    std::size_t size { 0 };
    bool        overflow { false };
};

size_t AstcConsumerPutBytes(void* info, const void* buffer, size_t count)
{
    auto* buf = static_cast<AstcMmapConsumerBuf*>(info);
    if (buf == nullptr || buf->overflow) return 0;
    if (count > buf->capacity - buf->size) {
        buf->overflow = true;
        return 0;
    }
    if (count > 0) {
        std::memcpy(buf->data + buf->size, buffer, count);
        buf->size += count;
    }
    return count;
}

bool VerticalFlipRgba8(const ImageData& src, ImageDataPtr& out)
{
    const std::size_t w         = static_cast<std::size_t>(src.width);
    const std::size_t h         = static_cast<std::size_t>(src.height);
    const std::size_t src_bytes = w * h * 4u;
    if (src.size < static_cast<isize>(src_bytes)) return false;
    out = AllocateRescaledImageBytes(src_bytes);
    if (! out) return false;
    vImage_Buffer src_vbuf = MakeVImageBuf(src.data.get(), static_cast<uint32_t>(w),
                                           static_cast<uint32_t>(h));
    vImage_Buffer dst_vbuf = MakeVImageBuf(out.get(), static_cast<uint32_t>(w),
                                           static_cast<uint32_t>(h));
    return vImageVerticalReflect_ARGB8888(&src_vbuf, &dst_vbuf, kvImageNoFlags) == kvImageNoError;
}

CGImageRef MakeRgba8CGImage(const uint8_t* pixels, std::size_t w, std::size_t h)
{
    CGDataProviderRef provider = CGDataProviderCreateWithData(nullptr, pixels, w * h * 4u, nullptr);
    CGColorSpaceRef   cs       = CGColorSpaceCreateDeviceRGB();
    CGImageRef        img      = nil;
    if (provider != nullptr && cs != nullptr) {
        const CGBitmapInfo info =
            kCGBitmapByteOrderDefault | static_cast<uint32_t>(kCGImageAlphaLast);
        img = CGImageCreate(w, h, 8, 32, w * 4u, cs, info, provider, nullptr, false,
                            kCGRenderingIntentDefault);
    }
    if (cs != nullptr) CGColorSpaceRelease(cs);
    if (provider != nullptr) CGDataProviderRelease(provider);
    return img;
}

bool WriteCGImageAsAstc(CGImageRef cgImg, AstcMmapConsumerBuf& cbuf)
{
    CGDataConsumerCallbacks callbacks {};
    callbacks.putBytes            = AstcConsumerPutBytes;
    CGDataConsumerRef    consumer = CGDataConsumerCreate(&cbuf, &callbacks);
    CGImageDestinationRef dest    = consumer != nullptr
        ? CGImageDestinationCreateWithDataConsumer(consumer, CFSTR("org.khronos.astc"), 1, nil)
        : nullptr;
    bool ok = false;
    if (dest != nullptr) {
        NSDictionary* opts = @{
            (__bridge NSString*)kCGImagePropertyASTCBlockSize : @(0x44),
            (__bridge NSString*)kCGImageDestinationLossyCompressionQuality : @(0.75),
        };
        CGImageDestinationAddImage(dest, cgImg, (__bridge CFDictionaryRef)opts);
        ok = CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    if (consumer != nullptr) CFRelease(consumer);
    return ok;
}

bool EncodeFlippedBufferToAstc(const uint8_t* pixels, PixelSize size, AstcMmapConsumerBuf& cbuf)
{
    bool encoded_ok = false;
    @autoreleasepool {
        CGImageRef cgImg = MakeRgba8CGImage(pixels, size.w, size.h);
        if (cgImg != nullptr) {
            encoded_ok = WriteCGImageAsAstc(cgImg, cbuf);
            CFRelease(cgImg);
        }
    }
    return encoded_ok;
}

bool ValidAstcHeader(const uint8_t* hdr)
{
    if (hdr[0] != 0x13 || hdr[1] != 0xAB) return false;
    if (hdr[2] != 0xA1 || hdr[3] != 0x5C) return false;
    if (hdr[4] != 4 || hdr[5] != 4) return false;
    return hdr[6] == 1;
}

bool HasValidSrcLevel(const ImageData& level)
{
    if (level.width <= 0 || level.height <= 0) return false;
    return level.depth <= 1 && level.data != nullptr;
}

bool CopyAstcPayload(const AstcMmapConsumerBuf& cbuf, std::size_t payload_bytes, ImageData& dst)
{
    if (cbuf.overflow || cbuf.size != 16u + payload_bytes) return false;
    if (! ValidAstcHeader(cbuf.data)) return false;
    ImageDataPtr payload = AllocateRescaledImageBytes(payload_bytes);
    if (! payload) return false;
    std::memcpy(payload.get(), cbuf.data + 16u, payload_bytes);
    dst.data = std::move(payload);
    dst.size = static_cast<isize>(payload_bytes);
    return true;
}

bool EncodeLevelToAstc4x4(const ImageData& src_level, ImageData& dst_level)
{
    if (! HasValidSrcLevel(src_level)) return false;
    ImageDataPtr flipped;
    if (! VerticalFlipRgba8(src_level, flipped)) return false;

    const PixelSize   sz            { static_cast<uint32_t>(src_level.width),
                                      static_cast<uint32_t>(src_level.height) };
    const std::size_t payload_bytes = ((sz.w + 3u) / 4u) * ((sz.h + 3u) / 4u) * 16u;
    ImageDataPtr      consumer_mem  = AllocateRescaledImageBytes(16u + payload_bytes + 4096u);
    if (! consumer_mem) return false;

    AstcMmapConsumerBuf cbuf { consumer_mem.get(), 16u + payload_bytes + 4096u, 0, false };
    const bool          ok = EncodeFlippedBufferToAstc(flipped.get(), sz, cbuf);
    flipped.reset();
    if (! ok || ! CopyAstcPayload(cbuf, payload_bytes, dst_level)) return false;
    dst_level.width  = src_level.width;
    dst_level.height = src_level.height;
    dst_level.depth  = 1;
    return true;
}

void UpdateSha256Bytes(CC_SHA256_CTX& ctx, const uint8_t* ptr, std::size_t remaining)
{
    while (remaining > 0) {
        const CC_LONG chunk = static_cast<CC_LONG>(std::min<std::size_t>(remaining, 16u << 20));
        CC_SHA256_Update(&ctx, ptr, chunk);
        ptr += chunk;
        remaining -= chunk;
    }
}

void FeedSlotMipsToSha256(CC_SHA256_CTX& ctx, const Image::Slot& slot)
{
    for (const auto& lvl : slot.mipmaps) {
        const uint32_t lmeta[3] = {
            static_cast<uint32_t>(lvl.width),
            static_cast<uint32_t>(lvl.height),
            static_cast<uint32_t>(std::max<isize>(0, lvl.size)),
        };
        CC_SHA256_Update(&ctx, lmeta, sizeof(lmeta));
        if (lvl.data != nullptr && lvl.size > 0) {
            UpdateSha256Bytes(ctx, lvl.data.get(), static_cast<std::size_t>(lvl.size));
        }
    }
}

std::string HexDigestPrefix(const unsigned char* digest)
{
    static constexpr char kHex[] = "0123456789abcdef";
    std::string hex;
    hex.reserve(32);
    for (int i = 0; i < 16; ++i) {
        hex.push_back(kHex[(digest[i] >> 4) & 0xf]);
        hex.push_back(kHex[digest[i] & 0xf]);
    }
    return hex;
}

bool ReadAstcHeader(std::ifstream& in, const Image::Slot& slot, uint32_t& mip_count)
{
    char     magic[4] {};
    uint32_t hdr[3] {};
    if (! in.read(magic, 4) || std::memcmp(magic, "WMA4", 4) != 0) return false;
    if (! in.read(reinterpret_cast<char*>(hdr), sizeof(hdr))) return false;
    if (hdr[0] != static_cast<uint32_t>(slot.width)) return false;
    if (hdr[1] != static_cast<uint32_t>(slot.height)) return false;
    if (hdr[2] != static_cast<uint32_t>(slot.mipmaps.size())) return false;
    mip_count = hdr[2];
    return true;
}

bool ReadAstcLevel(std::ifstream& in, const ImageData& orig, ImageData& out_level)
{
    uint32_t lhdr[3] {};
    if (! in.read(reinterpret_cast<char*>(lhdr), sizeof(lhdr))) return false;
    if (lhdr[0] != static_cast<uint32_t>(orig.width)) return false;
    if (lhdr[1] != static_cast<uint32_t>(orig.height)) return false;
    const std::size_t expected_len =
        ((static_cast<std::size_t>(lhdr[0]) + 3u) / 4u) *
        ((static_cast<std::size_t>(lhdr[1]) + 3u) / 4u) * 16u;
    if (lhdr[2] != expected_len) return false;
    ImageDataPtr buf = AllocateRescaledImageBytes(expected_len);
    if (! buf) return false;
    if (! in.read(reinterpret_cast<char*>(buf.get()), static_cast<std::streamsize>(expected_len))) {
        return false;
    }
    out_level.width  = orig.width;
    out_level.height = orig.height;
    out_level.depth  = 1;
    out_level.size   = static_cast<isize>(expected_len);
    out_level.data   = std::move(buf);
    return true;
}

bool TryReadAstcDiskCache(const std::filesystem::path& path, const Image::Slot& src_slot,
                          std::vector<ImageData>& out_mipmaps)
{
    if (path.empty()) return false;
    std::ifstream in(path, std::ios::binary);
    if (! in.is_open()) return false;
    uint32_t mip_count = 0;
    if (! ReadAstcHeader(in, src_slot, mip_count)) return false;
    std::vector<ImageData> loaded(mip_count);
    for (std::size_t l = 0; l < mip_count; ++l) {
        if (! ReadAstcLevel(in, src_slot.mipmaps[l], loaded[l])) return false;
    }
    out_mipmaps = std::move(loaded);
    return true;
}

bool WriteAstcTempFile(const std::filesystem::path& tmp, const Image::Slot& astc_slot)
{
    std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
    if (! out.is_open()) return false;
    const uint32_t hdr[3] = {
        static_cast<uint32_t>(astc_slot.width),
        static_cast<uint32_t>(astc_slot.height),
        static_cast<uint32_t>(astc_slot.mipmaps.size()),
    };
    out.write("WMA4", 4);
    out.write(reinterpret_cast<const char*>(hdr), sizeof(hdr));
    for (const auto& lvl : astc_slot.mipmaps) {
        const uint32_t lhdr[3] = {
            static_cast<uint32_t>(lvl.width),
            static_cast<uint32_t>(lvl.height),
            static_cast<uint32_t>(lvl.size),
        };
        out.write(reinterpret_cast<const char*>(lhdr), sizeof(lhdr));
        out.write(reinterpret_cast<const char*>(lvl.data.get()),
                  static_cast<std::streamsize>(lvl.size));
    }
    return out.good();
}

void WriteAstcDiskCache(const std::filesystem::path& path, const Image::Slot& astc_slot)
{
    if (path.empty()) return;
    std::error_code ec;
    std::filesystem::create_directories(path.parent_path(), ec);
    if (ec) return;
    const auto tmp =
        path.parent_path() / (path.filename().string() + ".tmp." + std::to_string(getpid()));
    if (! WriteAstcTempFile(tmp, astc_slot)) {
        std::filesystem::remove(tmp, ec);
        return;
    }
    std::filesystem::rename(tmp, path, ec);
    if (ec) std::filesystem::remove(tmp, ec);
}

bool EncodeAllMipsToAstc(const std::vector<ImageData>& src, std::vector<ImageData>& dst)
{
    dst.resize(src.size());
    for (std::size_t l = 0; l < src.size(); ++l) {
        if (! EncodeLevelToAstc4x4(src[l], dst[l])) return false;
    }
    return true;
}

bool CompressRgba8SlotToAstc4x4(Image::Slot& slot, std::string_view cache_root)
{
    if (! HasValidRgba8Base(slot)) return false;
    const auto             cache_path = AstcDiskCachePath(slot, cache_root);
    std::vector<ImageData> encoded;
    if (TryReadAstcDiskCache(cache_path, slot, encoded)) {
        slot.mipmaps = std::move(encoded);
        return true;
    }
    if (! EncodeAllMipsToAstc(slot.mipmaps, encoded)) return false;
    slot.mipmaps = std::move(encoded);
    WriteAstcDiskCache(cache_path, slot);
    return true;
}
#endif

void AccumulateVertexBounds(const SceneVertexArray& va, std::size_t lane,
                            std::array<double, 4>& bounds)
{
    for (std::size_t v = 0; v < va.VertexCount(); ++v) {
        const float* pt = va.Data() + v * va.OneSize() + lane;
        bounds[0]       = std::min(bounds[0], static_cast<double>(pt[0]));
        bounds[1]       = std::max(bounds[1], static_cast<double>(pt[0]));
        bounds[2]       = std::min(bounds[2], static_cast<double>(pt[1]));
        bounds[3]       = std::max(bounds[3], static_cast<double>(pt[1]));
    }
}

const SceneMesh::Submesh* GetStaticSubmesh(SceneNode& node, uint32_t submesh_index)
{
    const auto* mesh = node.Mesh();
    if (mesh == nullptr || submesh_index >= mesh->Submeshes().size()) return nullptr;
    return mesh->GeometryFor(mesh->Submeshes()[submesh_index]);
}

bool CollectSubmeshPositionBounds(const SceneMesh::Submesh& submesh, std::array<double, 4>& pos)
{
    bool found_pos = false;
    for (std::size_t i = 0; i < submesh.VertexCount(); ++i) {
        const auto& va      = submesh.GetVertexArray(i);
        const auto  offsets = va.GetAttrOffsetMap();
        const auto  it      = offsets.find(std::string(WE_IN_POSITION));
        if (it == offsets.end() || va.VertexCount() == 0) continue;
        AccumulateVertexBounds(va, it->second.offset / sizeof(float), pos);
        found_pos = true;
    }
    return found_pos;
}

std::optional<Extent2DFloat> MeasureStaticGeometryExtent(SceneNode& node,
                                                         uint32_t submesh_index)
{
    const auto* submesh = GetStaticSubmesh(node, submesh_index);
    if (submesh == nullptr || submesh->VertexCount() == 0) return std::nullopt;
    std::array<double, 4> pos {
        std::numeric_limits<double>::max(),
        std::numeric_limits<double>::lowest(),
        std::numeric_limits<double>::max(),
        std::numeric_limits<double>::lowest(),
    };
    if (! CollectSubmeshPositionBounds(*submesh, pos)) return std::nullopt;
    if (pos[1] <= pos[0] || pos[3] <= pos[2]) return std::nullopt;
    return Extent2DFloat { pos[1] - pos[0], pos[3] - pos[2] };
}

std::pair<double, double> NodeCumulativeScale(const SceneNode* node)
{
    double sx = 1.0;
    double sy = 1.0;
    for (const SceneNode* n = node; n != nullptr; n = n->Parent()) {
        sx *= std::abs(static_cast<double>(n->Scale().x()));
        sy *= std::abs(static_cast<double>(n->Scale().y()));
        if (n->IgnoresParentTransform()) break;
    }
    return { sx, sy };
}

std::optional<Extent2DFloat> LookupNamedOrthoCamera(const Scene& scene, const std::string& cam_name,
                                                    bool& is_perspective)
{
    is_perspective = false;
    if (cam_name.empty()) return std::nullopt;
    const auto cam_it = scene.cameras.find(cam_name);
    if (cam_it == scene.cameras.end() || cam_it->second == nullptr) return std::nullopt;
    if (cam_it->second->IsPerspective()) {
        is_perspective = true;
        return std::nullopt;
    }
    const double w = cam_it->second->VisibleWidth();
    const double h = cam_it->second->VisibleHeight();
    if (w <= 0.0 || h <= 0.0) return std::nullopt;
    return Extent2DFloat { w, h };
}

std::optional<Extent2DFloat> ResolveOrthoCameraExtent(const Scene& scene,
                                                      const ScenePassDescription& desc)
{
    const std::string& cam_name =
        ! desc.camera_override.empty() ? desc.camera_override : desc.node->Camera();
    bool is_perspective = false;
    if (const auto cam = LookupNamedOrthoCamera(scene, cam_name, is_perspective); cam.has_value()) {
        return cam;
    }
    if (is_perspective) return std::nullopt;
    const double ow = static_cast<double>(scene.ortho[0]);
    const double oh = static_cast<double>(scene.ortho[1]);
    if (ow <= 0.0 || oh <= 0.0) return std::nullopt;
    return Extent2DFloat { ow, oh };
}

bool PassSupportsMipTrimming(const ScenePassDescription& desc)
{
    if (desc.reflection_pass || desc.node == nullptr) return false;
    if (desc.node->Mesh() == nullptr || desc.node->Mesh()->Dynamic()) return false;
    return desc.node->PlanarReflectionKind() != SceneNode::ReflectionKind::Model;
}

std::optional<double> PassProjectedTexelRatio(const StaticImagePrepContext& ctx,
                                              const Image::Slot& slot,
                                              const ScenePassDescription& desc)
{
    if (! PassSupportsMipTrimming(desc)) return std::nullopt;
    const auto cam  = ResolveOrthoCameraExtent(ctx.scene, desc);
    const auto geom = MeasureStaticGeometryExtent(*desc.node, desc.submesh_index);
    if (! cam || ! geom) return std::nullopt;
    const auto [sx, sy] = NodeCumulativeScale(desc.node);
    const double proj_w = geom->width * sx * (static_cast<double>(ctx.output_width) / cam->width);
    const double proj_h = geom->height * sy * (static_cast<double>(ctx.output_height) / cam->height);
    const double ratio  = std::min(proj_w / slot.width, proj_h / slot.height);
    if (! std::isfinite(ratio) || ratio <= 0.0) return std::nullopt;
    return ratio;
}

std::size_t MipCountForProjectedRatio(double min_ratio, std::size_t current_levels)
{
    if (min_ratio >= 0.85) return 1u;
    if (min_ratio >= 0.45) return std::min<std::size_t>(current_levels, 2u);
    if (min_ratio >= 0.22) return std::min<std::size_t>(current_levels, 3u);
    return current_levels;
}

bool PassSamplesKey(const ScenePassDescription& desc, std::string_view key)
{
    if (desc.kind != MetalPassKind::CustomShader) return false;
    return std::find(desc.texture_keys.begin(), desc.texture_keys.end(), key) !=
           desc.texture_keys.end();
}

bool AstcEnvironmentAllows(const StaticImagePrepContext& ctx)
{
    if (! AstcCompressionEnabled()) return false;
    if (ctx.device == nil || ! [ctx.device supportsFamily:MTLGPUFamilyApple2]) return false;
    if (ctx.scene.resolution != SceneResolution::Display || ctx.scene.display_sized) return false;
    return ctx.output_width >= 1024 && ctx.output_height >= 640;
}

bool AstcFormatAndSizeAllows(const StaticImagePrepContext& ctx, const Image::Slot& slot,
                             MTLPixelFormat format)
{
    if (format != MTLPixelFormatRGBA8Unorm && format != MTLPixelFormatRGBA8Unorm_sRGB) {
        return false;
    }
    if (slot.width < 256 || slot.height < 256) return false;
    const int64_t area = static_cast<int64_t>(slot.width) * static_cast<int64_t>(slot.height);
    return area >= 512LL * 512LL && IsAstcCandidateKey(ctx.key);
}

bool MipTrimmingApplies(const StaticImagePrepContext& ctx, const Image::Slot& slot)
{
    if (! Trim2DMipmapsEnabled() || slot.mipmaps.size() <= 1) return false;
    if (ctx.scene.resolution != SceneResolution::Display || ctx.scene.display_sized) return false;
    if (ctx.output_width < 1024 || ctx.output_height < 640) return false;
    return slot.width > 0 && slot.height > 0;
}

bool AuthoredSizeExceedsCapThreshold(int32_t base_w, int32_t base_h)
{
    if (std::max(base_w, base_h) < 1024) return false;
    return static_cast<int64_t>(base_w) * static_cast<int64_t>(base_h) >= 1024LL * 512LL;
}

bool IsStaticRgba8Image(const StaticImagePrepContext& ctx, const Image::Slot& slot)
{
    if (ctx.is_sprite || ctx.image.header.isVideo) return false;
    return ctx.image.header.format == TextureFormat::RGBA8 && slot.depth <= 1;
}

void TryDisplayRescaleSlot(const StaticImagePrepContext& ctx, Image::Slot& slot,
                           StaticImagePrepResult& result);

bool HasPositiveMapExtent(const ImageHeader& hdr)
{
    return hdr.mapWidth > 0 && hdr.mapHeight > 0;
}

bool HasPositiveHeaderExtent(const ImageHeader& hdr)
{
    return hdr.width > 0 && hdr.height > 0;
}

PixelSize AuthoredExtent(const Image& image, const Image::Slot& slot)
{
    const auto& hdr = image.header;
    if (! hdr.mipmap_larger && HasPositiveMapExtent(hdr)) {
        return PixelSize { static_cast<uint32_t>(hdr.mapWidth),
                           static_cast<uint32_t>(hdr.mapHeight) };
    }
    const int32_t w = hdr.width > 0 ? hdr.width : slot.width;
    const int32_t h = hdr.height > 0 ? hdr.height : slot.height;
    return PixelSize { static_cast<uint32_t>(w), static_cast<uint32_t>(h) };
}

PixelSize ClampTargetToSlot(PixelSize target, const Image::Slot& slot)
{
    const uint32_t sw = static_cast<uint32_t>(slot.width);
    const uint32_t sh = static_cast<uint32_t>(slot.height);
    return PixelSize { std::min(target.w, sw), std::min(target.h, sh) };
}

bool SlotShrinksForTarget(const Image::Slot& slot, PixelSize target)
{
    if (target.w < static_cast<uint32_t>(slot.width)) return true;
    return target.h < static_cast<uint32_t>(slot.height);
}

bool HasPaddedMapExtent(const ImageHeader& hdr)
{
    if (! hdr.mipmap_larger || ! HasPositiveHeaderExtent(hdr)) return false;
    return HasPositiveMapExtent(hdr);
}

uint32_t ScaleAxis(int32_t map_dim, uint32_t new_dim, int32_t full_dim)
{
    const double scaled = static_cast<double>(map_dim) *
                          (static_cast<double>(new_dim) / static_cast<double>(full_dim));
    return static_cast<uint32_t>(std::max<long>(1, std::lround(scaled)));
}

RescaledTextureExtent ComputeRescaledExtent(const ImageHeader& header, PixelSize new_size)
{
    if (! HasPaddedMapExtent(header)) {
        return RescaledTextureExtent { new_size.w, new_size.h, new_size.w, new_size.h };
    }
    return RescaledTextureExtent {
        new_size.w,
        new_size.h,
        ScaleAxis(header.mapWidth, new_size.w, header.width),
        ScaleAxis(header.mapHeight, new_size.h, header.height),
    };
}

void TryDisplayRescaleSlot(const StaticImagePrepContext& ctx, Image::Slot& slot,
                           StaticImagePrepResult& result)
{
    if (! DisplayCapEnabled()) return;
    const auto target = ComputeDisplayRescaleTarget(ctx.image, slot, ctx.display_cover_scale);
    if (! target) return;
    if (! RescaleRgba8SlotTo(slot, target->first, target->second, slot.mipmaps.size())) return;
    result.rescaled_extent = ComputeRescaledExtent(ctx.image.header, { target->first, target->second });
}

void TryAstcCompressSlot(const StaticImagePrepContext& ctx, Image::Slot& slot,
                         StaticImagePrepResult& result)
{
    if (! AstcEnvironmentAllows(ctx) || ! AstcFormatAndSizeAllows(ctx, slot, result.format)) {
        return;
    }
#ifdef __APPLE__
    if (! CompressRgba8SlotToAstc4x4(slot, ctx.cache_root)) return;
    result.format = (result.format == MTLPixelFormatRGBA8Unorm_sRGB)
                        ? MTLPixelFormatASTC_4x4_sRGB
                        : MTLPixelFormatASTC_4x4_LDR;
    result.bytes_per_pixel = 0;
    result.block_bytes     = 16;
#else
    (void)ctx;
    (void)slot;
    (void)result;
#endif
}

} // namespace

bool IsAstcCandidateKey(std::string_view key)
{
    std::string lower;
    lower.reserve(key.size());
    for (unsigned char ch : key) lower.push_back(static_cast<char>(std::tolower(ch)));
    static constexpr std::array<std::string_view, 14> kExcluded {
        "normal", "flow", "lut",      "mask",  "noise",    "height", "rough",
        "metal",  "bump", "depth",    "specular", "light", "emissive", "lookup",
    };
    for (const auto token : kExcluded) {
        if (lower.find(token) != std::string::npos) return false;
    }
    return true;
}

std::filesystem::path AstcDiskCachePath(const Image::Slot& slot, std::string_view cache_root)
{
#ifdef __APPLE__
    if (cache_root.empty() || slot.mipmaps.empty()) return {};
    if (slot.mipmaps[0].data == nullptr) return {};
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    const char tag[] = "WMA4v1";
    CC_SHA256_Update(&ctx, tag, sizeof(tag) - 1);
    const uint32_t meta[3] = {
        static_cast<uint32_t>(slot.width),
        static_cast<uint32_t>(slot.height),
        static_cast<uint32_t>(slot.mipmaps.size()),
    };
    CC_SHA256_Update(&ctx, meta, sizeof(meta));
    FeedSlotMipsToSha256(ctx, slot);
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    return std::filesystem::path(cache_root) / "astc4x4-v1" / (HexDigestPrefix(digest) + ".astcbin");
#else
    (void)slot;
    (void)cache_root;
    return {};
#endif
}

bool RescaleRgba8SlotTo(Image::Slot& slot, uint32_t target_w, uint32_t target_h,
                        std::size_t target_levels)
{
#ifdef __APPLE__
    if (! HasValidTargetExtent(target_w, target_h) || ! HasValidRgba8Base(slot)) return false;
    const std::size_t      levels =
        target_levels > 1 ? std::min(target_levels, Rgba8MipLevelLimit(target_w, target_h)) : 1u;
    std::vector<ImageData> new_mipmaps(levels);
    RescaleScratch         scratch {};
    if (! ScaleRgba8Level(slot.mipmaps[0], { target_w, target_h }, new_mipmaps[0], scratch)) {
        return false;
    }
    for (std::size_t level = 1; level < levels; ++level) {
        const auto&     prev = new_mipmaps[level - 1];
        const PixelSize next { std::max<uint32_t>(1u, static_cast<uint32_t>(prev.width) >> 1),
                               std::max<uint32_t>(1u, static_cast<uint32_t>(prev.height) >> 1) };
        if (! ScaleRgba8Level(prev, next, new_mipmaps[level], scratch)) return false;
    }
    slot.width   = static_cast<i32>(target_w);
    slot.height  = static_cast<i32>(target_h);
    slot.mipmaps = std::move(new_mipmaps);
    return true;
#else
    (void)slot;
    (void)target_w;
    (void)target_h;
    (void)target_levels;
    return false;
#endif
}

PixelSize ScaledExtent(PixelSize base, double scale)
{
    const long rw = std::lround(static_cast<double>(base.w) * scale);
    const long rh = std::lround(static_cast<double>(base.h) * scale);
    return PixelSize { static_cast<uint32_t>(std::max<long>(1, rw)),
                       static_cast<uint32_t>(std::max<long>(1, rh)) };
}

bool ValidRescaleInput(const Image::Slot& slot, double tex_scale)
{
    if (tex_scale >= 0.99 || slot.depth > 1) return false;
    return slot.width > 0 && slot.height > 0;
}

std::optional<std::pair<uint32_t, uint32_t>> ComputeDisplayRescaleTarget(const Image&       image,
                                                                         const Image::Slot& slot,
                                                                         double             tex_scale)
{
    if (! ValidRescaleInput(slot, tex_scale)) return std::nullopt;
    const PixelSize base = AuthoredExtent(image, slot);
    if (! AuthoredSizeExceedsCapThreshold(static_cast<int32_t>(base.w),
                                          static_cast<int32_t>(base.h))) {
        return std::nullopt;
    }
    const PixelSize target = ClampTargetToSlot(ScaledExtent(base, tex_scale), slot);
    if (! SlotShrinksForTarget(slot, target)) return std::nullopt;
    return std::pair<uint32_t, uint32_t> { target.w, target.h };
}

bool HasDynamicTransformDemand(const Scene& scene)
{
    if (scene.runtime == nullptr) return false;
    if (scene.runtime->sceneScriptCount() > 0) return true;
    constexpr uint32_t kDynamicMask =
        static_cast<uint32_t>(SceneDemandReason::Script) |
        static_cast<uint32_t>(SceneDemandReason::Animation) |
        static_cast<uint32_t>(SceneDemandReason::NodeBinding) |
        static_cast<uint32_t>(SceneDemandReason::UnknownInput);
    return (scene.runtime->DescribeTimeAdvancingWork() & kDynamicMask) != 0;
}

std::size_t ComputeDesiredMipLevels(const StaticImagePrepContext& ctx, const Image::Slot& slot)
{
    const std::size_t current_levels = slot.mipmaps.size();
    if (! MipTrimmingApplies(ctx, slot) || HasDynamicTransformDemand(ctx.scene)) {
        return current_levels;
    }
    bool   found_any = false;
    double min_ratio = std::numeric_limits<double>::infinity();
    for (const auto& desc : ctx.descriptions) {
        if (! PassSamplesKey(desc, ctx.key)) continue;
        const auto ratio = PassProjectedTexelRatio(ctx, slot, desc);
        if (! ratio.has_value()) return current_levels;
        min_ratio = std::min(min_ratio, *ratio);
        found_any = true;
    }
    return found_any ? MipCountForProjectedRatio(min_ratio, current_levels) : current_levels;
}

Image::Slot BorrowImageSlot(const Image::Slot& src)
{
    Image::Slot copy;
    copy.width  = src.width;
    copy.height = src.height;
    copy.depth  = src.depth;
    copy.mipmaps.reserve(src.mipmaps.size());
    for (const auto& mip : src.mipmaps) {
        ImageData copied;
        copied.width  = mip.width;
        copied.height = mip.height;
        copied.depth  = mip.depth;
        copied.size   = mip.size;
        copied.data   = ImageDataPtr(mip.data.get(), [](uint8_t*) {});
        copy.mipmaps.push_back(std::move(copied));
    }
    return copy;
}

void PrepareStaticImageSlot(const StaticImagePrepContext& ctx, Image::Slot& slot,
                            StaticImagePrepResult& result)
{
    if (! IsStaticRgba8Image(ctx, slot)) return;
    TryDisplayRescaleSlot(ctx, slot, result);
    const std::size_t desired_levels = ComputeDesiredMipLevels(ctx, slot);
    if (desired_levels < slot.mipmaps.size()) slot.mipmaps.resize(desired_levels);
    TryAstcCompressSlot(ctx, slot, result);
}

} // namespace wallpaper::metal
