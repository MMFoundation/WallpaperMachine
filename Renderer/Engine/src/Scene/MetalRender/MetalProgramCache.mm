#include "MetalProgramCache.hpp"

#include "MetalRender/MetalRender.hpp"
#include "MetalRender/SceneMetalProgram.hpp"
#include "MetalRender/ScenePassDescription.hpp"
#include "Shader/RustShaderIdentity.hpp"
#include "Utils/Logging.h"

#include <CommonCrypto/CommonDigest.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <unistd.h>

namespace wallpaper::metal
{
namespace
{

/// Compiled Metal libraries and pipeline states, shared for as long as the
/// process runs.
///
/// Scoped by device, because a `MTLLibrary` and a `MTLRenderPipelineState`
/// belong to the device that created them and are not portable to another. Held
/// across scene loads and across surfaces on purpose: the expensive part of
/// preparing a wallpaper is the Metal compiler, and the second surface showing
/// the same wallpaper -- or the same wallpaper loaded again after a display
/// change -- must not pay for it twice.
///
/// Bounded: past the cap nothing new is remembered and the caller still gets a
/// correctly built object, so a long session cannot grow this without limit.
/// Nothing is evicted, because evicting one entry of a scene that is still
/// drawing would simply make it compile again on the next graph build.
class MetalProgramCache : public std::enable_shared_from_this<MetalProgramCache>
{
public:
    static constexpr std::size_t kMaxLibraries        = 256;
    static constexpr std::size_t kMaxPipelines        = 512;
    static constexpr std::size_t kMaxValidatedSources = 4096;

    static MetalProgramCache& shared()
    {
        static const auto cache = std::shared_ptr<MetalProgramCache>(new MetalProgramCache);
        return *cache;
    }

#ifdef WESCENE_BUILD_TESTS
    static std::weak_ptr<void> queueIsolatedWrite(std::string_view root)
    {
        auto cache = std::shared_ptr<MetalProgramCache>(new MetalProgramCache);
        if (!cache->buildArchivedPipeline(root, 1)) return {};
        // Let collection hand the last reference to the deferred writer.
        dispatch_sync(cache->m_archive_queue, ^{});
        return cache;
    }

    /// Drops the open archives without changing where they live, so the next
    /// pipeline reads the published file exactly as a new launch would.
    void reopenArchives()
    {
        waitForArchiveWrites();
        const std::lock_guard lock { m_mutex };
        forgetArchivesLocked();
    }

    /// Lets every write already scheduled run, keeping the open archives.
    void finishArchiveWrites() { waitForArchiveWrites(); }

    [[nodiscard]] MetalRender::ArchiveResidency archiveResidency() const
    {
        const std::lock_guard lock { m_mutex };
        MetalRender::ArchiveResidency residency;
        residency.stores              = m_archives.size();
        residency.generation_records  = m_archive_write_generations.size();
        return residency;
    }

    [[nodiscard]] MetalRender::ArchiveStoreState archiveStore(std::string_view root) const
    {
        MetalRender::ArchiveStoreState state;
        const std::lock_guard lock { m_mutex };
        for (const auto& [archive_id, entry] : m_archives) {
            if (archive_id.second != root || ! entry.attempted) continue;
            state.open        = true;
            state.descriptors = entry.descriptors.size();
            state.identity    = entry.identity;
            state.writes      = entry.writes;
            state.collector   = (__bridge const void*)entry.collector;
        }
        return state;
    }

    /// While suspended nothing queued on the archive queue runs.
    void suspendArchiveQueue(bool suspended)
    {
        if (suspended == m_archive_queue_suspended) return;
        m_archive_queue_suspended = suspended;
        if (suspended) {
            dispatch_suspend(m_archive_queue);
        } else {
            dispatch_resume(m_archive_queue);
        }
    }

    bool buildArchivedPipeline(std::string_view archive_root, uint32_t variant)
    {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (device == nil) return false;
        static const char kSource[] =
            "#include <metal_stdlib>\nusing namespace metal;\n"
            "vertex float4 archive_vertex(uint i [[vertex_id]]) {\n"
            "  float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };\n"
            "  return float4(p[i], 0.0, 1.0);\n}\n"
            "fragment half4 archive_fragment() { return half4(1.0h); }\n";
        std::vector<SceneMetalStage> stages(2);
        stages[0].kind        = SceneMetalStageKind::Vertex;
        stages[0].source      = kSource;
        stages[0].entry_point = "archive_vertex";
        stages[1].kind        = SceneMetalStageKind::Fragment;
        stages[1].source      = kSource;
        stages[1].entry_point = "archive_fragment";
        MetalPipelineKey key;
        key.program_id   = 0xA4C41FEull + variant;
        key.color_format = MetalPixelFormat::BGRA8Unorm;
        std::string error;
        return pipelineFor(device, { key, stages, nil, archive_root }, &error) != nil;
    }
#endif

    [[nodiscard]] MetalPipelineArchiveStatus archiveStatus() const
    {
        const std::lock_guard lock { m_mutex };
        MetalPipelineArchiveStatus status;
        for (const auto& [archive_id, entry] : m_archives) {
            (void)archive_id;
            if (entry.loaded != nil) status.available = true;
        }
        status.collected = m_archive_collected.load(std::memory_order_relaxed);
        status.published = m_archive_published.load(std::memory_order_relaxed);
        return status;
    }

    /// How many times a Metal shader source has actually been handed to the
    /// compiler. Diagnostic: nothing schedules on it, and it is the only way a
    /// test can tell a cache hit from a second compile that produced an
    /// identical result.
    [[nodiscard]] uint64_t compileCount() const
    {
        return m_compiles.load(std::memory_order_relaxed);
    }

    /// Releases cached `MTLLibrary` objects after a scene's graph finishes compiling.
    /// Already-built `MTLRenderPipelineState` objects remain cached in `pipelines`.
    void purgeCompiledLibraries(id<MTLDevice> device)
    {
        if (device == nil) return;
        const std::lock_guard lock { m_mutex };
        if (auto found = m_devices.find(device.registryID); found != m_devices.end()) {
            found->second.libraries.clear();
        }
    }

    id<MTLLibrary> libraryFor(id<MTLDevice> device, const SceneMetalStage& stage,
                              std::string* error)
    {
        if (device == nil) return nil;
        const uint64_t         registry = device.registryID;
        const LibrarySourceKey key      = LibrarySourceKeyFor(stage.source);
        {
            const std::lock_guard lock { m_mutex };
            auto& entry = m_devices[registry];
            if (auto found = entry.libraries.find(key); found != entry.libraries.end()) {
                return found->second;
            }
        }

        // Outside the lock: this is the Metal shader compiler, and holding a
        // process-wide lock across it would make one surface's compile block
        // every other surface's.
        auto library = compileLibrary(device, stage, error);
        if (library == nil) return nil;

        const std::lock_guard lock { m_mutex };
        auto& entry = m_devices[registry];
        // Another thread may have compiled the same source meanwhile. Keeping
        // the one already published keeps the mapping single-valued.
        if (auto found = entry.libraries.find(key); found != entry.libraries.end()) {
            return found->second;
        }
        if (entry.libraries.size() < kMaxLibraries) entry.libraries.emplace(key, library);
        if (entry.validated_sources.size() < kMaxValidatedSources) {
            entry.validated_sources.insert(key);
        }
        return library;
    }

    id<MTLLibrary> compileLibrary(id<MTLDevice> device, const SceneMetalStage& stage,
                                  std::string* error)
    {
        NSError*  compile_error = nil;
        NSString* source        = [[NSString alloc] initWithBytes:stage.source.data()
                                                    length:stage.source.size()
                                                  encoding:NSUTF8StringEncoding];
        MTLCompileOptions* options = [MTLCompileOptions new];
        m_compiles.fetch_add(1, std::memory_order_relaxed);
        id<MTLLibrary>     library = [device newLibraryWithSource:source
                                                     options:options
                                                       error:&compile_error];
        if (library == nil) {
            if (error != nullptr) {
                *error = std::string("a shader could not be compiled by Metal: ") +
                         (compile_error != nil ? compile_error.localizedDescription.UTF8String
                                               : "unknown error");
            }
            return nil;
        }

        return library;
    }

    bool validateStage(id<MTLDevice> device, const SceneMetalStage& stage, std::string* error)
    {
        if (device == nil) return false;
        const LibrarySourceKey key = LibrarySourceKeyFor(stage.source);
        {
            const std::lock_guard lock { m_mutex };
            const auto found = m_devices.find(device.registryID);
            if (found != m_devices.end()) {
                if (found->second.validated_sources.contains(key) ||
                    found->second.libraries.contains(key)) {
                    return true;
                }
            }
        }
        return libraryFor(device, stage, error) != nil;
    }

    /// `archive_root` is the asking renderer's own regenerable cache directory,
    /// not a process-wide setting. Two displays showing different wallpapers
    /// have different ones, and each files its pipelines under its own scene;
    /// the library and pipeline caches above stay shared by device, because a
    /// compiled program is the same program whichever wallpaper wanted it.
    id<MTLRenderPipelineState> pipelineFor(id<MTLDevice> device, const MetalPipelineRequest& request,
                                           std::string* error)
    {
        const auto& key = request.key;
        if (device == nil) return nil;
        const uint64_t registry = device.registryID;
        {
            const std::lock_guard lock { m_mutex };
            auto& entry = m_devices[registry];
            if (auto found = entry.pipelines.find(key); found != entry.pipelines.end()) {
                return found->second;
            }
        }

        auto* descriptor = pipelineDescriptor(device, request, error);
        if (descriptor == nil) return nil;
        auto state = buildPipeline(device, descriptor, request.archive_root, error);
        if (state == nil) return nil;
        collectIntoArchive(device, request.archive_root, key, descriptor);

        const std::lock_guard lock { m_mutex };
        auto& entry = m_devices[registry];
        if (auto found = entry.pipelines.find(key); found != entry.pipelines.end()) {
            return found->second;
        }
        if (entry.pipelines.size() < kMaxPipelines) entry.pipelines.emplace(key, state);
        return state;
    }

    id<MTLFunction> entryPoint(id<MTLDevice> device, const SceneMetalStage& stage, std::string* error)
    {
        id<MTLLibrary> library = libraryFor(device, stage, error);
        if (library == nil) return nil;
        NSString* name = [NSString stringWithUTF8String:stage.entry_point.c_str()];
        id<MTLFunction> function = [library newFunctionWithName:name];
        if (function == nil && error != nullptr) {
            *error = "a translated shader has no entry point named " + stage.entry_point;
        }
        return function;
    }

    MTLRenderPipelineDescriptor* pipelineDescriptor(id<MTLDevice> device,
                                                     const MetalPipelineRequest& request,
                                                     std::string* error)
    {
        id<MTLFunction> vertex_function   = nil;
        id<MTLFunction> fragment_function = nil;
        for (const auto& stage : request.stages) {
            id<MTLFunction> function = entryPoint(device, stage, error);
            if (function == nil) return nil;
            if (stage.kind == SceneMetalStageKind::Vertex) {
                vertex_function = function;
            } else {
                fragment_function = function;
            }
        }
        if (vertex_function == nil || fragment_function == nil) {
            if (error != nullptr) *error = "a translated shader is missing a stage";
            return nil;
        }

        return describePipeline(request, vertex_function, fragment_function);
    }

    static MTLRenderPipelineDescriptor* describePipeline(const MetalPipelineRequest& request,
                                                           id<MTLFunction> vertex_function,
                                                           id<MTLFunction> fragment_function)
    {
        const auto& key = request.key;
        MTLRenderPipelineDescriptor* descriptor = [MTLRenderPipelineDescriptor new];
        descriptor.vertexFunction               = vertex_function;
        descriptor.fragmentFunction             = fragment_function;
        descriptor.vertexDescriptor             = request.vertex_descriptor;
        descriptor.rasterSampleCount            = key.sample_count;
        descriptor.alphaToCoverageEnabled       = key.blend.alpha_to_coverage;
        if (key.depth_format != MetalPixelFormat::Invalid) {
            descriptor.depthAttachmentPixelFormat =
                static_cast<MTLPixelFormat>(key.depth_format);
        }

        MTLRenderPipelineColorAttachmentDescriptor* attachment = descriptor.colorAttachments[0];
        attachment.pixelFormat = static_cast<MTLPixelFormat>(key.color_format);
        attachment.writeMask   = key.write_alpha ? MTLColorWriteMaskAll
                                                 : (MTLColorWriteMaskRed | MTLColorWriteMaskGreen |
                                                  MTLColorWriteMaskBlue);
        attachment.blendingEnabled = key.blend.blending_enabled;
        if (key.blend.blending_enabled) {
            attachment.rgbBlendOperation =
                static_cast<MTLBlendOperation>(key.blend.rgb_operation);
            attachment.alphaBlendOperation =
                static_cast<MTLBlendOperation>(key.blend.alpha_operation);
            attachment.sourceRGBBlendFactor =
                static_cast<MTLBlendFactor>(key.blend.source_rgb);
            attachment.destinationRGBBlendFactor =
                static_cast<MTLBlendFactor>(key.blend.destination_rgb);
            attachment.sourceAlphaBlendFactor =
                static_cast<MTLBlendFactor>(key.blend.source_alpha);
            attachment.destinationAlphaBlendFactor =
                static_cast<MTLBlendFactor>(key.blend.destination_alpha);
        }

        return descriptor;
    }

    id<MTLRenderPipelineState> buildPipeline(id<MTLDevice> device, MTLRenderPipelineDescriptor* descriptor,
                                            std::string_view archive_root, std::string* error)
    {
        // The archive is offered to Metal, never depended on. Whatever it can
        // supply is reused; anything it cannot is compiled exactly as before,
        // and a wallpaper is never refused a pipeline because a cache missed.
        // That is also why the strict "fail on archive miss" option is not used
        // here: it would turn a cold cache into a wallpaper that does not load.
        if (id<MTLBinaryArchive> archive = loadedArchive(device, archive_root); archive != nil) {
            descriptor.binaryArchives = @[ archive ];
        }

        NSError*                   pipeline_error = nil;
        id<MTLRenderPipelineState> state =
            [device newRenderPipelineStateWithDescriptor:descriptor error:&pipeline_error];
        if (state == nil) {
            if (error != nullptr) {
                *error = std::string("a shader pipeline could not be created: ") +
                         (pipeline_error != nil ? pipeline_error.localizedDescription.UTF8String
                                                : "unknown error");
            }
            return nil;
        }

        return state;
    }

#ifdef WESCENE_BUILD_TESTS
    /// Asks the archive, strictly, for every pipeline this process has built.
    ///
    /// The strict option belongs to a check and not to a wallpaper: it is the
    /// only way to tell "the archive supplied this" from "Metal compiled it
    /// again quickly", and it is exactly the answer a test needs. Returns false
    /// when there is no archive, when nothing has been built, or when any
    /// descriptor is not in the archive.
    bool archiveServesEverySeenPipeline()
    {
        // Let the writes land and forget the open handles, so what answers
        // below is the published file and not this run's in-memory collector.
        reopenArchives();

        struct Seen
        {
            id<MTLDevice>                device;
            std::string                  root;
            MTLRenderPipelineDescriptor* descriptor;
        };
        std::vector<Seen> seen;
        {
            const std::lock_guard lock { m_mutex };
            for (auto& [archive_id, entry] : m_archives) {
                if (entry.device == nil) continue;
                for (const auto& descriptor : entry.descriptors) {
                    seen.push_back(Seen { entry.device, archive_id.second, descriptor });
                }
            }
        }
        if (seen.empty()) return false;

        for (const auto& [device, root, descriptor] : seen) {
            if (!archiveServes(device, root, descriptor)) return false;
        }
        return true;
    }

    bool archiveServes(id<MTLDevice> device, std::string_view root, MTLRenderPipelineDescriptor* descriptor)
    {
        // Opened the way a later launch opens it, from the published file.
        id<MTLBinaryArchive> archive = loadedArchive(device, root);
        if (archive == nil) return false;
        MTLRenderPipelineDescriptor* probe = [descriptor copy];
        probe.binaryArchives               = @[ archive ];
        NSError* miss                      = nil;
        id<MTLRenderPipelineState> state =
            [device newRenderPipelineStateWithDescriptor:probe
                                                 options:MTLPipelineOptionFailOnBinaryArchiveMiss
                                              reflection:nil
                                                   error:&miss];
        return state != nil;
    }
#endif

private:
    struct LibrarySourceKey
    {
        std::array<uint8_t, CC_SHA256_DIGEST_LENGTH> sha256 {};
        std::size_t                                  length { 0 };
        friend bool operator==(const LibrarySourceKey&, const LibrarySourceKey&) = default;
    };
    struct LibrarySourceKeyHash
    {
        std::size_t operator()(const LibrarySourceKey& key) const noexcept
        {
            std::size_t h = key.length;
            std::size_t w0 = 0, w1 = 0;
            std::memcpy(&w0, key.sha256.data(), sizeof(w0));
            std::memcpy(&w1, key.sha256.data() + sizeof(w0), sizeof(w1));
            h ^= w0 + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2);
            h ^= w1 + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2);
            return h;
        }
    };
    static LibrarySourceKey LibrarySourceKeyFor(std::string_view source)
    {
        LibrarySourceKey key;
        key.length = source.size();
        CC_SHA256(source.data(), static_cast<CC_LONG>(source.size()), key.sha256.data());
        return key;
    }

    struct DeviceEntry
    {
        std::unordered_map<LibrarySourceKey, id<MTLLibrary>, LibrarySourceKeyHash> libraries;
        std::unordered_map<MetalPipelineKey, id<MTLRenderPipelineState>, MetalPipelineKeyHash>
            pipelines;
        std::unordered_set<LibrarySourceKey, LibrarySourceKeyHash> validated_sources;
    };

    /// One store, identified by the device it was built for and the directory
    /// it lives in. Keyed by both because a Mac showing two wallpapers has one
    /// device and two caches, and filing either one's pipelines under the
    /// other's directory would lose them on the next wallpaper change.
    using ArchiveId = std::pair<uint64_t, std::string>;
    struct ArchiveIdHash
    {
        std::size_t operator()(const ArchiveId& key) const
        {
            return std::hash<uint64_t> {}(key.first) ^ (std::hash<std::string> {}(key.second) << 1);
        }
    };
    struct ArchiveEntry
    {
        /// Read-only, handed to descriptors. Never mutated after it is created,
        /// so the render thread can attach it while the collector below is
        /// being written on the archive queue.
        id<MTLBinaryArchive>                   loaded { nil };
        /// The one object `addRenderPipelineFunctions` is called on, touched
        /// only from `m_archive_queue`.
        id<MTLBinaryArchive>                   collector { nil };
        NSURL*                                 url { nil };
        id<MTLDevice>                          device { nil };
        bool                                   attempted { false };
        /// Names this opening of the store. A store that is let go and opened again under
        /// the same path is a different store with a different collector, and work captured
        /// for the first must not reach the second. Zero while the store is not open.
        uint64_t                               identity { 0 };
#ifdef WESCENE_BUILD_TESTS
        /// Writes started for this opening of the store.
        uint64_t                               writes { 0 };
#endif
        std::unordered_set<MetalPipelineKey, MetalPipelineKeyHash> keys;
#ifdef WESCENE_BUILD_TESTS
        std::vector<MTLRenderPipelineDescriptor*>                  descriptors;
#endif
    };

    /// Caller holds `m_mutex`. Keeps the number of stores one session holds
    /// open bounded: each carries two archive objects and the descriptors that
    /// went into them, and a user switching wallpapers all afternoon would
    /// otherwise accumulate one per wallpaper.
    ///
    /// The oldest is released, not deleted: its file stays on disk, and the
    /// next pipeline for that wallpaper opens it again. A write still waiting
    /// out its debounce when its store is released is lost, which costs that
    /// wallpaper one recompile on a later launch and nothing else.
    void rememberStoreLocked(const ArchiveId& archive_id)
    {
        // A store opened again after being forgotten is in the order once, at the end.
        std::erase(m_archive_order, archive_id);
        m_archive_order.push_back(archive_id);
        while (m_archive_order.size() > kMaxArchiveStores) {
            const auto oldest = m_archive_order.front();
            m_archive_order.pop_front();
            if (oldest == archive_id) continue;
            m_archives.erase(oldest);
            m_archive_write_generations.erase(oldest);
        }
    }

    /// Caller holds `m_mutex`. The pipelines already built are objects and are
    /// untouched; only the stores they would be filed in are let go.
    void forgetArchivesLocked()
    {
        for (auto& [archive_id, entry] : m_archives) {
            (void)archive_id;
            entry.loaded    = nil;
            entry.collector = nil;
            entry.attempted = false;
            entry.identity  = 0;
            entry.keys.clear();
        }
    }

    MetalProgramCache()
    {
        m_archive_queue = dispatch_queue_create("owe.metal.pipeline-archive",
                                                dispatch_queue_attr_make_with_qos_class(
                                                    DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    }

    /// One file per device and per compiler identity.
    ///
    /// The device's own registry id is not part of it: that number is assigned
    /// at boot and would give a different file every restart, which is the one
    /// thing a cache that exists to survive restarts must not do. What is in it
    /// is what actually decides whether a stored pipeline is usable -- which
    /// GPU, and which shader toolchain produced the source. Metal rejects a
    /// file it cannot use anyway; this only stops two incompatible stores from
    /// fighting over one name.
    static std::string ArchiveFileName(id<MTLDevice> device)
    {
        std::string name = device.name != nil ? device.name.UTF8String : "device";
        for (auto& character : name) {
            if (! std::isalnum(static_cast<unsigned char>(character))) character = '-';
        }
        const auto identity = shader::RustShaderCacheIdentity();
        uint64_t   digest   = 1469598103934665603ull;
        for (const char character : identity) {
            digest ^= static_cast<unsigned char>(character);
            digest *= 1099511628211ull;
        }
        char suffix[17] {};
        std::snprintf(suffix, sizeof(suffix), "%016llx",
                      static_cast<unsigned long long>(digest));
        return "pipelines-" + name + "-" + suffix + ".metallib-archive";
    }

    /// The archive to attach to descriptors, opening or creating it once.
    id<MTLBinaryArchive> loadedArchive(id<MTLDevice> device, std::string_view archive_root)
    {
        if (device == nil || archive_root.empty()) return nil;
        const ArchiveId archive_id { device.registryID, std::string(archive_root) };
        {
            const std::lock_guard lock { m_mutex };
            auto& entry = m_archives[archive_id];
            if (entry.attempted) return entry.loaded;
        }

        const std::string root { archive_root };
        NSString* directory = [NSString stringWithUTF8String:root.c_str()];
        NSURL*    url       = [[NSURL fileURLWithPath:directory isDirectory:YES]
            URLByAppendingPathComponent:[NSString
                                            stringWithUTF8String:ArchiveFileName(device).c_str()]];
        [[NSFileManager defaultManager] createDirectoryAtURL:[url URLByDeletingLastPathComponent]
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:nil];

        // Two objects from the same file on purpose. The one handed to
        // descriptors is never written, so no write can race a pipeline
        // creation; the one written to is loaded from the same file, so
        // serialising it republishes everything previous runs stored instead of
        // replacing the file with only what this run happened to build.
        const auto open = [&url](id<MTLDevice> owner, bool required) -> id<MTLBinaryArchive> {
            MTLBinaryArchiveDescriptor* descriptor = [MTLBinaryArchiveDescriptor new];
            descriptor.url                         = url;
            NSError*             failure           = nil;
            id<MTLBinaryArchive> archive = [owner newBinaryArchiveWithDescriptor:descriptor
                                                                          error:&failure];
            if (archive != nil || ! required) return archive;
            // Missing, from another GPU, or damaged: all the same answer. Start
            // an empty one so this run can still contribute, and let the next
            // launch read what it writes.
            descriptor.url = nil;
            return [owner newBinaryArchiveWithDescriptor:descriptor error:&failure];
        };

        // `loaded` stays nil on a first run: there is no file, so there is
        // nothing to offer a descriptor, and attaching the collector instead
        // would put an object the archive queue mutates in the path of a thread
        // that is drawing.
        id<MTLBinaryArchive> loaded    = open(device, false);
        id<MTLBinaryArchive> collector = open(device, true);

        const std::lock_guard lock { m_mutex };
        auto& entry = m_archives[archive_id];
        // Another thread may have opened the same file meanwhile -- the render
        // thread and the variant queue both create pipelines. Keeping the pair
        // already published keeps one collector authoritative, so an addition
        // dispatched against it is not lost when this one is discarded.
        if (entry.attempted) return entry.loaded;
        entry.attempted = true;
        entry.identity  = ++m_archive_identities;
        rememberStoreLocked(archive_id);
        entry.device    = device;
        entry.url       = url;
        entry.loaded    = loaded;
        entry.collector = collector;
        return entry.loaded;
    }

    /// Remembers a pipeline the archive did not already hold.
    ///
    /// The work happens on a serial queue of its own: adding to an archive
    /// compiles, and writing one touches the disk, neither of which belongs on
    /// a thread that is trying to draw. Each addition schedules one write,
    /// which coalesces with any other pending write -- a wallpaper with twenty
    /// pipelines publishes the file once, not twenty times.
    void collectIntoArchive(id<MTLDevice> device, std::string_view archive_root,
                            const MetalPipelineKey&      key,
                            MTLRenderPipelineDescriptor* descriptor)
    {
        if (device == nil || archive_root.empty()) return;
        ArchiveId            archive_id { device.registryID, std::string(archive_root) };
        id<MTLBinaryArchive> collector = nil;
        uint64_t             identity  = 0;
        {
            const std::lock_guard lock { m_mutex };
            // Looked up, not made: a store that is not open stays closed.
            const auto found = m_archives.find(archive_id);
            if (found == m_archives.end()) return;
            auto& entry = found->second;
            if (entry.collector == nil) return;
            if (entry.keys.size() >= kMaxArchivedPipelines) return;
            if (! entry.keys.insert(key).second) return;
            collector = entry.collector;
            identity  = entry.identity;
        }

        enqueueCollection(std::move(archive_id), identity, collector, descriptor);
    }

    void enqueueCollection(ArchiveId archive_id, uint64_t identity, id<MTLBinaryArchive> collector,
                           MTLRenderPipelineDescriptor* descriptor)
    {
        // Copied, and without the archives it was created against: what is
        // stored is the pipeline, not a reference to the store it came from.
        MTLRenderPipelineDescriptor* stored = [descriptor copy];
        stored.binaryArchives                = nil;
        m_archive_collected.fetch_add(1, std::memory_order_relaxed);
        // The process can drop its cache while either block is queued.
        // Collection hands ownership to the delayed write without blocking exit.
        const auto cache = shared_from_this();
        dispatch_async(m_archive_queue, ^{
            NSError* failure = nil;
            if (! [collector addRenderPipelineFunctionsWithDescriptor:stored error:&failure]) {
                // Remembered by omission: the key stays in `keys`, so this
                // descriptor is not offered again and the same failure is not
                // produced for every frame that rebuilds the graph.
                LOG_INFO("metal pipeline archive did not accept a pipeline: %s",
                         failure != nil ? failure.localizedDescription.UTF8String : "unknown");
                return;
            }
            {
#ifdef WESCENE_BUILD_TESTS
                const std::lock_guard lock { cache->m_mutex };
                // This completion belongs to the store it was captured for. If that
                // store was let go meanwhile (and perhaps opened again under the same
                // path) there is nothing left to tell.
                const auto found = cache->m_archives.find(archive_id);
                if (found == cache->m_archives.end() || found->second.identity != identity) return;
                auto& entry = found->second;
                // Bounded on its own account: `keys` is emptied when the store
                // is reopened, and this must not grow with every reopen.
                if (entry.descriptors.size() < kMaxArchivedPipelines) {
                    entry.descriptors.push_back(stored);
                }
#endif
            }
            cache->scheduleArchiveWrite(archive_id, identity);
        });
    }

    /// Publishes one store's collector, on the archive queue, at most once per
    /// burst of additions to that store.
    ///
    /// The generation is per store, not global: a Mac with two GPUs, or two
    /// wallpapers with their own caches, must not have one store's pending
    /// write cancelled by an addition to another.
    ///
    /// `identity` is the opening of the store the addition was made to. A record
    /// is kept, and a write scheduled, only while that same opening is open.
    void scheduleArchiveWrite(const ArchiveId& requested, uint64_t identity)
    {
        // Copied into a local before the block is built. A block that names a
        // reference parameter captures the reference, not the referent, and
        // this one outlives the caller by two seconds.
        const ArchiveId archive_id = requested;
        uint64_t        generation = 0;
        {
            const std::lock_guard lock { m_mutex };
            const auto found = m_archives.find(archive_id);
            if (found == m_archives.end() || found->second.identity != identity) return;
            generation = ++m_archive_write_generations[archive_id];
        }
        m_archive_writes_pending.fetch_add(1, std::memory_order_relaxed);
        const auto cache = shared_from_this();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(2 * NSEC_PER_SEC)),
                       m_archive_queue,
                       ^{
                           bool current = false;
                           {
                               const std::lock_guard lock { cache->m_mutex };
                               const auto found      = cache->m_archives.find(archive_id);
                               const auto generation_record = cache->m_archive_write_generations.find(archive_id);
                               current = found != cache->m_archives.end() && found->second.identity == identity &&
                                         generation_record != cache->m_archive_write_generations.end() &&
                                         generation_record->second == generation;
                           }
                           if (current) cache->writeArchive(archive_id, identity);
                           cache->m_archive_writes_pending.fetch_sub(1, std::memory_order_relaxed);
                       });
    }

    /// Runs only on `m_archive_queue`.
    void writeArchive(const ArchiveId& archive_id, uint64_t identity)
    {
        id<MTLBinaryArchive> collector = nil;
        NSURL*               url       = nil;
        {
            const std::lock_guard lock { m_mutex };
            auto found = m_archives.find(archive_id);
            // Only the store this write was scheduled for is published by it.
            if (found == m_archives.end() || found->second.identity != identity) return;
#ifdef WESCENE_BUILD_TESTS
            ++found->second.writes;
#endif
            collector = found->second.collector;
            url       = found->second.url;
        }
        if (collector == nil || url == nil) return;

        auto* scratch = serializeArchive(collector);
        if (scratch == nil || !publishArchive(scratch, url)) return;
        m_archive_published.fetch_add(1, std::memory_order_relaxed);
    }

    NSURL* serializeArchive(id<MTLBinaryArchive> collector)
    {
        // Serialised in this process's own temporary folder, never beside the
        // store. Metal writes a scratch file next to the destination and
        // corrupts the heap when that folder is deleted under it (a double free
        // in its error path), and the store lives in a regenerable cache that
        // clearing the cache or removing a wallpaper deletes whenever it likes.
        // Only plain file operations touch the store's folder, and those fail
        // cleanly when it has gone.
        NSFileManager* files   = [NSFileManager defaultManager];
        NSURL*         scratch = [NSURL
            fileURLWithPath:[NSTemporaryDirectory()
                                stringByAppendingPathComponent:
                                    [NSString stringWithFormat:@"owe-pipelines-%d-%llu.metallib-archive",
                                                               getpid(),
                                                               ++m_archive_scratch_serial]]];
        NSError* failure = nil;
        if (! [collector serializeToURL:scratch error:&failure]) {
            LOG_INFO("metal pipeline archive could not be written: %s",
                     failure != nil ? failure.localizedDescription.UTF8String : "unknown");
            [files removeItemAtURL:scratch error:nil];
            return nil;
        }

        return scratch;
    }

    static bool publishArchive(NSURL* scratch, NSURL* url)
    {
        auto* files = [NSFileManager defaultManager];
        // Then beside the real file and moved over it. Another process
        // writing the same store at the same moment replaces it whole rather
        // than interleaving with this one, and a reader never opens a file that
        // is half written.
        NSURL* staged = [NSURL
            fileURLWithPath:[[url path] stringByAppendingFormat:@".tmp%d", getpid()]];
        [files removeItemAtURL:staged error:nil];
        NSError* stage_error = nil;
        if (! [files moveItemAtURL:scratch toURL:staged error:&stage_error]) {
            LOG_INFO("metal pipeline archive could not be published: %s",
                     stage_error != nil ? stage_error.localizedDescription.UTF8String
                                        : "unknown");
            [files removeItemAtURL:scratch error:nil];
            return false;
        }
        NSError* replace_error = nil;
        if (! [files replaceItemAtURL:url
                          withItemAtURL:staged
                         backupItemName:nil
                                options:0
                       resultingItemURL:nil
                                  error:&replace_error]) {
            // `replaceItemAtURL:` needs the destination to exist; the first
            // publication of a new archive is an ordinary move.
            NSError* move_error = nil;
            if (! [files moveItemAtURL:staged toURL:url error:&move_error]) {
                LOG_INFO("metal pipeline archive could not be published: %s",
                         move_error != nil ? move_error.localizedDescription.UTF8String : "unknown");
                [files removeItemAtURL:staged error:nil];
                return false;
            }
        }
        return true;
    }

    /// Lets everything already queued finish. Only a test needs this; the
    /// renderer never waits for the archive.
    void waitForArchiveWrites()
    {
        // Drained first, not polled first. The additions are what schedule the
        // writes, so a pending count read before they have run is a count of
        // nothing and would let this return before any write existed.
        dispatch_sync(m_archive_queue, ^{
        });
        for (int attempt = 0; attempt < 600; ++attempt) {
            if (m_archive_writes_pending.load(std::memory_order_relaxed) == 0) break;
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
        dispatch_sync(m_archive_queue, ^{
        });
    }

    /// A ceiling on what one process contributes. A user who never stops
    /// switching wallpapers must not be able to grow this file without limit;
    /// the ones that do not fit are compiled, which is what happened before any
    /// of this existed.
    static constexpr std::size_t kMaxArchivedPipelines = 256;

    /// How many wallpapers' stores stay open at once. Two displays is the case
    /// this exists for; the rest is headroom for switching between them.
    static constexpr std::size_t kMaxArchiveStores = 8;

    mutable std::mutex                        m_mutex;
    std::unordered_map<uint64_t, DeviceEntry> m_devices;
    std::unordered_map<ArchiveId, ArchiveEntry, ArchiveIdHash> m_archives;
    std::unordered_map<ArchiveId, uint64_t, ArchiveIdHash>     m_archive_write_generations;
    std::deque<ArchiveId>                                      m_archive_order;
    /// Hands out `ArchiveEntry::identity`. Guarded by `m_mutex`.
    uint64_t                                                   m_archive_identities { 0 };
    std::atomic<uint64_t>                     m_compiles { 0 };
    dispatch_queue_t                          m_archive_queue { nullptr };
    std::atomic<uint64_t>                     m_archive_collected { 0 };
    std::atomic<uint64_t>                     m_archive_published { 0 };
    std::atomic<uint64_t>                     m_archive_writes_pending { 0 };
#ifdef WESCENE_BUILD_TESTS
    bool                                      m_archive_queue_suspended { false };
#endif
    /// Names each write's scratch file. Touched only on `m_archive_queue`.
    uint64_t                                  m_archive_scratch_serial { 0 };
};

} // namespace

id<MTLRenderPipelineState> CachedMetalPipeline(
    id<MTLDevice> device, const MetalPipelineRequest& request, std::string* error)
{
    return MetalProgramCache::shared().pipelineFor(device, request, error);
}

bool ValidateMetalStage(id<MTLDevice> device, const SceneMetalStage& stage, std::string* error)
{
    return MetalProgramCache::shared().validateStage(device, stage, error);
}

void PurgeCompiledMetalLibraries(id<MTLDevice> device)
{
    MetalProgramCache::shared().purgeCompiledLibraries(device);
}

MetalPipelineArchiveStatus MetalPipelineArchiveStatusForDiagnostics()
{
    return MetalProgramCache::shared().archiveStatus();
}

#ifdef WESCENE_BUILD_TESTS
uint64_t MetalRender::ProgramCompilesForTests() { return MetalProgramCache::shared().compileCount(); }

bool MetalRender::PipelineArchiveServesEverySeenPipelineForTests()
{
    return MetalProgramCache::shared().archiveServesEverySeenPipeline();
}

void MetalRender::WaitForPipelineArchiveWritesForTests()
{
    MetalProgramCache::shared().finishArchiveWrites();
}

MetalRender::ArchiveResidency MetalRender::PipelineArchiveResidencyForTests()
{
    return MetalProgramCache::shared().archiveResidency();
}

MetalRender::ArchiveStoreState MetalRender::PipelineArchiveStoreForTests(std::string_view archive_root)
{
    return MetalProgramCache::shared().archiveStore(archive_root);
}

void MetalRender::SuspendPipelineArchiveQueueForTests(bool suspended)
{
    MetalProgramCache::shared().suspendArchiveQueue(suspended);
}

bool MetalRender::BuildArchivedPipelineForTests(std::string_view archive_root, uint32_t variant)
{
    return MetalProgramCache::shared().buildArchivedPipeline(archive_root, variant);
}

std::weak_ptr<void> MetalRender::QueueIsolatedArchiveWriteForTests(std::string_view root)
{
    return MetalProgramCache::queueIsolatedWrite(root);
}
#endif

} // namespace wallpaper::metal
