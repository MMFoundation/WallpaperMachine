#include "LargeMmapAllocator.hpp"

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <new>
#include <unordered_map>

#ifdef __APPLE__
#include <malloc/malloc.h>
#include <sys/mman.h>
#endif

namespace wallpaper
{
namespace
{

constexpr std::size_t kThreshold = 256u * 1024u;

#ifdef __APPLE__

struct Table {
    std::mutex                             mutex;
    std::unordered_map<void*, std::size_t> blocks;
    std::atomic<std::size_t>               count { 0 };
};

Table& GetTable()
{
    static Table table;
    return table;
}

std::size_t LookupMappedSize(void* ptr)
{
    auto& t = GetTable();
    if (t.count.load(std::memory_order_relaxed) == 0) return 0;
    const std::lock_guard lock { t.mutex };
    const auto            it = t.blocks.find(ptr);
    return it != t.blocks.end() ? it->second : 0;
}

std::size_t TakeMappedBlock(void* ptr)
{
    auto& t = GetTable();
    if (t.count.load(std::memory_order_relaxed) == 0) return 0;
    const std::lock_guard lock { t.mutex };
    const auto            it = t.blocks.find(ptr);
    if (it == t.blocks.end()) return 0;
    const std::size_t mapped_size = it->second;
    t.blocks.erase(it);
    t.count.fetch_sub(1, std::memory_order_relaxed);
    return mapped_size;
}

bool RegisterMappedBlock(void* mapped, std::size_t size)
{
    auto& t = GetTable();
    try {
        const std::lock_guard lock { t.mutex };
        t.blocks.emplace(mapped, size);
        t.count.fetch_add(1, std::memory_order_relaxed);
        return true;
    } catch (...) {
        return false;
    }
}

void* AllocMappedBlock(std::size_t size)
{
    void* mapped = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (mapped == MAP_FAILED) return nullptr;
    if (RegisterMappedBlock(mapped, size)) return mapped;
    munmap(mapped, size);
    return nullptr;
}

void* CopyIntoNewBlock(void* ptr, std::size_t old_bytes, std::size_t new_size)
{
    void* dst = LargeMmapMalloc(new_size);
    if (dst == nullptr) return nullptr;
    const std::size_t copy_bytes = std::min(old_bytes, new_size);
    if (copy_bytes > 0) std::memcpy(dst, ptr, copy_bytes);
    LargeMmapFree(ptr);
    return dst;
}

void* ReallocUnified(void* ptr, std::size_t old_bytes, bool know_old_bytes, std::size_t new_size)
{
    if (ptr == nullptr) return LargeMmapMalloc(new_size);
    if (new_size == 0) {
        LargeMmapFree(ptr);
        return nullptr;
    }
    const std::size_t mapped_size = LookupMappedSize(ptr);
    if (mapped_size == 0 && new_size < kThreshold) return std::realloc(ptr, new_size);
    const std::size_t src_bytes = mapped_size > 0   ? mapped_size
                                  : know_old_bytes ? old_bytes
                                                   : malloc_size(ptr);
    return CopyIntoNewBlock(ptr, src_bytes, new_size);
}
#endif

} // namespace

void LargeMmapBytesDeleter::operator()(uint8_t* ptr) const noexcept
{
    if (ptr == nullptr) return;
#ifdef __APPLE__
    if (mapped_size > 0) {
        munmap(ptr, mapped_size);
        return;
    }
#endif
    delete[] ptr;
}

LargeMmapBytes MakeLargeMmapBytes(std::size_t size)
{
#ifdef __APPLE__
    if (size >= kThreshold) {
        void* raw = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (raw != MAP_FAILED) {
            return LargeMmapBytes(static_cast<uint8_t*>(raw), LargeMmapBytesDeleter { size });
        }
    }
#endif
    return LargeMmapBytes(new (std::nothrow) uint8_t[size], LargeMmapBytesDeleter { 0 });
}

void* LargeMmapMalloc(std::size_t size)
{
#ifdef __APPLE__
    if (size >= kThreshold) {
        if (void* mapped = AllocMappedBlock(size)) return mapped;
    }
#endif
    return std::malloc(size);
}

void LargeMmapFree(void* ptr)
{
    if (ptr == nullptr) return;
#ifdef __APPLE__
    const std::size_t mapped_size = TakeMappedBlock(ptr);
    if (mapped_size > 0) {
        munmap(ptr, mapped_size);
        return;
    }
#endif
    std::free(ptr);
}

void* LargeMmapRealloc(void* ptr, std::size_t new_size)
{
#ifdef __APPLE__
    return ReallocUnified(ptr, 0, false, new_size);
#else
    return std::realloc(ptr, new_size);
#endif
}

void* LargeMmapReallocSized(void* ptr, std::size_t old_size, std::size_t new_size)
{
#ifdef __APPLE__
    return ReallocUnified(ptr, old_size, true, new_size);
#else
    (void)old_size;
    return std::realloc(ptr, new_size);
#endif
}

} // namespace wallpaper
