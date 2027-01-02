#pragma once
#include "SceneTexture.h"
#include "Core/Literals.hpp"
#include <array>

namespace wallpaper
{

struct SceneRenderTarget {
    struct Bind {
        enum class SizePolicy { Effect, NativeFramebuffer };
        bool        enable { false };
        std::string name {};
        bool        screen { false };
        double      scale { 1.0 };
        /// Authored effect buffers round to at least four pixels. Native
        /// framebuffer reductions truncate to at least two (WE 0x1400D2C60).
        SizePolicy  size_policy { SizePolicy::Effect };
    };

    i32           width;
    i32           height;
    /// The size this target has at render scale 1.0, i.e. the size the scene
    /// author's composition implies. Zero until the first size resolve, which
    /// latches whatever the parser produced; from then on the physical
    /// `width`/`height` above are derived from these by the internal render
    /// scale, so repeated scale changes never compound rounding.
    i32           authored_width { 0 };
    i32           authored_height { 0 };
    bool          use_authored_resolution { false };
    bool          allowReuse { false };
    /// A unique effect buffer owns the pixels its writer leaves untouched.
    /// Keeping those pixels alone does not require another frame.
    bool          preserveUnwrittenPixels { false };
    bool          forceClear { false };
    bool          withDepth { false };
    bool          has_mipmap { false };
    uint          mipmap_level { 1 };
    TextureSample sample { TextureWrap::CLAMP_TO_EDGE,
                           TextureWrap::CLAMP_TO_EDGE,
                           TextureFilter::LINEAR,
                           TextureFilter::LINEAR };
    Bind          bind {};
    uint32_t      sample_count { 1 };
    /// Authored color intermediates may exceed one; masks/media keep RGBA8.
    TextureFormat format { TextureFormat::RGBA8 };
    /// An early reader uses the previous frame, so feedback can advance
    /// even when all other inputs stand still.
    bool          carriesPreviousFrame { false };
    /// Kept at the size the scene gave it whatever the internal render scale is (the shadow
    /// atlas: its tiles are laid out in texels of the shadows quality).
    bool          unscaled { false };
    /// What the target is cleared to whenever it is made: an effect buffer's `clear` colour
    /// (`sub_1401EA500`); transparent black otherwise.
    std::array<float, 4> initial_clear { 0.0f, 0.0f, 0.0f, 0.0f };

    bool keepsPixels() const { return carriesPreviousFrame || preserveUnwrittenPixels; }

    bool NeedsSwapBack(bool reads_before_write) const {
        return preserveUnwrittenPixels || reads_before_write;
    }

    /// A scratch image borrows the target's format and size. Its first
    /// operation writes the whole image and it has no history of its own.
    SceneRenderTarget ScratchCopy() const {
        auto copy = *this;
        copy.allowReuse              = true;
        copy.carriesPreviousFrame    = false;
        copy.preserveUnwrittenPixels = false;
        return copy;
    }

    /// Both the authored order and the sorted draw order start a reusable
    /// composite fresh, even if an earlier reader needed its previous frame.
    enum class FirstLoad { Discard, Clear, Preserve };
    static FirstLoad FirstDraw(const SceneRenderTarget* target, bool output, bool clear_scene) {
        if (output) return clear_scene ? FirstLoad::Clear : FirstLoad::Preserve;
        if (! target) return FirstLoad::Discard;
        if (target->allowReuse || target->forceClear) return FirstLoad::Clear;
        return target->preserveUnwrittenPixels ? FirstLoad::Preserve : FirstLoad::Discard;
    }
};
} // namespace wallpaper
