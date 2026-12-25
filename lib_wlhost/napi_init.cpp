#include <napi/native_api.h>

#include <dlfcn.h>
#include <pthread.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

#include <hilog/log.h>

#include <database/pasteboard/oh_pasteboard.h>
#include <database/udmf/udmf.h>
#include <database/udmf/uds.h>
#include <filemanagement/environment/oh_environment.h>

#include "wayland/wayland_server.h"
#include "lcl_bridge.h"
#include "lclfontshim.h"

#undef LOG_TAG
#define LOG_TAG "LCLNapi"

namespace {

std::atomic<bool> g_started{false};
std::atomic<bool> g_pascalRunning{false};
std::atomic<bool> g_pascalDone{false};
std::mutex g_pascalMutex;
std::condition_variable g_pascalCv;
pthread_t g_pascalThread{};
// Native output size in physical pixels.  The LCL client now renders at
// physical resolution; density is only used to convert ArkTS vp coordinates
// to/from the physical Wayland surface.
int g_outputW = 1024;
int g_outputH = 768;
std::string g_runtimeDir;
std::string g_socketPath;
// Base name selected by AppConfig.APP_LIB_NAME on the ArkTS side; written by
// Start() before the Pascal thread is created and read only by that thread.
std::string g_pascalLibName;
// Raw AppConfig.APP_ARGS template from Start()'s optional 9th argument.
// Written before the Pascal thread is created, read only by that thread.
std::string g_pascalAppArgs;

// ── System state / want event queue (ABI v6) ─────────────────────────
static constexpr size_t kSystemEventMaxBytes = 64 * 1024;
static constexpr size_t kSystemQueueMaxEvents = 256;
static constexpr size_t kSystemQueueMaxBytes = 2 * 1024 * 1024;
static constexpr size_t kLaunchStringMaxBytes = 8 * 1024;
static constexpr size_t kLaunchEntitiesMaxBytes = 16 * 1024;
static constexpr size_t kLaunchFlagsMaxChars = 32;
static constexpr size_t kAppArgsMaxBytes = 4 * 1024;
static constexpr size_t kAppArgvMaxCount = 64;
static constexpr size_t kAppArgvMaxTokenBytes = 8 * 1024;
static constexpr size_t kAppArgvMaxTotalBytes = 32 * 1024;
static constexpr size_t kFilePickerMaxJsonBytes = 32 * 1024;
static constexpr size_t kFileIoMaxJsonBytes = 64 * 1024;
static constexpr size_t kFileIoMaxDataBytes = 1024 * 1024;
static constexpr int kFileIoTimeoutMs = 30000;
static constexpr int32_t kHostCmdFilePicker = 4;
static constexpr int32_t kHostCmdFileIo = 5;
static constexpr int32_t kHostCmdDragStart = 6;
static constexpr int32_t kHostCmdDndStage = 7;
static constexpr int kDndStageTimeoutMs = 120000;
static constexpr size_t kDragStartMaxJsonBytes = 2 * 1024 * 1024;
static constexpr size_t kDragSummaryMaxBytes = 16 * 1024;
static constexpr size_t kDragDropMaxJsonBytes = 4 * 1024 * 1024;

struct QueuedEvent {
    std::string kind;   // "snapshot" | "delta" | "want" | "print" | "picker"
    std::string json;   // full UTF-8 envelope
};

// Command sent from the Pascal client thread (or any native thread) to the
// ArkTS host through a dedicated TSFN.  ArkTS registers the callback with
// setHostCommandCallback(); each queued command becomes one JS object:
//   {type, reqId, x, y, offset, length, payload, data?: ArrayBuffer}
struct HostCommand {
    int32_t type = 0;
    int32_t reqId = 0;
    int32_t x = 0;
    int32_t y = 0;
    int32_t windowId = 0;
    int64_t sessionId = 0;
    int64_t offset = 0;
    int64_t length = 0;
    std::string payload;
    std::string extra;
    std::vector<uint8_t> data;
    bool hasData = false;
};

// Cold launch information from setLaunchInfo(); doubles as the macro
// replacement source for %want.<field>% in APP_ARGS.
struct LaunchInfo {
    std::string deviceId;
    std::string bundleName;
    std::string moduleName;
    std::string abilityName;
    std::string uri;
    std::string mimeType;   // JSON field "type"
    std::string action;
    std::string entitiesJson;
    std::string flagsText;
};

std::mutex g_eventMutex;
std::deque<QueuedEvent> g_eventQueue;
size_t g_eventBytes = 0;
WlSystemStateUpdateFn g_clientSystemStateUpdate = nullptr;
typedef void (*WlFilePickerResultFn)(int32_t reqId, const char* json);
typedef void (*WlFileIoResultFn)(int32_t reqId, const char* json,
                                 const uint8_t* data, int32_t dataLen);
// Saved for ABI completeness and logging.  Picker results travel through the
// system event queue (kind="picker"); file I/O results are delivered through
// g_clientFileIoResult synchronously from HostFileIo().
WlFilePickerResultFn g_clientFilePickerResult = nullptr;
WlFileIoResultFn g_clientFileIoResult = nullptr;
// DnD bridge callbacks (v6 reserved slots).  All three are invoked on the
// JS/ArkTS UI thread and only enqueue/copy inside Pascal.
WlDragEventFn g_clientDragEvent = nullptr;
WlDragProcessDropFn g_clientDragProcessDrop = nullptr;
WlDragEndFn g_clientDragEnd = nullptr;
std::mutex g_dndMutex;
std::unordered_map<uint32_t, bool> g_dndBySurface;  // wl_surface id -> enabled
std::atomic<int64_t> g_nextDragSession{1};
std::mutex g_launchMutex;
LaunchInfo g_launchInfo;
napi_threadsafe_function g_windowTsfn = nullptr;
std::mutex g_hostCommandMutex;
napi_threadsafe_function g_hostCommandTsfn = nullptr;
// File I/O request table: HostFileIo() inserts one entry, blocks on
// g_fileIoCv, and NotifyFileIoResult() fills it from the JS thread.
struct FileIoPending {
    bool done = false;
    std::string json;
    std::vector<uint8_t> data;
};
std::mutex g_fileIoMutex;
std::condition_variable g_fileIoCv;
std::unordered_map<int32_t, FileIoPending> g_fileIoMap;
bool g_fileIoShutdown = false;
// Drop-URI staging request table (wlhost_dnd_stage, worker-thread blocking).
struct DndStagePending {
    bool done = false;
    std::string json;
};
std::mutex g_dndStageMutex;
std::condition_variable g_dndStageCv;
std::unordered_map<int32_t, DndStagePending> g_dndStageMap;
bool g_dndStageShutdown = false;
// ArkTS reports the screen geometry of each OHOS window (windowRect plus
// the XComponent content rect).  The Pascal widgetset reads it through
// lcl_bridge_init's get_window_metrics entry; the map is written by the
// UI thread and read by the compositor/Pascal thread.
std::mutex g_windowMetricsMutex;
std::unordered_map<uint32_t, WlWindowMetrics> g_windowMetrics;

// Sandbox directories reported by ArkTS before start().  get_user_dir reads
// this copy, so Pascal never has to know HarmonyOS context property names.
struct SandboxPaths {
    std::string files;
    std::string cache;
    std::string temp;
    std::string resource;
    std::string database;
    std::string preferences;
    std::string bundleCode;
    std::string distributed;
    std::string cloud;
};
SandboxPaths g_sandboxPaths;
std::mutex g_sandboxMutex;

std::string GetString(napi_env env, napi_value v) {
    if (v == nullptr) return {};
    napi_valuetype type = napi_undefined;
    if (napi_typeof(env, v, &type) != napi_ok || type != napi_string) return {};
    size_t len = 0;
    if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok || len == 0) return {};
    std::string s(len + 1, '\0');
    napi_get_value_string_utf8(env, v, s.data(), len + 1, &len);
    s.resize(len);
    return s;
}

int32_t GetInt(napi_env env, napi_value v) {
    int32_t n = 0;
    napi_get_value_int32(env, v, &n);
    return n;
}

double GetDouble(napi_env env, napi_value v) {
    double d = 0;
    napi_get_value_double(env, v, &d);
    return d;
}

bool GetBool(napi_env env, napi_value v) {
    bool b = false;
    napi_get_value_bool(env, v, &b);
    return b;
}

napi_value MakeString(napi_env env, const std::string& s) {
    napi_value v = nullptr;
    napi_create_string_utf8(env, s.c_str(), s.size(), &v);
    return v;
}

bool IsValidAppLibName(const std::string& name) {
    if (name.empty() || name.size() > 64) return false;
    for (char c : name) {
        const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                        (c >= '0' && c <= '9') || c == '_';
        if (!ok) return false;
    }
    return true;
}

napi_value Undefined(napi_env env) {
    napi_value v = nullptr;
    napi_get_undefined(env, &v);
    return v;
}

napi_value MakeBool(napi_env env, bool value) {
    napi_value v = nullptr;
    napi_get_boolean(env, value, &v);
    return v;
}

// Truncate a UTF-8 string to at most maxBytes without splitting a code point.
std::string TruncateUtf8(const std::string& s, size_t maxBytes) {
    if (s.size() <= maxBytes) return s;
    size_t cut = maxBytes;
    while (cut > 0 && (static_cast<unsigned char>(s[cut]) & 0xC0) == 0x80) {
        --cut;
    }
    return s.substr(0, cut);
}

// Escape a UTF-8 string for embedding into a JSON string literal.
std::string JsonEscape(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    static const char kHex[] = "0123456789abcdef";
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    out += "\\u00";
                    out += kHex[(c >> 4) & 0x0f];
                    out += kHex[c & 0x0f];
                } else {
                    out += static_cast<char>(c);
                }
        }
    }
    return out;
}

// Truncate a JSON array of strings to a valid JSON array within maxBytes;
// falls back to "[]" when no complete element fits.
std::string TruncateJsonArray(const std::string& in, size_t maxBytes) {
    if (in.size() <= maxBytes) return in;
    size_t i = 0;
    auto skipWs = [&]() {
        while (i < in.size() && (in[i] == ' ' || in[i] == '\t' ||
                                 in[i] == '\r' || in[i] == '\n')) {
            ++i;
        }
    };
    skipWs();
    if (i >= in.size() || in[i] != '[') return "[]";
    ++i;
    std::string out = "[";
    bool any = false;
    while (true) {
        skipWs();
        if (i >= in.size()) return "[]";
        if (in[i] == ']') break;
        size_t start = i;
        if (in[i] == '"') {
            ++i;
            bool closed = false;
            while (i < in.size()) {
                if (in[i] == '\\') { i += 2; continue; }
                if (in[i] == '"') { ++i; closed = true; break; }
                ++i;
            }
            if (!closed) return "[]";
        } else {
            int depth = 0;
            bool inStr = false;
            while (i < in.size()) {
                char c = in[i];
                if (inStr) {
                    if (c == '\\') { i += 2; continue; }
                    if (c == '"') inStr = false;
                    ++i;
                    continue;
                }
                if (c == '"') { inStr = true; ++i; continue; }
                if (c == '{' || c == '[') { ++depth; ++i; continue; }
                if (c == '}' || c == ']') {
                    if (depth == 0) break;
                    --depth;
                    ++i;
                    continue;
                }
                if (depth == 0 && (c == ',' || c == ' ' || c == '\t' ||
                                   c == '\r' || c == '\n')) {
                    break;
                }
                ++i;
            }
        }
        size_t end = i;
        while (end > start && (in[end - 1] == ' ' || in[end - 1] == '\t' ||
                               in[end - 1] == '\r' || in[end - 1] == '\n')) {
            --end;
        }
        std::string elem = in.substr(start, end - start);
        size_t extra = (any ? 1 : 0) + elem.size();
        if (out.size() + extra + 1 > maxBytes) break;
        if (any) out += ',';
        out += elem;
        any = true;
        skipWs();
        if (i < in.size() && in[i] == ',') { ++i; continue; }
        if (i < in.size() && in[i] == ']') break;
        return "[]";
    }
    out += "]";
    return out;
}

// ── Minimal top-level "kind" scanner (queue eviction policy only) ────
void SkipJsonWs(const std::string& s, size_t& i) {
    while (i < s.size() && (s[i] == ' ' || s[i] == '\t' ||
                            s[i] == '\r' || s[i] == '\n')) {
        ++i;
    }
}

bool ReadJsonStringToken(const std::string& s, size_t& i, std::string& out) {
    out.clear();
    if (i >= s.size() || s[i] != '"') return false;
    ++i;
    while (i < s.size()) {
        char c = s[i++];
        if (c == '"') return true;
        if (c == '\\') {
            if (i >= s.size()) return false;
            char e = s[i++];
            switch (e) {
                case '"': out += '"'; break;
                case '\\': out += '\\'; break;
                case '/': out += '/'; break;
                case 'b': out += '\b'; break;
                case 'f': out += '\f'; break;
                case 'n': out += '\n'; break;
                case 'r': out += '\r'; break;
                case 't': out += '\t'; break;
                case 'u':
                    if (i + 4 > s.size()) return false;
                    out += '?';
                    i += 4;
                    break;
                default:
                    out += e;
                    break;
            }
        } else {
            out += c;
        }
    }
    return false;
}

bool SkipJsonValue(const std::string& s, size_t& i) {
    SkipJsonWs(s, i);
    if (i >= s.size()) return false;
    char c = s[i];
    if (c == '"') {
        std::string tmp;
        return ReadJsonStringToken(s, i, tmp);
    }
    if (c == '{') {
        ++i;
        SkipJsonWs(s, i);
        if (i < s.size() && s[i] == '}') { ++i; return true; }
        while (i < s.size()) {
            SkipJsonWs(s, i);
            std::string key;
            if (!ReadJsonStringToken(s, i, key)) return false;
            SkipJsonWs(s, i);
            if (i >= s.size() || s[i] != ':') return false;
            ++i;
            if (!SkipJsonValue(s, i)) return false;
            SkipJsonWs(s, i);
            if (i < s.size() && s[i] == ',') { ++i; continue; }
            if (i < s.size() && s[i] == '}') { ++i; return true; }
            return false;
        }
        return false;
    }
    if (c == '[') {
        ++i;
        SkipJsonWs(s, i);
        if (i < s.size() && s[i] == ']') { ++i; return true; }
        while (i < s.size()) {
            if (!SkipJsonValue(s, i)) return false;
            SkipJsonWs(s, i);
            if (i < s.size() && s[i] == ',') { ++i; continue; }
            if (i < s.size() && s[i] == ']') { ++i; return true; }
            return false;
        }
        return false;
    }
    size_t start = i;
    while (i < s.size() && s[i] != ',' && s[i] != '}' && s[i] != ']' &&
           s[i] != ' ' && s[i] != '\t' && s[i] != '\r' && s[i] != '\n') {
        ++i;
    }
    return i > start;
}

std::string ExtractTopLevelKind(const std::string& json) {
    size_t i = 0;
    SkipJsonWs(json, i);
    if (i >= json.size() || json[i] != '{') return "unknown";
    ++i;
    while (i < json.size()) {
        SkipJsonWs(json, i);
        if (i >= json.size()) break;
        if (json[i] == '}') break;
        if (json[i] != '"') return "unknown";
        std::string key;
        if (!ReadJsonStringToken(json, i, key)) return "unknown";
        SkipJsonWs(json, i);
        if (i >= json.size() || json[i] != ':') return "unknown";
        ++i;
        SkipJsonWs(json, i);
        if (key == "kind") {
            if (i < json.size() && json[i] == '"') {
                std::string val;
                if (ReadJsonStringToken(json, i, val)) return val;
            }
            return "unknown";
        }
        if (!SkipJsonValue(json, i)) return "unknown";
        SkipJsonWs(json, i);
        if (i < json.size() && json[i] == ',') { ++i; continue; }
        if (i < json.size() && json[i] == '}') break;
        return "unknown";
    }
    return "unknown";
}

// ── Event queue ──────────────────────────────────────────────────────
bool PushEvent(const std::string& kind, const std::string& json) {
    std::lock_guard<std::mutex> lk(g_eventMutex);
    if (g_eventQueue.size() >= kSystemQueueMaxEvents ||
        g_eventBytes + json.size() > kSystemQueueMaxBytes) {
        for (auto it = g_eventQueue.begin(); it != g_eventQueue.end(); ) {
            if (g_eventQueue.size() < kSystemQueueMaxEvents &&
                g_eventBytes + json.size() <= kSystemQueueMaxBytes) {
                break;
            }
            if (it->kind != "want" && it->kind != "print" &&
                it->kind != "picker") {
                g_eventBytes -= it->json.size();
                it = g_eventQueue.erase(it);
            } else {
                ++it;
            }
        }
        if (g_eventQueue.size() >= kSystemQueueMaxEvents ||
            g_eventBytes + json.size() > kSystemQueueMaxBytes) {
            return false;
        }
    }
    g_eventQueue.push_back({kind, json});
    g_eventBytes += json.size();
    return true;
}

extern "C" char* HostTakeEvent(void) {
    std::string out;
    {
        std::lock_guard<std::mutex> lk(g_eventMutex);
        if (g_eventQueue.empty()) return nullptr;
        size_t n = g_eventQueue.front().json.size();
        out = std::move(g_eventQueue.front().json);
        g_eventBytes -= n;   // n is captured before the move
        g_eventQueue.pop_front();
    }
    char* p = strdup(out.c_str());
    if (p == nullptr) {
        OH_LOG_ERROR(LOG_APP, "take_event: strdup failed, event dropped");
    }
    return p;   // caller frees with libc free()
}

// ── APP_ARGS tokenizer and %want.<field>% macro expansion ────────────
void TokenizeAppArgs(const std::string& tpl, std::vector<std::string>& tokens,
                     bool& unclosedQuote) {
    tokens.clear();
    unclosedQuote = false;
    enum class State { Normal, Single, Double };
    State state = State::Normal;
    std::string cur;
    bool hasToken = false;
    size_t i = 0;
    while (i < tpl.size()) {
        char c = tpl[i];
        if (state == State::Normal) {
            if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
                if (hasToken) {
                    tokens.push_back(cur);
                    cur.clear();
                    hasToken = false;
                }
                ++i;
            } else if (c == '\'') {
                state = State::Single;
                hasToken = true;
                ++i;
            } else if (c == '"') {
                state = State::Double;
                hasToken = true;
                ++i;
            } else if (c == '\\') {
                hasToken = true;
                if (i + 1 < tpl.size()) {
                    cur += tpl[i + 1];
                    i += 2;
                } else {
                    cur += '\\';
                    ++i;
                }
            } else {
                cur += c;
                hasToken = true;
                ++i;
            }
        } else if (state == State::Single) {
            if (c == '\'') {
                state = State::Normal;
                ++i;
            } else {
                cur += c;
                ++i;
            }
        } else {   // Double quoted
            if (c == '"') {
                state = State::Normal;
                ++i;
            } else if (c == '\\') {
                if (i + 1 < tpl.size()) {
                    char n = tpl[i + 1];
                    if (n == '\\') cur += '\\';
                    else if (n == '"') cur += '"';
                    else if (n == 'n') cur += '\n';
                    else if (n == 't') cur += '\t';
                    else if (n == 'r') cur += '\r';
                    else { cur += '\\'; cur += n; }
                    i += 2;
                } else {
                    cur += '\\';
                    ++i;
                }
            } else {
                cur += c;
                ++i;
            }
        }
    }
    if (state != State::Normal) unclosedQuote = true;
    if (hasToken) tokens.push_back(cur);
}

bool ResolveWantMacro(const std::string& name, const LaunchInfo& li,
                      std::string& out) {
    if (name == "want.deviceId") { out = li.deviceId; return true; }
    if (name == "want.bundleName") { out = li.bundleName; return true; }
    if (name == "want.moduleName") { out = li.moduleName; return true; }
    if (name == "want.abilityName") { out = li.abilityName; return true; }
    if (name == "want.uri") { out = li.uri; return true; }
    if (name == "want.type") { out = li.mimeType; return true; }
    if (name == "want.action") { out = li.action; return true; }
    if (name == "want.entities") {
        out = li.entitiesJson.empty() ? "[]" : li.entitiesJson;
        return true;
    }
    if (name == "want.flags") {
        out = li.flagsText.empty() ? "0" : li.flagsText;
        return true;
    }
    return false;
}

std::string ExpandWantMacros(const std::string& token, const LaunchInfo& li,
                             std::vector<std::string>& warned) {
    std::string out;
    out.reserve(token.size());
    size_t i = 0;
    while (i < token.size()) {
        char c = token[i];
        if (c != '%') {
            out += c;
            ++i;
            continue;
        }
        if (i + 1 < token.size() && token[i + 1] == '%') {
            out += '%';
            i += 2;
            continue;
        }
        size_t end = token.find('%', i + 1);
        if (end == std::string::npos) {
            out += '%';
            ++i;
            if (std::find(warned.begin(), warned.end(), "%") == warned.end()) {
                warned.push_back("%");
                OH_LOG_WARN(LOG_APP, "APP_ARGS: unterminated %% placeholder");
            }
            continue;
        }
        std::string name = token.substr(i + 1, end - i - 1);
        std::string val;
        if (ResolveWantMacro(name, li, val)) {
            out += val;
            i = end + 1;
            continue;
        }
        out += token.substr(i, end - i + 1);
        if (std::find(warned.begin(), warned.end(), name) == warned.end()) {
            warned.push_back(name);
            OH_LOG_WARN(LOG_APP, "APP_ARGS: unknown macro %{public}s",
                        ("%" + name + "%").c_str());
        }
        i = end + 1;
    }
    return out;
}

std::vector<std::string> BuildPascalArgv(const std::string& resourceDir,
                                         const std::string& appLib,
                                         const LaunchInfo& li,
                                         const std::string& appArgsTpl) {
    std::vector<std::string> argv;
    const std::string libFile = "lib" + appLib + ".so";
    if (resourceDir.empty()) {
        argv.push_back(libFile);
    } else if (resourceDir.back() == '/') {
        argv.push_back(resourceDir + libFile);
    } else {
        argv.push_back(resourceDir + "/" + libFile);
    }
    if (appArgsTpl.empty()) return argv;

    std::vector<std::string> tokens;
    bool unclosed = false;
    TokenizeAppArgs(appArgsTpl, tokens, unclosed);
    if (unclosed) {
        OH_LOG_WARN(LOG_APP, "APP_ARGS: unterminated quote");
    }
    std::vector<std::string> warned;
    size_t totalBytes = 0;
    size_t count = 0;
    for (const std::string& tok : tokens) {
        if (count >= kAppArgvMaxCount) {
            OH_LOG_WARN(LOG_APP, "APP_ARGS: token count exceeds %{public}zu, remaining dropped",
                        kAppArgvMaxCount);
            break;
        }
        std::string expanded = ExpandWantMacros(tok, li, warned);
        if (expanded.size() > kAppArgvMaxTokenBytes) {
            expanded = TruncateUtf8(expanded, kAppArgvMaxTokenBytes);
            OH_LOG_WARN(LOG_APP, "APP_ARGS: token exceeds %{public}zu bytes, truncated",
                        kAppArgvMaxTokenBytes);
        }
        if (totalBytes + expanded.size() > kAppArgvMaxTotalBytes) {
            OH_LOG_WARN(LOG_APP, "APP_ARGS: total bytes exceeds %{public}zu, remaining dropped",
                        kAppArgvMaxTotalBytes);
            break;
        }
        totalBytes += expanded.size();
        argv.push_back(std::move(expanded));
        ++count;
    }
    return argv;
}

// ── NAPI: system state / want envelope ───────────────────────────────
napi_value NotifySystemState(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return MakeBool(env, false);
    std::string json = GetString(env, args[0]);
    if (json.empty()) return MakeBool(env, false);
    if (json.size() > kSystemEventMaxBytes) {
        OH_LOG_WARN(LOG_APP, "notifySystemState: oversize bytes=%{public}zu",
                    json.size());
        return MakeBool(env, false);
    }
    size_t first = json.find_first_not_of(" \t\r\n");
    if (first == std::string::npos || json[first] != '{') {
        OH_LOG_WARN(LOG_APP, "notifySystemState: not a JSON object");
        return MakeBool(env, false);
    }
    std::string kind = ExtractTopLevelKind(json);
    if (kind != "snapshot" && kind != "delta" && kind != "want") {
        kind = "unknown";
    }
    bool ok = PushEvent(kind, json);
    if (!ok) {
        OH_LOG_WARN(LOG_APP, "notifySystemState: queue full drop kind=%{public}s",
                    kind.c_str());
    }
    return MakeBool(env, ok);
}

// ── NAPI: cold launch info (also the APP_ARGS macro source) ──────────
napi_value SetLaunchInfo(napi_env env, napi_callback_info info) {
    size_t argc = 9;
    napi_value args[9] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto arg = [&](size_t idx) -> std::string {
        if (idx >= 9) return {};
        return GetString(env, args[idx]);
    };
    bool truncated = false;
    auto clip = [&](size_t idx, size_t maxBytes) -> std::string {
        std::string raw = arg(idx);
        std::string out = TruncateUtf8(raw, maxBytes);
        if (out.size() != raw.size()) truncated = true;
        return out;
    };

    LaunchInfo li;
    li.deviceId = clip(0, kLaunchStringMaxBytes);
    li.bundleName = clip(1, kLaunchStringMaxBytes);
    li.moduleName = clip(2, kLaunchStringMaxBytes);
    li.abilityName = clip(3, kLaunchStringMaxBytes);
    li.uri = clip(4, kLaunchStringMaxBytes);
    li.mimeType = clip(5, kLaunchStringMaxBytes);
    li.action = clip(6, kLaunchStringMaxBytes);
    li.entitiesJson = arg(7);
    if (li.entitiesJson.size() > kLaunchEntitiesMaxBytes) {
        li.entitiesJson = TruncateJsonArray(li.entitiesJson, kLaunchEntitiesMaxBytes);
        truncated = true;
        OH_LOG_WARN(LOG_APP, "setLaunchInfo: entitiesJson truncated to %{public}zu bytes",
                    li.entitiesJson.size());
    }
    li.flagsText = arg(8);
    if (li.flagsText.size() > kLaunchFlagsMaxChars) {
        li.flagsText.resize(kLaunchFlagsMaxChars);
        truncated = true;
    }
    if (truncated) {
        OH_LOG_WARN(LOG_APP, "setLaunchInfo: one or more fields truncated to their size limit");
    }

    {
        std::lock_guard<std::mutex> lk(g_launchMutex);
        g_launchInfo = std::move(li);
    }
    OH_LOG_INFO(LOG_APP, "setLaunchInfo: stored");
    return Undefined(env);
}

void WindowEventTsfn(napi_env env, napi_value jsCb, void*, void* data) {
    char* json = static_cast<char*>(data);
    if (env && jsCb && json) {
        napi_value arg = nullptr;
        napi_create_string_utf8(env, json, NAPI_AUTO_LENGTH, &arg);
        napi_value undefined = nullptr;
        napi_get_undefined(env, &undefined);
        napi_call_function(env, undefined, jsCb, 1, &arg, nullptr);
    }
    free(json);
}

// ── Host command channel (Pascal -> ArkTS) ───────────────────────────
void HostCommandTsfn(napi_env env, napi_value jsCb, void*, void* data) {
    std::unique_ptr<HostCommand> cmd(static_cast<HostCommand*>(data));
    if (!env || !jsCb || !cmd) return;
    napi_value obj = nullptr;
    if (napi_create_object(env, &obj) != napi_ok) return;
    auto setInt32 = [&](const char* name, int32_t v) {
        napi_value n = nullptr;
        if (napi_create_int32(env, v, &n) == napi_ok) {
            napi_set_named_property(env, obj, name, n);
        }
    };
    auto setInt64 = [&](const char* name, int64_t v) {
        napi_value n = nullptr;
        if (napi_create_int64(env, v, &n) == napi_ok) {
            napi_set_named_property(env, obj, name, n);
        }
    };
    setInt32("type", cmd->type);
    setInt32("reqId", cmd->reqId);
    setInt32("x", cmd->x);
    setInt32("y", cmd->y);
    setInt64("offset", cmd->offset);
    setInt64("length", cmd->length);
    setInt32("windowId", cmd->windowId);
    setInt64("sessionId", cmd->sessionId);
    napi_value extra = nullptr;
    if (napi_create_string_utf8(env, cmd->extra.c_str(), cmd->extra.size(), &extra) == napi_ok) {
        napi_set_named_property(env, obj, "extra", extra);
    }
    napi_value payload = nullptr;
    if (napi_create_string_utf8(env, cmd->payload.c_str(),
                                cmd->payload.size(), &payload) == napi_ok) {
        napi_set_named_property(env, obj, "payload", payload);
    }
    if (cmd->hasData) {
        napi_value buf = nullptr;
        void* raw = nullptr;
        if (napi_create_arraybuffer(env, cmd->data.size(), &raw, &buf) == napi_ok) {
            if (raw != nullptr && !cmd->data.empty()) {
                memcpy(raw, cmd->data.data(), cmd->data.size());
            }
            napi_set_named_property(env, obj, "data", buf);
        }
    }
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    napi_call_function(env, undefined, jsCb, 1, &obj, nullptr);
}

bool PostHostCommand(HostCommand&& cmd) {
    const int32_t type = cmd.type;
    HostCommand* heap = new (std::nothrow) HostCommand(std::move(cmd));
    if (heap == nullptr) return false;
    std::lock_guard<std::mutex> lk(g_hostCommandMutex);
    if (g_hostCommandTsfn == nullptr) {
        delete heap;
        OH_LOG_WARN(LOG_APP, "host command type=%{public}d: callback not set", type);
        return false;
    }
    napi_status st = napi_call_threadsafe_function(g_hostCommandTsfn, heap,
                                                   napi_tsfn_nonblocking);
    if (st != napi_ok) {
        delete heap;
        OH_LOG_WARN(LOG_APP, "host command type=%{public}d: tsfn call failed %{public}d",
                    type, (int)st);
        return false;
    }
    return true;
}

void ReleaseHostCommandTsfn() {
    napi_threadsafe_function old = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_hostCommandMutex);
        old = g_hostCommandTsfn;
        g_hostCommandTsfn = nullptr;
    }
    if (old != nullptr) {
        napi_release_threadsafe_function(old, napi_tsfn_release);
    }
}

napi_value SetHostCommandCallback(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1 || args[0] == nullptr) return Undefined(env);
    napi_valuetype vt = napi_undefined;
    if (napi_typeof(env, args[0], &vt) != napi_ok || vt != napi_function) {
        OH_LOG_WARN(LOG_APP, "setHostCommandCallback: not a function");
        return Undefined(env);
    }
    ReleaseHostCommandTsfn();
    napi_value name = nullptr;
    napi_create_string_utf8(env, "LCLHostCommand", NAPI_AUTO_LENGTH, &name);
    napi_threadsafe_function tsfn = nullptr;
    napi_status st = napi_create_threadsafe_function(
        env, args[0], nullptr, name, 0, 1, nullptr, nullptr, nullptr,
        HostCommandTsfn, &tsfn);
    if (st != napi_ok) {
        OH_LOG_ERROR(LOG_APP, "setHostCommandCallback: create TSFN failed %{public}d",
                     (int)st);
        return Undefined(env);
    }
    {
        std::lock_guard<std::mutex> lk(g_hostCommandMutex);
        g_hostCommandTsfn = tsfn;
    }
    OH_LOG_INFO(LOG_APP, "setHostCommandCallback: registered");
    return Undefined(env);
}

// ── Picker / file I/O envelope helpers ───────────────────────────────
std::string MakePickerEnvelope(int32_t reqId, const std::string& resultJson) {
    std::string json = "{\"v\":1,\"kind\":\"picker\",\"reqId\":";
    json += std::to_string(reqId);
    json += ",\"json\":\"";
    json += JsonEscape(resultJson);
    json += "\"}";
    return json;
}

std::string MakePickerErrorEnvelope(int32_t reqId, int32_t code) {
    return MakePickerEnvelope(reqId,
        "{\"uris\":[],\"code\":" + std::to_string(code) + "}");
}

// NAPI: picker result from ArkTS (FilePicker.ets).
//   reqId: number (> 0), resultJson: '{"uris":[...],"code":0|-1|-2}'
// Pushes a standalone envelope {"v":1,"kind":"picker","reqId":N,"json":"..."}
// into the system event queue; Pascal's WLSystemPump picks it up via
// take_event() and delivers it to the active picker request.
napi_value NotifyFilePickerResult(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) return MakeBool(env, false);
    int32_t reqId = GetInt(env, args[0]);
    if (reqId <= 0) return MakeBool(env, false);
    std::string resultJson = GetString(env, args[1]);
    if (resultJson.empty() || resultJson.size() > kFilePickerMaxJsonBytes) {
        OH_LOG_WARN(LOG_APP, "notifyFilePickerResult: bad json reqId=%{public}d bytes=%{public}zu",
                    reqId, resultJson.size());
        return MakeBool(env, false);
    }
    size_t first = resultJson.find_first_not_of(" \t\r\n");
    if (first == std::string::npos || resultJson[first] != '{') {
        OH_LOG_WARN(LOG_APP, "notifyFilePickerResult: not a JSON object");
        return MakeBool(env, false);
    }
    std::string envelope = MakePickerEnvelope(reqId, resultJson);
    bool pushed = envelope.size() <= kSystemEventMaxBytes &&
                  PushEvent("picker", envelope);
    if (!pushed) {
        OH_LOG_WARN(LOG_APP, "notifyFilePickerResult: oversize or queue full, fallback reqId=%{public}d",
                    reqId);
        std::string small = MakePickerErrorEnvelope(reqId, -2);
        pushed = PushEvent("picker", small);
    }
    OH_LOG_INFO(LOG_APP, "notifyFilePickerResult: reqId=%{public}d bytes=%{public}zu pushed=%{public}d",
                reqId, resultJson.size(), pushed ? 1 : 0);
    return MakeBool(env, pushed);
}

// NAPI: file I/O result from ArkTS (FileIo.ets).
//   reqId: number (> 0), resultJson: '{"code":...}', data?: ArrayBuffer
// Fills the pending HostFileIo() entry and wakes the blocked Pascal thread.
napi_value NotifyFileIoResult(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) return MakeBool(env, false);
    int32_t reqId = GetInt(env, args[0]);
    if (reqId <= 0) return MakeBool(env, false);
    std::string resultJson = GetString(env, args[1]);
    if (resultJson.empty() || resultJson.size() > kFileIoMaxJsonBytes) {
        OH_LOG_WARN(LOG_APP, "notifyFileIoResult: bad json reqId=%{public}d bytes=%{public}zu",
                    reqId, resultJson.size());
        return MakeBool(env, false);
    }
    size_t first = resultJson.find_first_not_of(" \t\r\n");
    if (first == std::string::npos || resultJson[first] != '{') {
        OH_LOG_WARN(LOG_APP, "notifyFileIoResult: not a JSON object");
        return MakeBool(env, false);
    }
    std::vector<uint8_t> data;
    if (argc >= 3 && args[2] != nullptr) {
        napi_valuetype vt = napi_undefined;
        if (napi_typeof(env, args[2], &vt) == napi_ok &&
            vt != napi_undefined && vt != napi_null) {
            bool isBuf = false;
            if (napi_is_arraybuffer(env, args[2], &isBuf) != napi_ok || !isBuf) {
                OH_LOG_WARN(LOG_APP, "notifyFileIoResult: third arg is not an ArrayBuffer");
                return MakeBool(env, false);
            }
            void* raw = nullptr;
            size_t len = 0;
            if (napi_get_arraybuffer_info(env, args[2], &raw, &len) != napi_ok ||
                len > kFileIoMaxDataBytes) {
                OH_LOG_WARN(LOG_APP, "notifyFileIoResult: bad ArrayBuffer len=%{public}zu",
                            len);
                return MakeBool(env, false);
            }
            if (len > 0 && raw != nullptr) {
                const uint8_t* bytes = static_cast<const uint8_t*>(raw);
                data.assign(bytes, bytes + len);
            }
        }
    }
    {
        std::lock_guard<std::mutex> lk(g_fileIoMutex);
        if (g_fileIoShutdown) return MakeBool(env, false);
        auto it = g_fileIoMap.find(reqId);
        if (it == g_fileIoMap.end() || it->second.done) {
            OH_LOG_DEBUG(LOG_APP, "notifyFileIoResult: no pending reqId=%{public}d",
                         reqId);
            return MakeBool(env, false);
        }
        it->second.json = std::move(resultJson);
        it->second.data = std::move(data);
        it->second.done = true;
    }
    g_fileIoCv.notify_all();
    return MakeBool(env, true);
}

// Print submit request from the Pascal print backend (OSPrinters unit).
// Exported as a plain C symbol (not a NAPI export) and resolved by
// lcl_ohos_bridge.pas with dlsym, so the versioned WlHostApi table (ABI v6)
// stays untouched.  The JSON request is delivered to ArkTS through the same
// window-event TSFN used for window lifecycle events:
//   {"type":"printSubmit","id":N,"title":"...","files":["/sandbox/x.pdf"],...}
// Returns 0 when queued, -2 when ArkTS has not registered the callback yet.
extern "C" __attribute__((visibility("default")))
int32_t wlhost_print_submit(const char* json) {
    if (json == nullptr) return -1;
    const size_t len = strlen(json);
    if (len == 0 || len > 64 * 1024) return -1;
    size_t first = 0;
    while (first < len && (json[first] == ' ' || json[first] == '\t' ||
                           json[first] == '\r' || json[first] == '\n')) {
        ++first;
    }
    if (first >= len || json[first] != '{') return -1;
    if (g_windowTsfn == nullptr) {
        OH_LOG_WARN(LOG_APP, "wlhost_print_submit: window event callback not set");
        return -2;
    }
    char* copy = strdup(json);
    if (copy == nullptr) return -3;
    if (napi_call_threadsafe_function(g_windowTsfn, copy, napi_tsfn_nonblocking) != napi_ok) {
        free(copy);
        OH_LOG_WARN(LOG_APP, "wlhost_print_submit: tsfn call failed");
        return -4;
    }
    OH_LOG_INFO(LOG_APP, "wlhost_print_submit: queued bytes=%{public}zu", len);
    return 0;
}

void StopInternal();

// Exposed through lcl_bridge_init's host table; the Pascal widgetset calls
// it when an LCL form is explicitly resized.  Pascal only knows its
// client-side wl_surface id; the server maps it to the OHOS toplevel id
// before emitting the ArkTS resize event.
extern "C" void HostWindowResizeCallback(uint32_t surfaceId, int w, int h) {
    OH_LOG_INFO(LOG_APP, "host resize request surface=%{public}u %{public}dx%{public}d",
                surfaceId, w, h);
    WaylandServer::GetInstance()->RequestWindowResizeBySurface(surfaceId, w, h);
}

// Exposed through lcl_bridge_init's host table.  csd != 0 means the LCL
// form uses BorderStyle = bsNone and draws its own title bar; the OHOS
// host then hides the system window buttons for that window.
// Decor flags from Pascal: bit0 = csd (BorderStyle = bsNone), bit1 = maximize
// button not offered.  bit1 defaults to 0 so older clients report maximize.
extern "C" void HostWindowDecorCallback(uint32_t surfaceId, int flags) {
    OH_LOG_INFO(LOG_APP, "host decor request surface=%{public}u flags=%{public}d",
                surfaceId, flags);
    WaylandServer::GetInstance()->SetToplevelCsdBySurface(
      surfaceId, (flags & 1) != 0, (flags & 2) != 0);
}

// Explicit client-side window position request (LCL SetBounds).  Pascal
// has only the wl_surface id; map it to the OHOS window id and ask the
// ArkTS side to move the real window.
extern "C" void HostWindowMoveCallback(uint32_t surfaceId, int left, int top) {
    WaylandServer::GetInstance()->RequestWindowMoveBySurface(surfaceId, left, top);
}

// Exposed through lcl_bridge_init's host table.  Returns the cached screen
// geometry of the OHOS window that owns the given client wl_surface.
// surfaceId 0 asks for the primary window (used by global queries such as
// SPI_GETWORKAREA that carry no window handle).  Returns 0 when the host
// has not seen a report yet; the caller then keeps its form-local fallback.
extern "C" int32_t HostGetWindowMetricsCallback(uint32_t surfaceId,
                                                WlWindowMetrics* out) {
    if (out == nullptr) return 0;
    std::memset(out, 0, sizeof(*out));
    uint32_t windowId = surfaceId == 0
        ? 1u
        : WaylandServer::GetInstance()->WindowIdForSurface(surfaceId);
    if (windowId == 0) return 0;
    std::lock_guard<std::mutex> lk(g_windowMetricsMutex);
    auto it = g_windowMetrics.find(windowId);
    if (it == g_windowMetrics.end() || it->second.valid == 0) return 0;
    *out = it->second;
    return 1;
}

// ── Sandbox directories ──────────────────────────────────────────────
static std::string StripDirSuffix(std::string value, const std::string& suffix) {
    if (value.size() >= suffix.size() &&
        value.compare(value.size() - suffix.size(), suffix.size(), suffix) == 0) {
        value.erase(value.size() - suffix.size());
    }
    return value;
}

static std::string GetPublicFilesRoot() {
    char* doc = nullptr;
    if (OH_Environment_GetUserDocumentDir(&doc) == 0 && doc && doc[0] != '\0') {
        std::string docPath(doc);
        free(doc);
        std::string root = StripDirSuffix(docPath, "/Docs/Documents");
        if (root == docPath) {
            root = StripDirSuffix(docPath, "/Documents");
            root = StripDirSuffix(root, "/Docs");
        }
        if (!root.empty() && root != docPath) return root;
    } else if (doc) {
        free(doc);
    }
    return "/storage/media/100/local/files";
}

static bool GetEnvironmentDir(bool download, std::string& out) {
    char* path = nullptr;
    auto rc = download ? OH_Environment_GetUserDownloadDir(&path)
                       : OH_Environment_GetUserDocumentDir(&path);
    if (rc == 0 && path && path[0] != '\0') {
        out.assign(path);
        free(path);
        return true;
    }
    if (path) free(path);
    return false;
}

static std::string ResolvePublicUserDir(int32_t dirType) {
    std::string root = GetPublicFilesRoot();
    std::string path;
    switch (dirType) {
        case 10:
            if (!GetEnvironmentDir(false, path)) path = root + "/Docs/Documents";
            break;
        case 11:
            if (!GetEnvironmentDir(true, path)) path = root + "/Docs/Download";
            break;
        case 12: path = root + "/Camera"; break;
        case 13: path = root + "/Pictures"; break;
        case 14: path = root + "/Videos"; break;
        case 15: path = root + "/Audio"; break;
        case 16: path = root + "/Audios"; break;
        default: path = root; break;
    }
    return path;
}

// ── Clipboard (pasteboard + UDMF) ────────────────────────────────────
static char* ClipboardDupText(const char* text) {
    if (!text || text[0] == '\0') return nullptr;
    return strdup(text);
}

static char* ClipboardPlainTextFromUds(OH_UdsPlainText* pt) {
    if (!pt) return nullptr;
    return ClipboardDupText(OH_UdsPlainText_GetContent(pt));
}

static char* ClipboardHtmlFromUds(OH_UdsHtml* html) {
    if (!html) return nullptr;
    char* text = ClipboardDupText(OH_UdsHtml_GetPlainContent(html));
    if (text) return text;
    return ClipboardDupText(OH_UdsHtml_GetContent(html));
}

static char* ClipboardExtractText(OH_UdmfData* data) {
    if (!data) return nullptr;

    OH_UdsPlainText* pt = OH_UdsPlainText_Create();
    if (pt) {
        if (OH_UdmfData_GetPrimaryPlainText(data, pt) == 0) {
            char* text = ClipboardPlainTextFromUds(pt);
            OH_UdsPlainText_Destroy(pt);
            if (text) return text;
        } else {
            OH_UdsPlainText_Destroy(pt);
        }
    }

    const int count = OH_UdmfData_GetRecordCount(data);

    for (int i = 0; i < count; ++i) {
        OH_UdmfRecord* rec = OH_UdmfData_GetRecord(data, static_cast<unsigned int>(i));
        if (!rec) continue;
        pt = OH_UdsPlainText_Create();
        if (!pt) continue;
        if (OH_UdmfRecord_GetPlainText(rec, pt) == 0) {
            char* text = ClipboardPlainTextFromUds(pt);
            OH_UdsPlainText_Destroy(pt);
            if (text) return text;
        } else {
            OH_UdsPlainText_Destroy(pt);
        }
    }

    OH_UdsHtml* html = OH_UdsHtml_Create();
    if (html) {
        if (OH_UdmfData_GetPrimaryHtml(data, html) == 0) {
            char* text = ClipboardHtmlFromUds(html);
            OH_UdsHtml_Destroy(html);
            if (text) return text;
        } else {
            OH_UdsHtml_Destroy(html);
        }
    }

    for (int i = 0; i < count; ++i) {
        OH_UdmfRecord* rec = OH_UdmfData_GetRecord(data, static_cast<unsigned int>(i));
        if (!rec) continue;
        html = OH_UdsHtml_Create();
        if (!html) continue;
        if (OH_UdmfRecord_GetHtml(rec, html) == 0) {
            char* text = ClipboardHtmlFromUds(html);
            OH_UdsHtml_Destroy(html);
            if (text) return text;
        } else {
            OH_UdsHtml_Destroy(html);
        }
    }

    for (int i = 0; i < count; ++i) {
        OH_UdmfRecord* rec = OH_UdmfData_GetRecord(data, static_cast<unsigned int>(i));
        if (!rec) continue;
        OH_UdsHyperlink* link = OH_UdsHyperlink_Create();
        if (!link) continue;
        if (OH_UdmfRecord_GetHyperlink(rec, link) == 0) {
            char* text = ClipboardDupText(OH_UdsHyperlink_GetUrl(link));
            OH_UdsHyperlink_Destroy(link);
            if (text) return text;
        } else {
            OH_UdsHyperlink_Destroy(link);
        }
    }

    return nullptr;
}

// ── App directories (HOME = filesDir, cwd = resourceDir) ─────────────
// HOME is the writable app files directory.  The process current directory
// is switched to ctx.resourceDir, which on OHOS is the bundled resfile
// directory (/data/storage/el1/bundle/<bundle>/resources/resfile).  If
// resourceDir is empty (old callers) the current directory is left unchanged.
void ApplyAppDirectories(const std::string& filesDir,
                         const std::string& resourceDir) {
    if (!filesDir.empty()) {
        setenv("HOME", filesDir.c_str(), 1);
    }
    if (!resourceDir.empty()) {
        if (chdir(resourceDir.c_str()) == 0) {
            setenv("PWD", resourceDir.c_str(), 1);
        } else {
            OH_LOG_WARN(LOG_APP, "chdir(%{public}s) failed, keeping current dir",
                        resourceDir.c_str());
        }
    }
    OH_LOG_INFO(LOG_APP, "app dirs: HOME=%{public}s cwd=%{public}s",
                filesDir.c_str(), resourceDir.c_str());
}

// ── NAPI: sandbox paths ──────────────────────────────────────────────
napi_value SetSandboxPaths(napi_env env, napi_callback_info info) {
    size_t argc = 9;
    napi_value args[9] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 9) {
        OH_LOG_ERROR(LOG_APP, "setSandboxPaths: expected 9 args, got %{public}zu", argc);
        return Undefined(env);
    }

    std::string filesDir;
    std::string cacheDir;
    std::string tempDir;
    std::string resourceDir;
    {
        std::lock_guard<std::mutex> lk(g_sandboxMutex);
        g_sandboxPaths.files       = GetString(env, args[0]);
        g_sandboxPaths.cache       = GetString(env, args[1]);
        g_sandboxPaths.temp        = GetString(env, args[2]);
        g_sandboxPaths.resource    = GetString(env, args[3]);
        g_sandboxPaths.database    = GetString(env, args[4]);
        g_sandboxPaths.preferences = GetString(env, args[5]);
        g_sandboxPaths.bundleCode  = GetString(env, args[6]);
        g_sandboxPaths.distributed = GetString(env, args[7]);
        g_sandboxPaths.cloud       = GetString(env, args[8]);
        filesDir = g_sandboxPaths.files;
        cacheDir = g_sandboxPaths.cache;
        tempDir = g_sandboxPaths.temp;
        resourceDir = g_sandboxPaths.resource;

        OH_LOG_INFO(LOG_APP,
                    "setSandboxPaths: files=%{public}s cache=%{public}s temp=%{public}s "
                    "resource=%{public}s database=%{public}s preferences=%{public}s "
                    "bundleCode=%{public}s distributed=%{public}s cloud=%{public}s",
                    g_sandboxPaths.files.c_str(), g_sandboxPaths.cache.c_str(),
                    g_sandboxPaths.temp.c_str(), g_sandboxPaths.resource.c_str(),
                    g_sandboxPaths.database.c_str(), g_sandboxPaths.preferences.c_str(),
                    g_sandboxPaths.bundleCode.c_str(), g_sandboxPaths.distributed.c_str(),
                    g_sandboxPaths.cloud.c_str());
    }

    ApplyAppDirectories(filesDir, resourceDir);
    if (g_started.load()) {
        const std::string& tmp = tempDir.empty() ? cacheDir : tempDir;
        if (!tmp.empty()) setenv("TMPDIR", tmp.c_str(), 1);
    }
    return Undefined(env);
}

void PascalThreadMain(void*) {
    const std::string libFile = "lib" + g_pascalLibName + ".so";
    OH_LOG_INFO(LOG_APP, "Pascal thread: dlopen %{public}s", libFile.c_str());
    void* lib = dlopen(libFile.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        OH_LOG_ERROR(LOG_APP, "dlopen %{public}s failed: %{public}s",
                     libFile.c_str(), dlerror());
        g_pascalDone.store(true);
        g_pascalCv.notify_all();
        return;
    }
    // Entry resolution: RunMain(argc, argv) first, then MainProc() with no
    // arguments as the fallback (matching fpGUI OHOS libraries).
    using RunMainFn = int (*)(int, char**);
    using MainProcFn = void (*)();
    RunMainFn runMain = reinterpret_cast<RunMainFn>(dlsym(lib, "RunMain"));
    MainProcFn mainProc = nullptr;
    if (runMain == nullptr) {
        mainProc = reinterpret_cast<MainProcFn>(dlsym(lib, "MainProc"));
    }
    if (runMain == nullptr && mainProc == nullptr) {
        OH_LOG_ERROR(LOG_APP,
                     "dlsym RunMain/MainProc in %{public}s failed: %{public}s",
                     libFile.c_str(), dlerror());
        g_pascalDone.store(true);
        g_pascalCv.notify_all();
        return;
    }
    // No named Pascal setters are resolved anymore.  RunMain/MainProc opens
    // this library and calls lcl_bridge_init, which hands the host table to
    // the widgetset (see lcl_bridge.h).
    if (runMain != nullptr) {
        // RunMain takes argc/argv.  argv[0] is the only fixed entry
        // (<resourceDir>/lib<app>.so, or bare lib<app>.so when resourceDir is
        // empty).  argv[1..] come solely from AppConfig.APP_ARGS: tokenize
        // first, then expand %want.<field>% macros against the setLaunchInfo
        // snapshot.  Expanded values are never re-tokenized or rescanned.
        std::string resourceDir;
        {
            std::lock_guard<std::mutex> lk(g_sandboxMutex);
            resourceDir = g_sandboxPaths.resource;
        }
        LaunchInfo launchInfo;
        {
            std::lock_guard<std::mutex> lk(g_launchMutex);
            launchInfo = g_launchInfo;
        }
        std::vector<std::string> argvStorage = BuildPascalArgv(
            resourceDir, g_pascalLibName, launchInfo, g_pascalAppArgs);
        std::vector<char*> argvPtr;
        argvPtr.reserve(argvStorage.size() + 1);
        for (std::string& s : argvStorage) {
            argvPtr.push_back(const_cast<char*>(s.c_str()));
        }
        argvPtr.push_back(nullptr);

        OH_LOG_INFO(LOG_APP,
                    "Pascal thread: RunMain begin lib=%{public}s argc=%{public}d argv0=%{public}s",
                    libFile.c_str(), (int)argvStorage.size(),
                    argvStorage[0].c_str());
        int rc = runMain((int)argvStorage.size(), argvPtr.data());
        OH_LOG_INFO(LOG_APP, "Pascal thread: RunMain end rc=%{public}d", rc);
    } else {
        OH_LOG_INFO(LOG_APP, "Pascal thread: MainProc begin lib=%{public}s",
                    libFile.c_str());
        mainProc();
        OH_LOG_INFO(LOG_APP, "Pascal thread: MainProc end");
    }
    g_pascalDone.store(true);
    g_pascalRunning.store(false);
    g_pascalCv.notify_all();
    // The LCL main loop finished (main form closed): tell ArkTS to end the
    // UIAbility and tear the compositor down.  Otherwise the last rendered
    // frame would stay on screen with no Pascal client behind it.
    WaylandServer::GetInstance()->PostAppExit();
    StopInternal();
    // Do not dlclose: FPC finalization must not run while the process is
    // tearing down the native windows / compositor.
}

void StopInternal() {
    // Wake any thread blocked in HostFileIo() before anything else so a
    // shutdown never waits for the 30 s file I/O timeout.  Late results are
    // dropped without invoking the Pascal callback on the closing path.
    {
        std::lock_guard<std::mutex> lk(g_fileIoMutex);
        g_fileIoShutdown = true;
        g_fileIoMap.clear();
    }
    g_fileIoCv.notify_all();
    {
        std::lock_guard<std::mutex> lk(g_dndStageMutex);
        g_dndStageShutdown = true;
        g_dndStageMap.clear();
    }
    g_dndStageCv.notify_all();
    if (!g_started.exchange(false)) return;
    OH_LOG_INFO(LOG_APP, "stopping");
    WaylandServer* server = WaylandServer::GetInstance();
    server->SendCloseAll();
    {
        std::unique_lock<std::mutex> lk(g_pascalMutex);
        g_pascalCv.wait_for(lk, std::chrono::milliseconds(1200),
                            [] { return g_pascalDone.load(); });
    }
    server->Stop();
    {
        std::lock_guard<std::mutex> lk(g_eventMutex);
        g_eventQueue.clear();
        g_eventBytes = 0;
        g_clientSystemStateUpdate = nullptr;
        g_clientFilePickerResult = nullptr;
        g_clientFileIoResult = nullptr;
        g_clientDragEvent = nullptr;
        g_clientDragProcessDrop = nullptr;
        g_clientDragEnd = nullptr;
    }
    {
        std::lock_guard<std::mutex> lk(g_dndMutex);
        g_dndBySurface.clear();
    }
    if (!g_socketPath.empty()) unlink(g_socketPath.c_str());
    g_socketPath.clear();
    OH_LOG_INFO(LOG_APP, "stopped");
}

napi_value Start(napi_env env, napi_callback_info info) {
    size_t argc = 9;
    napi_value args[9] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 8) return MakeString(env, "{\"ok\":false,\"error\":\"args\"}");
    const std::string appLib = GetString(env, args[0]);
    if (!IsValidAppLibName(appLib)) {
        OH_LOG_ERROR(LOG_APP, "start: invalid appLibName len=%{public}zu", appLib.size());
        return MakeString(env, "{\"ok\":false,\"error\":\"bad app lib\"}");
    }
    if (g_started.exchange(true)) return MakeString(env, "{\"ok\":false,\"error\":\"already started\"}");
    {
        std::lock_guard<std::mutex> lk(g_fileIoMutex);
        g_fileIoShutdown = false;
        g_fileIoMap.clear();
    }

    std::string surfaceId = GetString(env, args[1]);
    double pxW = GetDouble(env, args[2]);
    double pxH = GetDouble(env, args[3]);
    double density = GetDouble(env, args[4]);
    if (density <= 0.1) density = 1.0;
    std::string filesDir = GetString(env, args[5]);
    std::string cacheDir = GetString(env, args[6]);
    std::string fontDir = GetString(env, args[7]);
    std::string appArgs = (argc >= 9) ? GetString(env, args[8]) : std::string();
    if (surfaceId.empty() || filesDir.empty()) {
        g_started.store(false);
        return MakeString(env, "{\"ok\":false,\"error\":\"bad args\"}");
    }

    // setSandboxPaths() normally ran before start().  Fall back to the
    // legacy start() args so an older Index.ets keeps working.
    std::string tempDir;
    std::string resourceDir;
    {
        std::lock_guard<std::mutex> lk(g_sandboxMutex);
        if (g_sandboxPaths.files.empty()) g_sandboxPaths.files = filesDir;
        if (g_sandboxPaths.cache.empty()) g_sandboxPaths.cache = cacheDir;
        if (g_sandboxPaths.temp.empty()) g_sandboxPaths.temp = cacheDir;
        filesDir = g_sandboxPaths.files;
        cacheDir = g_sandboxPaths.cache;
        tempDir = g_sandboxPaths.temp;
        resourceDir = g_sandboxPaths.resource;
    }
    if (tempDir.empty()) tempDir = filesDir;
    if (filesDir.empty()) {
        g_started.store(false);
        return MakeString(env, "{\"ok\":false,\"error\":\"bad files dir\"}");
    }
    // HOME = filesDir, cwd = resourceDir (ctx.resourceDir / resfile).
    ApplyAppDirectories(filesDir, resourceDir);

    g_outputW = std::max(1, (int)std::lround(pxW));
    g_outputH = std::max(1, (int)std::lround(pxH));
    // Give LCL the real screen DPI so form scaling turns the logical LFM
    // layout into the same physical size while glyphs rasterise at 2x/3x.
    const int dpi = std::max(48, (int)std::lround(96.0 * density));
    setenv("LCL_WAYLAND_DPI", std::to_string(dpi).c_str(), 1);
    g_runtimeDir = filesDir + "/wl";
    mkdir(g_runtimeDir.c_str(), 0700);
    chmod(g_runtimeDir.c_str(), 0700);
    g_socketPath = g_runtimeDir + "/wayland-" + std::to_string((int)getpid());

    setenv("XDG_RUNTIME_DIR", g_runtimeDir.c_str(), 1);
    setenv("WAYLAND_DISPLAY", ("wayland-" + std::to_string((int)getpid())).c_str(), 1);
    setenv("XDG_SESSION_TYPE", "wayland", 1);
    setenv("TMPDIR", tempDir.c_str(), 1);
    setenv("LCL_WAYLAND_FONT_DIR", fontDir.c_str(), 1);
    // HOME and cwd were set by ApplyAppDirectories above (HOME=filesDir,
    // cwd=resourceDir/resfile); keep them as set.
    if (getenv("LCL_WL_TRACE") != nullptr) setenv("WAYLAND_DEBUG", "1", 1);

    WaylandServer* server = WaylandServer::GetInstance();
    if (!server->Start(g_socketPath, g_outputW, g_outputH, (float)density)) {
        StopInternal();
        return MakeString(env, "{\"ok\":false,\"error\":\"wayland start\"}");
    }
    uint64_t sid = strtoull(surfaceId.c_str(), nullptr, 10);
    if (!server->AttachWindow(1, sid, (int)std::lround(pxW), (int)std::lround(pxH),
                              (float)density)) {
        StopInternal();
        return MakeString(env, "{\"ok\":false,\"error\":\"attach primary\"}");
    }

    if (appArgs.size() > kAppArgsMaxBytes) {
        OH_LOG_WARN(LOG_APP,
                    "start: APP_ARGS exceeds %{public}zu bytes, ignored",
                    kAppArgsMaxBytes);
        appArgs.clear();
    }
    g_pascalLibName = appLib;
    g_pascalAppArgs = appArgs;
    g_pascalDone.store(false);
    g_pascalRunning.store(true);
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
    int prc = pthread_create(&g_pascalThread, &attr, [](void* p) -> void* {
        PascalThreadMain(p);
        return nullptr;
    }, nullptr);
    pthread_attr_destroy(&attr);
    if (prc != 0) {
        OH_LOG_ERROR(LOG_APP, "pthread_create failed %{public}d", prc);
        StopInternal();
        return MakeString(env, "{\"ok\":false,\"error\":\"pascal thread\"}");
    }
    pthread_detach(g_pascalThread);

    OH_LOG_INFO(LOG_APP, "started sid=%{public}s output=%{public}dx%{public}d dpi=%{public}d socket=%{public}s lib=lib%{public}s.so",
                surfaceId.c_str(), g_outputW, g_outputH, dpi, g_socketPath.c_str(),
                appLib.c_str());
    return MakeString(env, "{\"ok\":true}");
}

napi_value Stop(napi_env env, napi_callback_info) {
    OH_LOG_INFO(LOG_APP, "napi stop called");
    StopInternal();
    if (g_windowTsfn) {
        napi_release_threadsafe_function(g_windowTsfn, napi_tsfn_release);
        g_windowTsfn = nullptr;
    }
    ReleaseHostCommandTsfn();
    return Undefined(env);
}

napi_value Attach(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 5) return Undefined(env);
    uint32_t id = (uint32_t)GetInt(env, args[0]);
    std::string sidStr = GetString(env, args[1]);
    double pxW = GetDouble(env, args[2]);
    double pxH = GetDouble(env, args[3]);
    double density = GetDouble(env, args[4]);
    if (density <= 0.1) density = 1.0;
    uint64_t sid = strtoull(sidStr.c_str(), nullptr, 10);
    bool ok = WaylandServer::GetInstance()->AttachWindow(
        id, sid, (int)std::lround(pxW), (int)std::lround(pxH), (float)density);
    OH_LOG_INFO(LOG_APP, "attach id=%{public}u sid=%{public}s ok=%{public}d",
                id, sidStr.c_str(), ok ? 1 : 0);
    return Undefined(env);
}

napi_value Detach(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return Undefined(env);
    uint32_t id = (uint32_t)GetInt(env, args[0]);
    OH_LOG_INFO(LOG_APP, "detachWindow id=%{public}u", id);
    WaylandServer::GetInstance()->DetachWindow(id);
    return Undefined(env);
}

napi_value ResizeWindow(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 4) return Undefined(env);
    uint32_t id = (uint32_t)GetInt(env, args[0]);
    double pxW = GetDouble(env, args[1]);
    double pxH = GetDouble(env, args[2]);
    double density = GetDouble(env, args[3]);
    if (density <= 0.1) density = 1.0;
    WaylandServer* server = WaylandServer::GetInstance();
    if (id == 1) {
        server->SetOutputSize(std::max(1, (int)std::lround(pxW)),
                              std::max(1, (int)std::lround(pxH)),
                              (float)density);
    }
    server->ResizeWindow(id, (int)std::lround(pxW), (int)std::lround(pxH),
                         (float)density);
    return Undefined(env);
}

napi_value Focus(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return Undefined(env);
    WaylandServer::GetInstance()->FocusWindow((uint32_t)GetInt(env, args[0]));
    return Undefined(env);
}

napi_value CloseWindow(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return Undefined(env);
    uint32_t id = (uint32_t)GetInt(env, args[0]);
    OH_LOG_INFO(LOG_APP, "closeWindow id=%{public}u", id);
    WaylandServer::GetInstance()->SendWindowClosed(id);
    return Undefined(env);
}

napi_value DismissPopups(napi_env env, napi_callback_info) {
    WaylandServer::GetInstance()->DismissPopupsFromHost();
    return Undefined(env);
}

// setWindowMetrics(waylandId, generation, contentLeft, contentTop,
//                  contentWidth, contentHeight, workLeft, workTop,
//                  workWidth, workHeight, windowLeft, windowTop,
//                  windowWidth, windowHeight, displayWidth, displayHeight,
//                  maximized)
napi_value SetWindowMetrics(napi_env env, napi_callback_info info) {
    size_t argc = 17;
    napi_value args[17] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 17) {
        OH_LOG_WARN(LOG_APP, "setWindowMetrics: argc=%{public}zu", argc);
        return Undefined(env);
    }
    WlWindowMetrics m{};
    m.valid = 1;
    m.generation = GetInt(env, args[1]);
    m.content_left = GetInt(env, args[2]);
    m.content_top = GetInt(env, args[3]);
    m.content_width = GetInt(env, args[4]);
    m.content_height = GetInt(env, args[5]);
    m.work_left = GetInt(env, args[6]);
    m.work_top = GetInt(env, args[7]);
    m.work_width = GetInt(env, args[8]);
    m.work_height = GetInt(env, args[9]);
    m.window_left = GetInt(env, args[10]);
    m.window_top = GetInt(env, args[11]);
    m.window_width = GetInt(env, args[12]);
    m.window_height = GetInt(env, args[13]);
    m.display_width = GetInt(env, args[14]);
    m.display_height = GetInt(env, args[15]);
    m.maximized = GetInt(env, args[16]);
    uint32_t id = (uint32_t)GetInt(env, args[0]);
    {
        std::lock_guard<std::mutex> lk(g_windowMetricsMutex);
        g_windowMetrics[id] = m;
    }
    // The compositor needs the real display/work area for xdg_popup
    // positioner constraints.  OutputWidth() is the primary XComponent
    // size, which shrinks with the primary window and must not clamp a
    // popup owned by a maximized secondary window.
    WaylandServer::GetInstance()->SetHostScreenMetrics(
        id, m.content_left, m.content_top, m.work_left, m.work_top,
        m.work_width, m.work_height, m.display_width, m.display_height);
    return Undefined(env);
}

napi_value SetWindowEventCallback(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return Undefined(env);
    if (g_windowTsfn) {
        napi_release_threadsafe_function(g_windowTsfn, napi_tsfn_release);
        g_windowTsfn = nullptr;
    }
    napi_value name = nullptr;
    napi_create_string_utf8(env, "LCLWindowEvent", NAPI_AUTO_LENGTH, &name);
    napi_status st = napi_create_threadsafe_function(
        env, args[0], nullptr, name, 0, 1, nullptr, nullptr, nullptr,
        WindowEventTsfn, &g_windowTsfn);
    if (st != napi_ok) {
        OH_LOG_ERROR(LOG_APP, "create TSFN failed %{public}d", st);
        return Undefined(env);
    }
    WaylandServer::GetInstance()->SetWindowEventCallback([](const std::string& json) {
        if (!g_windowTsfn) return;
        char* copy = strdup(json.c_str());
        if (!copy) return;
        if (napi_call_threadsafe_function(g_windowTsfn, copy, napi_tsfn_nonblocking) != napi_ok) {
            free(copy);
        }
    });
    return Undefined(env);
}

// NAPI: print job result from ArkTS (PrintBridge.ets).  Builds a standalone
// print event envelope and pushes it into the system event queue; Pascal's
// WLSystemPump picks it up via take_event() and delivers it to
// TOHOSPrinter.OnPrintJobResult on the UI thread.
//   jobId: number (> 0), state: 'submitted' | 'succeed' | 'fail' | 'cancel' |
//   'block' | 'closed' | 'error', ok: boolean, error: string
napi_value PrintResult(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 4) return MakeBool(env, false);
    int64_t jobId = 0;
    if (napi_get_value_int64(env, args[0], &jobId) != napi_ok || jobId <= 0 ||
        jobId > 0x7fffffffLL) {
        return MakeBool(env, false);
    }
    std::string state = GetString(env, args[1]);
    bool ok = GetBool(env, args[2]);
    std::string error = TruncateUtf8(GetString(env, args[3]), 512);
    if (state.empty()) state = "unknown";
    if (state.size() > 32) state.resize(32);
    for (char& c : state) {
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) c = '_';
    }
    static int64_t seq = 0;
    ++seq;
    std::string json = "{\"v\":1,\"kind\":\"print\",\"seq\":";
    json += std::to_string(seq);
    json += ",\"id\":";
    json += std::to_string(jobId);
    json += ",\"ok\":";
    json += (ok ? "true" : "false");
    json += ",\"state\":\"";
    json += JsonEscape(state);
    json += "\",\"error\":\"";
    json += JsonEscape(error);
    json += "\"}";
    bool pushed = PushEvent("print", json);
    if (!pushed) {
        OH_LOG_WARN(LOG_APP, "printResult: queue full drop id=%{public}lld",
                    static_cast<long long>(jobId));
    }
    return MakeBool(env, pushed);
}

napi_value Pointer(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value args[6] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 6) return Undefined(env);
    uint32_t windowId = (uint32_t)GetInt(env, args[0]);
    int32_t action = GetInt(env, args[1]);
    double x = GetDouble(env, args[2]);
    double y = GetDouble(env, args[3]);
    int32_t button = GetInt(env, args[4]);
    double axis = GetDouble(env, args[5]);
    auto* server = WaylandServer::GetInstance();
    // ArkUI delivers pointer positions in vp; the Wayland surface (and the
    // LCL client) now works in physical pixels.
    const double density = server->WindowDensity(windowId);
    x *= density;
    y *= density;
    switch (action) {
        case 0:  // press
            server->PostPointerMotionFor(windowId, x, y);
            server->PostPointerButtonFor(windowId, button ? (uint32_t)button : 0x110, true);
            break;
        case 1:  // move
        case 3:  // hover
            server->PostPointerMotionFor(windowId, x, y);
            break;
        case 2:  // release
            server->PostPointerButtonFor(windowId, button ? (uint32_t)button : 0x110, false);
            break;
        case 4:  // leave
            server->PostPointerLeaveFor(windowId);
            break;
        case 5:  // wheel
            server->PostPointerAxisFor(windowId, axis);
            break;
        default:
            break;
    }
    return Undefined(env);
}

napi_value Key(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 4) return Undefined(env);
    uint32_t windowId = (uint32_t)GetInt(env, args[0]);
    uint32_t evdev = (uint32_t)GetInt(env, args[1]);
    bool pressed = GetBool(env, args[2]);
    uint32_t mods = (uint32_t)GetInt(env, args[3]);
    auto* server = WaylandServer::GetInstance();
    server->FocusWindow(windowId);
    server->PostModifiersFor(windowId, mods, 0, 0, 0);
    server->PostKeyFor(windowId, evdev, pressed);
    return Undefined(env);
}

napi_value ClearModifiers(napi_env env, napi_callback_info) {
    WaylandServer::GetInstance()->PostModifiersFor(1, 0, 0, 0, 0);
    return Undefined(env);
}

napi_value ImeCommit(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) return Undefined(env);
    uint32_t windowId = (uint32_t)GetInt(env, args[0]);
    std::string text = GetString(env, args[1]);
    if (!text.empty()) {
        WaylandServer::GetInstance()->PostImeCommit(windowId, text);
    }
    return Undefined(env);
}

napi_value ImeDelete(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 3) return Undefined(env);
    uint32_t windowId = (uint32_t)GetInt(env, args[0]);
    uint32_t before = (uint32_t)GetInt(env, args[1]);
    uint32_t after = (uint32_t)GetInt(env, args[2]);
    WaylandServer::GetInstance()->PostImeDelete(windowId, before, after);
    return Undefined(env);
}

napi_value Version(napi_env env, napi_callback_info) {
    return MakeString(env, "2");
}

// ── DnD helpers (JS/NAPI thread) ─────────────────────────────────────
bool IsSurfaceDndEnabled(uint32_t surfaceId) {
    if (surfaceId == 0) return false;
    std::lock_guard<std::mutex> lk(g_dndMutex);
    auto it = g_dndBySurface.find(surfaceId);
    return it != g_dndBySurface.end() && it->second;
}

// Minimal integer field reader for extraJson ({"surfaceId": 123, ...}).
bool ReadJsonUIntField(const std::string& s, const char* key, uint32_t* out) {
    if (out == nullptr || key == nullptr) return false;
    std::string needle = std::string("\"") + key + "\"";
    size_t p = s.find(needle);
    if (p == std::string::npos) return false;
    p += needle.size();
    while (p < s.size() && (s[p] == ' ' || s[p] == '\t' || s[p] == '\r' || s[p] == '\n')) ++p;
    if (p >= s.size() || s[p] != ':') return false;
    ++p;
    while (p < s.size() && (s[p] == ' ' || s[p] == '\t' || s[p] == '\r' || s[p] == '\n')) ++p;
    if (p >= s.size() || s[p] < '0' || s[p] > '9') return false;
    uint64_t v = 0;
    while (p < s.size() && s[p] >= '0' && s[p] <= '9') {
        v = v * 10 + (uint64_t)(s[p] - '0');
        if (v > 0xFFFFFFFFull) return false;
        ++p;
    }
    *out = (uint32_t)v;
    return true;
}

napi_value NotifyDragEvent(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {nullptr, nullptr, nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 5) return Undefined(env);
    uint32_t windowId = (uint32_t)GetInt(env, args[0]);
    int32_t kind = GetInt(env, args[1]);
    int32_t x = (int32_t)std::lround(GetDouble(env, args[2]));
    int32_t y = (int32_t)std::lround(GetDouble(env, args[3]));
    std::string summary = GetString(env, args[4]);
    if (summary.size() > kDragSummaryMaxBytes) return Undefined(env);
    uint32_t surfaceId = WaylandServer::GetInstance()->SurfaceIdForWindow(windowId);
    if (surfaceId == 0 || !IsSurfaceDndEnabled(surfaceId)) return Undefined(env);
    WlDragEventFn cb = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_eventMutex);
        cb = g_clientDragEvent;
    }
    if (cb != nullptr) cb(surfaceId, kind, x, y, summary.c_str());
    return Undefined(env);
}

napi_value NotifyDragDrop(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t packed = 0;
    if (argc >= 4) {
        uint32_t windowId = (uint32_t)GetInt(env, args[0]);
        int32_t x = (int32_t)std::lround(GetDouble(env, args[1]));
        int32_t y = (int32_t)std::lround(GetDouble(env, args[2]));
        std::string records = GetString(env, args[3]);
        uint32_t surfaceId = WaylandServer::GetInstance()->SurfaceIdForWindow(windowId);
        if (surfaceId != 0 && IsSurfaceDndEnabled(surfaceId) &&
            records.size() <= kDragDropMaxJsonBytes) {
            WlDragProcessDropFn cb = nullptr;
            {
                std::lock_guard<std::mutex> lk(g_eventMutex);
                cb = g_clientDragProcessDrop;
            }
            if (cb != nullptr) packed = cb(surfaceId, x, y, records.c_str());
        }
        OH_LOG_INFO(LOG_APP,
                    "notifyDragDrop: window=%{public}u surface=%{public}u bytes=%{public}zu packed=%{public}d",
                    windowId, surfaceId, records.size(), packed);
    }
    napi_value r = nullptr;
    napi_create_int32(env, packed, &r);
    return r;
}

napi_value NotifyDragEnd(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int64_t sid = 0;
    int32_t result = 2;
    if (argc >= 1) napi_get_value_int64(env, args[0], &sid);
    if (argc >= 2) napi_get_value_int32(env, args[1], &result);
    WlDragEndFn cb = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_eventMutex);
        cb = g_clientDragEnd;
    }
    if (cb != nullptr && sid > 0) cb(sid, result);
    OH_LOG_INFO(LOG_APP, "notifyDragEnd: sid=%{public}lld result=%{public}d",
                (long long)sid, result);
    return Undefined(env);
}

napi_value IsDndEnabled(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    uint32_t windowId = argc >= 1 ? (uint32_t)GetInt(env, args[0]) : 0;
    uint32_t surfaceId = WaylandServer::GetInstance()->SurfaceIdForWindow(windowId);
    return MakeBool(env, IsSurfaceDndEnabled(surfaceId));
}

// ArkTS DndStaging completion.  Fills the waiting wlhost_dnd_stage() entry.
napi_value NotifyDndStageResult(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) return MakeBool(env, false);
    int32_t reqId = GetInt(env, args[0]);
    std::string json = GetString(env, args[1]);
    if (reqId <= 0 || json.size() > kFileIoMaxJsonBytes) return MakeBool(env, false);
    bool found = false;
    {
        std::lock_guard<std::mutex> lk(g_dndStageMutex);
        if (!g_dndStageShutdown) {
            auto it = g_dndStageMap.find(reqId);
            if (it != g_dndStageMap.end()) {
                it->second.json = std::move(json);
                it->second.done = true;
                found = true;
            }
        }
    }
    if (found) g_dndStageCv.notify_all();
    return MakeBool(env, found);
}

}  // namespace

// ── DnD host-table entries (v6 reserved slots) ──────────────────────
extern "C" __attribute__((visibility("default")))
void HostSetDndEnabled(uint32_t surfaceId, int32_t enabled) {
    if (surfaceId == 0) return;
    {
        std::lock_guard<std::mutex> lk(g_dndMutex);
        g_dndBySurface[surfaceId] = (enabled != 0);
    }
    OH_LOG_INFO(LOG_APP, "set_dnd_enabled surface=%{public}u enabled=%{public}d",
                surfaceId, enabled ? 1 : 0);
}

extern "C" __attribute__((visibility("default")))
int64_t HostDragStart(const char* dataJson, const char* extraJson) {
    if (dataJson == nullptr || extraJson == nullptr) return 0;
    std::string data(dataJson);
    std::string extra(extraJson);
    if (data.empty() || data[0] != '{' || data.size() > kDragStartMaxJsonBytes) {
        OH_LOG_WARN(LOG_APP, "drag_start: bad/oversize data bytes=%{public}zu", data.size());
        return 0;
    }
    if (extra.size() > 16384) return 0;
    uint32_t surfaceId = 0;
    if (!ReadJsonUIntField(extra, "surfaceId", &surfaceId) || surfaceId == 0) {
        OH_LOG_WARN(LOG_APP, "drag_start: extraJson missing surfaceId");
        return 0;
    }
    uint32_t windowId = WaylandServer::GetInstance()->WindowIdForSurface(surfaceId);
    if (windowId == 0) {
        OH_LOG_WARN(LOG_APP, "drag_start: surface=%{public}u has no window", surfaceId);
        return 0;
    }
    int64_t sid = g_nextDragSession.fetch_add(1);
    HostCommand cmd;
    cmd.type = kHostCmdDragStart;
    cmd.sessionId = sid;
    cmd.windowId = (int32_t)windowId;
    cmd.payload = std::move(data);
    cmd.extra = std::move(extra);
    if (!PostHostCommand(std::move(cmd))) {
        OH_LOG_WARN(LOG_APP, "drag_start: post failed sid=%{public}lld", (long long)sid);
        return 0;
    }
    OH_LOG_INFO(LOG_APP, "drag_start: sid=%{public}lld surface=%{public}u window=%{public}u",
                (long long)sid, surfaceId, windowId);
    return sid;
}

// Standalone export (resolved via dlsym, like wlhost_print_submit) so the v6
// bridge layout stays unchanged.  Called on a Pascal staging worker thread:
// posts a HostCommand (type 7) to ArkTS and blocks until DndStaging replies
// via notifyDndStageResult(), or the 120 s timeout expires.  Returns a
// strdup'ed JSON object {"code":0|-2|-3,"errCode":...}; caller frees with
// libc free().
extern "C" __attribute__((visibility("default")))
char* wlhost_dnd_stage(int32_t reqId, const char* uri, const char* destJson) {
    auto errJson = [](int32_t code, int32_t errCode) {
        std::string s = "{\"code\":" + std::to_string(code) +
                        ",\"errCode\":" + std::to_string(errCode) + "}";
        return strdup(s.c_str());
    };
    if (reqId <= 0 || uri == nullptr || uri[0] == '\0' || destJson == nullptr) {
        return errJson(-2, 0);
    }
    std::string uriStr(uri);
    std::string destStr(destJson);
    if (uriStr.size() > 8192 || destStr.size() > 8192) return errJson(-2, 0);
    {
        std::lock_guard<std::mutex> lk(g_dndStageMutex);
        if (g_dndStageShutdown) return errJson(-2, 0);
        g_dndStageMap[reqId] = DndStagePending{};
    }
    HostCommand cmd;
    cmd.type = kHostCmdDndStage;
    cmd.reqId = reqId;
    cmd.payload = std::move(uriStr);
    cmd.extra = std::move(destStr);
    if (!PostHostCommand(std::move(cmd))) {
        std::lock_guard<std::mutex> lk(g_dndStageMutex);
        g_dndStageMap.erase(reqId);
        return errJson(-2, -4);
    }
    bool hasResult = false;
    std::string result;
    {
        std::unique_lock<std::mutex> lk(g_dndStageMutex);
        g_dndStageCv.wait_for(lk, std::chrono::milliseconds(kDndStageTimeoutMs), [&] {
            if (g_dndStageShutdown) return true;
            auto it = g_dndStageMap.find(reqId);
            return it == g_dndStageMap.end() || it->second.done;
        });
        auto it = g_dndStageMap.find(reqId);
        if (g_dndStageShutdown) {
            if (it != g_dndStageMap.end()) g_dndStageMap.erase(it);
            return errJson(-2, 0);
        }
        if (it != g_dndStageMap.end() && it->second.done) {
            hasResult = true;
            result = std::move(it->second.json);
            g_dndStageMap.erase(it);
        } else {
            if (it != g_dndStageMap.end()) g_dndStageMap.erase(it);
        }
    }
    if (!hasResult) {
        OH_LOG_WARN(LOG_APP, "dnd_stage: timeout req=%{public}d", reqId);
        return errJson(-3, 0);
    }
    return strdup(result.c_str());
}

// ── Host services: sandbox dirs and clipboard ────────────────────────
// These are the v3 host-table entries reserved for the sandbox / clipboard
// services.  They live outside the anonymous namespace so the addresses
// stored in WlHostApi have C linkage, matching the Pascal cdecl types.
extern "C" char* HostGetUserDir(int32_t dirType) {
    std::string out;
    if (dirType >= 10 && dirType <= 16) {
        out = ResolvePublicUserDir(dirType);
    } else {
        std::lock_guard<std::mutex> lk(g_sandboxMutex);
        switch (dirType) {
            case 0: out = g_sandboxPaths.files; break;
            case 1: out = g_sandboxPaths.cache; break;
            case 2: out = g_sandboxPaths.temp; break;
            case 3: out = g_sandboxPaths.resource; break;
            case 4: out = g_sandboxPaths.database; break;
            case 5: out = g_sandboxPaths.preferences; break;
            case 6: out = g_sandboxPaths.bundleCode; break;
            case 7: out = g_sandboxPaths.distributed; break;
            case 8: out = g_sandboxPaths.cloud; break;
            case 101:
            case 102: {
                out = g_sandboxPaths.files;
                if (out.empty()) {
                    const char* home = getenv("HOME");
                    if (home && home[0] != '\0') out = home;
                }
                if (!out.empty()) {
                    out += (dirType == 101) ? "/Downloads" : "/Documents";
                    mkdir(out.c_str(), 0755);   // best effort; parent exists
                }
                break;
            }
            default:
                out.clear();
                break;
        }
        if (out.empty() && dirType == 0) {
            const char* home = getenv("HOME");
            if (home && home[0] != '\0') out = home;
        }
    }
    if (out.empty()) {
        OH_LOG_WARN(LOG_APP, "get_user_dir: type=%{public}d unavailable", dirType);
        return nullptr;
    }
    OH_LOG_INFO(LOG_APP, "get_user_dir: type=%{public}d -> %{public}s",
                dirType, out.c_str());
    return strdup(out.c_str());   // Pascal frees with libc free
}

extern "C" int32_t HostClipboardSetText(const char* text) {
    if (!text) return -1;
    OH_Pasteboard* pb = OH_Pasteboard_Create();
    if (!pb) return -1;
    OH_UdmfData* data = OH_UdmfData_Create();
    OH_UdmfRecord* rec = OH_UdmfRecord_Create();
    OH_UdsPlainText* pt = OH_UdsPlainText_Create();
    int rc = -1;
    if (data && rec && pt) {
        if (OH_UdsPlainText_SetContent(pt, text) == 0 &&
            OH_UdmfRecord_AddPlainText(rec, pt) == 0 &&
            OH_UdmfData_AddRecord(data, rec) == 0) {
            rc = OH_Pasteboard_SetData(pb, data);
        }
    }
    if (pt) OH_UdsPlainText_Destroy(pt);
    if (rec) OH_UdmfRecord_Destroy(rec);
    if (data) OH_UdmfData_Destroy(data);
    if (pb) OH_Pasteboard_Destroy(pb);
    OH_LOG_INFO(LOG_APP, "clipboard_set: rc=%{public}d len=%{public}zu",
                rc, strlen(text));
    return rc;
}

extern "C" char* HostClipboardGetText(void) {
    OH_Pasteboard* pb = OH_Pasteboard_Create();
    if (!pb) return nullptr;
    int status = 0;
    OH_UdmfData* data = nullptr;
    for (int attempt = 0; attempt < 2; ++attempt) {
        if (data) {
            OH_UdmfData_Destroy(data);
            data = nullptr;
        }
        data = OH_Pasteboard_GetData(pb, &status);
        if (data && status == 0) break;
        usleep(50 * 1000);
    }
    char* out = nullptr;
    if (data && status == 0) out = ClipboardExtractText(data);
    if (data) OH_UdmfData_Destroy(data);
    if (pb) OH_Pasteboard_Destroy(pb);
    OH_LOG_INFO(LOG_APP, "clipboard_get: status=%{public}d len=%{public}d",
                status, out ? (int)strlen(out) : -1);
    return out;   // strdup, Pascal frees with libc free
}

// ── System file picker (host table slot show_file_picker) ────────────
// Called from the Pascal UI thread; never blocks.  The request is forwarded
// to ArkTS through the host command channel; FilePicker.ets later answers
// with notifyFilePickerResult() -> system event queue kind="picker".
extern "C" __attribute__((visibility("default")))
void HostShowFilePicker(int32_t reqId, int32_t pickerType, const char* optsJson) {
    if (reqId <= 0) return;
    const std::string opts =
        (optsJson != nullptr && optsJson[0] != '\0') ? optsJson : "{}";
    HostCommand cmd;
    cmd.type = kHostCmdFilePicker;
    cmd.reqId = reqId;
    cmd.x = pickerType;
    cmd.payload = opts;
    if (!PostHostCommand(std::move(cmd))) {
        OH_LOG_WARN(LOG_APP, "show_file_picker: post failed req=%{public}d type=%{public}d",
                    reqId, pickerType);
        PushEvent("picker", MakePickerErrorEnvelope(reqId, -2));
        return;
    }
    OH_LOG_INFO(LOG_APP, "show_file_picker: req=%{public}d type=%{public}d opts=%{public}s",
                reqId, pickerType, opts.c_str());
}

// ── File I/O (host table slot file_io) ───────────────────────────────
// Synchronous request/response used by Pascal TOHOSFileStream.  The calling
// (Pascal) thread inserts a pending entry, sends a host command to ArkTS and
// blocks on g_fileIoCv until NotifyFileIoResult() arrives from the JS thread
// or the 30 s timeout elapses.  The client callback is invoked on the caller's
// thread before returning so Pascal sees a normal synchronous return.
extern "C" __attribute__((visibility("default")))
void HostFileIo(int32_t reqId, int32_t op, int32_t arg,
                int64_t offset, int64_t length,
                const char* uri, const void* data, int32_t dataLen) {
    if (reqId <= 0) return;

    auto deliverError = [&](int32_t errCode) {
        const std::string json = "{\"code\":-2,\"errCode\":" +
            std::to_string(errCode) +
            ",\"handle\":0,\"n\":0,\"size\":-1}";
        WlFileIoResultFn cb = nullptr;
        {
            std::lock_guard<std::mutex> lk(g_eventMutex);
            cb = g_clientFileIoResult;
        }
        if (cb != nullptr) {
            cb(reqId, json.c_str(), nullptr, 0);
        }
    };

    if (dataLen < 0 || static_cast<size_t>(dataLen) > kFileIoMaxDataBytes ||
        (dataLen > 0 && data == nullptr)) {
        OH_LOG_WARN(LOG_APP, "file_io: bad data req=%{public}d op=%{public}d len=%{public}d",
                    reqId, op, dataLen);
        deliverError(-2);
        return;
    }

    {
        std::lock_guard<std::mutex> lk(g_fileIoMutex);
        if (g_fileIoShutdown) return;
        g_fileIoMap[reqId] = FileIoPending{};
    }

    HostCommand cmd;
    cmd.type = kHostCmdFileIo;
    cmd.reqId = reqId;
    cmd.x = op;
    cmd.y = arg;
    cmd.offset = offset;
    cmd.length = length;
    cmd.payload = (uri != nullptr) ? uri : "";
    if (dataLen > 0) {
        const uint8_t* bytes = static_cast<const uint8_t*>(data);
        cmd.data.assign(bytes, bytes + dataLen);
        cmd.hasData = true;
    }

    if (!PostHostCommand(std::move(cmd))) {
        bool shut = false;
        {
            std::lock_guard<std::mutex> lk(g_fileIoMutex);
            g_fileIoMap.erase(reqId);
            shut = g_fileIoShutdown;
        }
        if (!shut) {
            OH_LOG_WARN(LOG_APP, "file_io: post failed req=%{public}d op=%{public}d",
                        reqId, op);
            deliverError(-4);
        }
        return;
    }

    bool hasResult = false;
    bool aborted = false;
    bool timedOut = false;
    std::string resultJson;
    std::vector<uint8_t> resultData;
    {
        std::unique_lock<std::mutex> lk(g_fileIoMutex);
        g_fileIoCv.wait_for(lk, std::chrono::milliseconds(kFileIoTimeoutMs), [&] {
            if (g_fileIoShutdown) return true;
            auto it = g_fileIoMap.find(reqId);
            return it == g_fileIoMap.end() || it->second.done;
        });
        auto it = g_fileIoMap.find(reqId);
        if (g_fileIoShutdown) {
            aborted = true;
            if (it != g_fileIoMap.end()) g_fileIoMap.erase(it);
        } else if (it != g_fileIoMap.end() && it->second.done) {
            hasResult = true;
            resultJson = std::move(it->second.json);
            resultData = std::move(it->second.data);
            g_fileIoMap.erase(it);
        } else {
            timedOut = true;
            if (it != g_fileIoMap.end()) g_fileIoMap.erase(it);
        }
    }
    if (aborted) return;
    if (!hasResult) {
        if (timedOut) {
            OH_LOG_WARN(LOG_APP, "file_io: timeout req=%{public}d op=%{public}d",
                        reqId, op);
            deliverError(-3);
        }
        return;
    }

    WlFileIoResultFn cb = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_eventMutex);
        cb = g_clientFileIoResult;
    }
    if (cb != nullptr) {
        cb(reqId, resultJson.c_str(),
           resultData.empty() ? nullptr : resultData.data(),
           static_cast<int32_t>(resultData.size()));
    }
}

// ── Reverse bridge entry ─────────────────────────────────────────────
// liblclwayland.so opens libwlhost.so and calls this from RunMain/MainProc,
// before Application.Initialize.  The Pascal client passes its callback
// table and receives the host table, so libwlhost only ever resolves
// RunMain or MainProc in the Pascal library.
extern "C" __attribute__((visibility("default")))
int32_t lcl_bridge_init(int32_t version, const WlClientApi* clientApi,
                       WlHostApi* hostApi) {
    if (version != WL_BRIDGE_VERSION) {
        OH_LOG_ERROR(LOG_APP,
                     "lcl_bridge_init: version mismatch pascal=%{public}d expect=%{public}d",
                     version, WL_BRIDGE_VERSION);
        return -1;
    }
    if (clientApi == nullptr || clientApi->version != WL_BRIDGE_VERSION) {
        OH_LOG_ERROR(LOG_APP, "lcl_bridge_init: client table null or version mismatch");
        return -1;
    }
    if (clientApi->system_state_update == nullptr) {
        OH_LOG_ERROR(LOG_APP, "lcl_bridge_init: missing system_state_update callback");
        return -2;
    }
    if (hostApi == nullptr) {
        OH_LOG_ERROR(LOG_APP, "lcl_bridge_init: host table is null");
        return -2;
    }
    std::memset(hostApi, 0, sizeof(*hostApi));
    hostApi->version = WL_BRIDGE_VERSION;
    hostApi->request_window_resize =
        reinterpret_cast<void*>(&HostWindowResizeCallback);
    hostApi->request_window_decor =
        reinterpret_cast<void*>(&HostWindowDecorCallback);
    hostApi->get_window_metrics =
        reinterpret_cast<void*>(&HostGetWindowMetricsCallback);
    hostApi->get_user_dir =
        reinterpret_cast<void*>(&HostGetUserDir);
    hostApi->clipboard_set_text =
        reinterpret_cast<void*>(&HostClipboardSetText);
    hostApi->clipboard_get_text =
        reinterpret_cast<void*>(&HostClipboardGetText);
    hostApi->request_window_move =
        reinterpret_cast<void*>(&HostWindowMoveCallback);
    hostApi->lclfont_measure =
        reinterpret_cast<void*>(&LclFontMeasureComplex);
    hostApi->lclfont_render =
        reinterpret_cast<void*>(&LclFontRenderComplex);
    hostApi->lclfont_free =
        reinterpret_cast<void*>(&LclFontFreeBuffer);
    hostApi->lclfont_layout_create =
        reinterpret_cast<void*>(&LclFontLayoutCreate);
    hostApi->lclfont_layout_destroy =
        reinterpret_cast<void*>(&LclFontLayoutDestroy);
    hostApi->lclfont_layout_metrics =
        reinterpret_cast<void*>(&LclFontLayoutGetMetrics);
    hostApi->lclfont_layout_clusters =
        reinterpret_cast<void*>(&LclFontLayoutGetClusters);
    hostApi->lclfont_layout_lines =
        reinterpret_cast<void*>(&LclFontLayoutGetLines);
    hostApi->lclfont_layout_hittest =
        reinterpret_cast<void*>(&LclFontLayoutHitTest);
    hostApi->lclfont_layout_render =
        reinterpret_cast<void*>(&LclFontLayoutRender);
    hostApi->take_event =
        reinterpret_cast<void*>(&HostTakeEvent);
    hostApi->show_file_picker =
        reinterpret_cast<void*>(&HostShowFilePicker);
    hostApi->file_io =
        reinterpret_cast<void*>(&HostFileIo);
    hostApi->drag_start =
        reinterpret_cast<void*>(&HostDragStart);
    hostApi->set_dnd_enabled =
        reinterpret_cast<void*>(&HostSetDndEnabled);

    // Flush envelopes queued before the Pascal client connected.  Hold the
    // lock only to detach the queue and copy the callback pointer; invoke
    // the callback without the lock.  Envelopes arriving during the flush
    // enter the now-empty g_eventQueue and are pulled later via take_event.
    WlSystemStateUpdateFn updateFn = nullptr;
    std::deque<QueuedEvent> flushing;
    {
        std::lock_guard<std::mutex> lk(g_eventMutex);
        g_clientSystemStateUpdate =
            reinterpret_cast<WlSystemStateUpdateFn>(clientApi->system_state_update);
        g_clientFilePickerResult =
            reinterpret_cast<WlFilePickerResultFn>(clientApi->file_picker_result);
        g_clientFileIoResult =
            reinterpret_cast<WlFileIoResultFn>(clientApi->file_io_result);
        g_clientDragEvent =
            reinterpret_cast<WlDragEventFn>(clientApi->drag_event);
        g_clientDragProcessDrop =
            reinterpret_cast<WlDragProcessDropFn>(clientApi->drag_process_drop);
        g_clientDragEnd =
            reinterpret_cast<WlDragEndFn>(clientApi->drag_end);
        updateFn = g_clientSystemStateUpdate;
        flushing.swap(g_eventQueue);
        g_eventBytes = 0;
    }
    OH_LOG_INFO(LOG_APP,
                "lcl_bridge_init callbacks picker=%{public}d fileio=%{public}d drag=%{public}d/%{public}d/%{public}d",
                clientApi->file_picker_result != nullptr ? 1 : 0,
                clientApi->file_io_result != nullptr ? 1 : 0,
                clientApi->drag_event != nullptr ? 1 : 0,
                clientApi->drag_process_drop != nullptr ? 1 : 0,
                clientApi->drag_end != nullptr ? 1 : 0);
    if (updateFn != nullptr) {
        for (const QueuedEvent& ev : flushing) {
            updateFn(ev.json.c_str());
        }
    }
    OH_LOG_INFO(LOG_APP, "lcl_bridge_init OK (v%{public}d flushed=%{public}zu)",
                WL_BRIDGE_VERSION, flushing.size());
    return 0;
}

// Startup helper: keep the primary OHOS window at its current HAP rect while
// asking the Pascal/Wayland primary client to fit that content size.  The
// client's own startup resize was ignored by ArkTS; SetOutputSize() alone
// would skip the configure when the output size already matches the HAP rect,
// so force one configure in that case.
napi_value ConfigurePrimaryWindow(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 3) return Undefined(env);
    int w = std::max(1, (int)std::lround(GetDouble(env, args[0])));
    int h = std::max(1, (int)std::lround(GetDouble(env, args[1])));
    double density = GetDouble(env, args[2]);
    if (density <= 0.1) density = 1.0;
    WaylandServer* server = WaylandServer::GetInstance();
    const bool sizeChanged = (server->OutputWidth() != w || server->OutputHeight() != h);
    server->SetOutputSize(w, h, (float)density);
    server->ResizeWindow(1, w, h, (float)density);
    if (!sizeChanged) {
        auto st = server->FindToplevelShared(1);
        if (st && !st->isPopup && st->xdgToplevel && st->xdgSurface) {
            server->SendConfigureNow(st.get(), w, h, st->maximized);
        }
    }
    OH_LOG_INFO(LOG_APP, "configurePrimaryWindow %{public}dx%{public}d sizeChanged=%{public}d",
                w, h, sizeChanged ? 1 : 0);
    return Undefined(env);
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"attachWindow", nullptr, Attach, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"detachWindow", nullptr, Detach, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resizeWindow", nullptr, ResizeWindow, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"configurePrimaryWindow", nullptr, ConfigurePrimaryWindow, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"focusWindow", nullptr, Focus, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"closeWindow", nullptr, CloseWindow, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"dismissPopups", nullptr, DismissPopups, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setWindowMetrics", nullptr, SetWindowMetrics, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setSandboxPaths", nullptr, SetSandboxPaths, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setWindowEventCallback", nullptr, SetWindowEventCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pointer", nullptr, Pointer, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"key", nullptr, Key, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"clearModifiers", nullptr, ClearModifiers, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"imeCommit", nullptr, ImeCommit, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"imeDelete", nullptr, ImeDelete, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"version", nullptr, Version, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"notifySystemState", nullptr, NotifySystemState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setLaunchInfo", nullptr, SetLaunchInfo, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"printResult", nullptr, PrintResult, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setHostCommandCallback", nullptr, SetHostCommandCallback, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"notifyFilePickerResult", nullptr, NotifyFilePickerResult, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"notifyFileIoResult", nullptr, NotifyFileIoResult, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"notifyDragEvent", nullptr, NotifyDragEvent, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"notifyDragDrop", nullptr, NotifyDragDrop, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"notifyDragEnd", nullptr, NotifyDragEnd, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isDndEnabled", nullptr, IsDndEnabled, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"notifyDndStageResult", nullptr, NotifyDndStageResult, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module demoModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "wlhost",
    .nm_priv = ((void*)0),
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterWlhostModule(void) {
    napi_module_register(&demoModule);
}
