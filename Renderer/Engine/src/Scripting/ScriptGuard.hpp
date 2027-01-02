#pragma once

#include "Scripting/ScriptEngine.hpp"
#include "Scripting/ScriptValueInput.hpp"
#include <string>
#include <string_view>
#include <unordered_map>

namespace wallpaper
{
inline bool FirstScriptTick(const ScriptHostContext& host) {
    return host.runtime_seconds <= host.frame_time;
}

// The state of one program. A successful entry resets interrupts. The next
// timeout then starts a new streak, even if the last one began at startup.
struct ScriptGuard {
    int         interrupts { 0 };
    int         consecutive_errors { 0 };
    bool        disabled { false };
    bool        interrupted_startup { false };
    std::string name;
    std::string program_id;

    bool ReachedUpdateErrorLimit(const ScriptLimits& limits) {
        interrupted_startup = false;
        return ++consecutive_errors >= limits.max_consecutive_errors;
    }

    bool ReachedInterruptLimit(std::string_view entry, const ScriptHostContext& host, const ScriptLimits& limits) {
        const bool startup = interrupts == 0 ? FirstScriptTick(host) : interrupted_startup;
        interrupted_startup = startup && entry == "update";
        return ++interrupts >= limits.max_consecutive_interrupts;
    }
};

struct RegisteredProgram {
    ScriptGuard* guard { nullptr };
    JSValue*     prog { nullptr };
};
using ScriptPrograms = std::unordered_map<std::string, RegisteredProgram>;

// Preparing vertices can exhaust the first tick before the model reaches
// the loader. Only that program can finish the batch on a consecutive retry.
inline bool StartupModelBatch(const ScriptHostContext& host, const ScriptPrograms& programs,
                              JSContext* ctx, JSValueConst owner) {
    if (FirstScriptTick(host)) return true;
    std::string id;
    if (!ReadJsText(ctx, owner, id)) return false;
    const auto program = programs.find(id);
    if (program == programs.end()) return false;
    const auto* guard = program->second.guard;
    return guard && guard->interrupts > 0 && guard->interrupted_startup;
}
} // namespace wallpaper
