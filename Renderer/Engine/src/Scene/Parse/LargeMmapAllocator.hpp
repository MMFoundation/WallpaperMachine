#pragma once

#include <cstddef>
#include <cstdint>
#include <memory>

namespace wallpaper
{

struct LargeMmapBytesDeleter
{
    std::size_t mapped_size { 0 };
    void        operator()(uint8_t* ptr) const noexcept;
};

using LargeMmapBytes = std::unique_ptr<uint8_t[], LargeMmapBytesDeleter>;

LargeMmapBytes MakeLargeMmapBytes(std::size_t size);

void* LargeMmapMalloc(std::size_t size);
void* LargeMmapRealloc(void* ptr, std::size_t new_size);
void* LargeMmapReallocSized(void* ptr, std::size_t old_size, std::size_t new_size);
void  LargeMmapFree(void* ptr);

#if defined(WESCENE_USE_LARGE_MMAP_STB) && defined(__APPLE__)
#define STBI_MALLOC(sz)                  wallpaper::LargeMmapMalloc(sz)
#define STBI_REALLOC(p, newsz)           wallpaper::LargeMmapRealloc(p, newsz)
#define STBI_REALLOC_SIZED(p, oldsz, sz) wallpaper::LargeMmapReallocSized(p, oldsz, sz)
#define STBI_FREE(p)                     wallpaper::LargeMmapFree(p)
#endif

} // namespace wallpaper
