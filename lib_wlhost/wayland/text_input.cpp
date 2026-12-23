#include "wayland_server.h"

#include "text-input-unstable-v3-server-protocol.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>

#include <hilog/log.h>

#undef LOG_TAG
#define LOG_TAG "LCLTextInput"

// Server side of zwp_text_input_manager_v3.  The Pascal widgetset already
// implements the client half (enable/disable, surrounding text, cursor rect,
// preedit/commit).  This file only bridges that protocol to ArkTS:
//   client enable  -> {"type":"ime","action":"enable",...}
//   ArkTS insertText -> commit_string + done
//   ArkTS delete    -> delete_surrounding_text + done
struct TextInputState {
    wl_resource* resource = nullptr;
    ClientContext* ctx = nullptr;
    wl_resource* surface = nullptr;   // text-input focus, not keyboard focus
    bool enabled = false;

    // Double-buffered request state, applied on commit().
    bool pendingEnable = false;
    bool pendingDisable = false;
    bool hasContent = false;
    bool hasCursor = false;
    uint32_t hint = 0;
    uint32_t purpose = 0;
    int32_t cx = 0, cy = 0, cw = 0, ch = 0;

    bool pendingSurrounding = false;
    std::string pendingSurroundingText;
    int32_t pendingSurroundingCursor = 0;
    int32_t pendingSurroundingAnchor = 0;

    bool hasSurrounding = false;
    std::string surroundingText;
    int32_t surroundingCursor = 0;

    uint32_t serial = 0;
    int32_t emittedWindow = 0;        // window id last sent to ArkTS
};

namespace {

int32_t WindowIdForSurface(wl_resource* surface) {
    if (!surface) return 0;
    auto* st = WaylandServer::GetInstance()->FindToplevelBySurface(surface);
    return st ? static_cast<int32_t>(st->id) : 0;
}

// text-input-v3 lengths are UTF-8 bytes; OHOS InputMethodController reports
// deleteLeft/deleteRight lengths in characters.
int UTF8CharStart(const std::string& s, int pos) {
    if (pos <= 0) return 0;
    int p = std::min<int>(pos, static_cast<int>(s.size()));
    do {
        --p;
    } while (p > 0 && (static_cast<unsigned char>(s[p]) & 0xC0) == 0x80);
    return p;
}

int UTF8BytesForCharsBefore(const std::string& s, int cursor, int chars) {
    int p = std::min<int>(cursor, static_cast<int>(s.size()));
    const int end = p;
    for (int i = 0; i < chars && p > 0; ++i) p = UTF8CharStart(s, p);
    return std::max(0, end - p);
}

int UTF8BytesForCharsAfter(const std::string& s, int cursor, int chars) {
    int p = std::min<int>(cursor, static_cast<int>(s.size()));
    int q = p;
    for (int i = 0; i < chars && q < static_cast<int>(s.size()); ++i) {
        ++q;
        while (q < static_cast<int>(s.size()) &&
               (static_cast<unsigned char>(s[q]) & 0xC0) == 0x80) {
            ++q;
        }
    }
    return q - p;
}

void EmitEnable(TextInputState* ti) {
    if (!ti || !ti->resource) return;
    const int32_t id = WindowIdForSurface(ti->surface);
    if (id <= 0) {
        OH_LOG_WARN(LOG_APP, "ime enable without toplevel");
        return;
    }
    // The cursor rectangle arrives in physical surface pixels; ArkTS expects
    // vp and converts back with the display density.
    float d = WaylandServer::GetInstance()->WindowDensity(id);
    if (d <= 0.1f) d = 1.0f;
    const int vx = (int)std::lround(ti->cx / d);
    const int vy = (int)std::lround(ti->cy / d);
    const int vw = std::max(1, (int)std::lround(ti->cw / d));
    const int vh = std::max(1, (int)std::lround(ti->ch / d));
    char json[256];
    snprintf(json, sizeof(json),
             "{\"type\":\"ime\",\"action\":\"enable\",\"id\":%d,"
             "\"hint\":%u,\"purpose\":%u,"
             "\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d}",
             id, ti->hint, ti->purpose, vx, vy, vw, vh);
    OH_LOG_INFO(LOG_APP, "ime enable %{public}s", json);
    WaylandServer::GetInstance()->PostWindowEvent(json);
    ti->emittedWindow = id;
}

void EmitDisable(TextInputState* ti) {
    if (!ti) return;
    const int32_t id = ti->emittedWindow;
    ti->emittedWindow = 0;
    if (id <= 0) return;
    char json[128];
    snprintf(json, sizeof(json),
             "{\"type\":\"ime\",\"action\":\"disable\",\"id\":%d}", id);
    OH_LOG_INFO(LOG_APP, "ime disable %{public}s", json);
    WaylandServer::GetInstance()->PostWindowEvent(json);
}

void ti_destroy(wl_client*, wl_resource* r) {
    wl_resource_destroy(r);
}

void ti_destroyed(wl_resource* r) {
    auto* ti = static_cast<TextInputState*>(wl_resource_get_user_data(r));
    if (!ti) return;
    if (ti->ctx && ti->ctx->textInput == ti) ti->ctx->textInput = nullptr;
    // Use the cached window id: the wl_surface may already be gone here.
    ti->enabled = false;
    EmitDisable(ti);
    OH_LOG_INFO(LOG_APP, "text input destroyed");
    delete ti;
}

void ti_enable(wl_client*, wl_resource* r) {
    auto* ti = static_cast<TextInputState*>(wl_resource_get_user_data(r));
    if (!ti) return;
    ti->pendingEnable = true;
    ti->pendingDisable = false;
}

void ti_disable(wl_client*, wl_resource* r) {
    auto* ti = static_cast<TextInputState*>(wl_resource_get_user_data(r));
    if (!ti) return;
    ti->pendingDisable = true;
    ti->pendingEnable = false;
}

void ti_set_surrounding_text(wl_client*, wl_resource* r, const char* text,
                             int32_t cursor, int32_t anchor) {
    auto* ti = static_cast<TextInputState*>(wl_resource_get_user_data(r));
    if (!ti) return;
    ti->pendingSurrounding = true;
    ti->pendingSurroundingText = text ? text : "";
    ti->pendingSurroundingCursor = cursor;
    ti->pendingSurroundingAnchor = anchor;
}

void ti_set_text_change_cause(wl_client*, wl_resource*, uint32_t) {}

void ti_set_content_type(wl_client*, wl_resource* r, uint32_t hint,
                         uint32_t purpose) {
    auto* ti = static_cast<TextInputState*>(wl_resource_get_user_data(r));
    if (!ti) return;
    ti->hint = hint;
    ti->purpose = purpose;
    ti->hasContent = true;
}

void ti_set_cursor_rectangle(wl_client*, wl_resource* r, int32_t x, int32_t y,
                             int32_t width, int32_t height) {
    auto* ti = static_cast<TextInputState*>(wl_resource_get_user_data(r));
    if (!ti) return;
    ti->cx = x;
    ti->cy = y;
    ti->cw = width;
    ti->ch = height;
    ti->hasCursor = true;
}

void ti_commit(wl_client*, wl_resource* r) {
    auto* ti = static_cast<TextInputState*>(wl_resource_get_user_data(r));
    if (!ti) return;

    const bool wasEnabled = ti->enabled;
    bool justEnabled = false;
    if (ti->pendingEnable) {
        ti->enabled = true;
        ti->pendingEnable = false;
        ti->pendingDisable = false;
        justEnabled = !wasEnabled;
    } else if (ti->pendingDisable) {
        ti->enabled = false;
        ti->pendingDisable = false;
        ti->pendingEnable = false;
    }

    if (ti->pendingSurrounding) {
        ti->hasSurrounding = true;
        ti->surroundingText = ti->pendingSurroundingText;
        ti->surroundingCursor = ti->pendingSurroundingCursor;
        ti->pendingSurrounding = false;
    } else if (justEnabled) {
        ti->hasSurrounding = false;
        ti->surroundingText.clear();
        ti->surroundingCursor = 0;
    }

    // v3: all state is double-buffered and applied on commit.  Echo the
    // commit serial in done so the client can detect stale snapshots.
    ++ti->serial;
    zwp_text_input_v3_send_done(ti->resource, ti->serial);

    if (ti->enabled && !wasEnabled) {
        if (ti->surface) {
            EmitEnable(ti);
        } else {
            OH_LOG_WARN(LOG_APP, "ime enable before text-input.enter");
        }
    } else if (!ti->enabled && wasEnabled) {
        EmitDisable(ti);
    }
}

static const struct zwp_text_input_v3_interface kTextInputImpl = {
    .destroy = ti_destroy,
    .enable = ti_enable,
    .disable = ti_disable,
    .set_surrounding_text = ti_set_surrounding_text,
    .set_text_change_cause = ti_set_text_change_cause,
    .set_content_type = ti_set_content_type,
    .set_cursor_rectangle = ti_set_cursor_rectangle,
    .commit = ti_commit,
};

void manager_destroy(wl_client*, wl_resource* r) {
    wl_resource_destroy(r);
}

void manager_get_text_input(wl_client* client, wl_resource*, uint32_t id,
                            wl_resource* seat) {
    (void)seat;
    auto* server = WaylandServer::GetInstance();
    auto ctx = server->FindClientCtx(client);

    auto* ti = new TextInputState();
    ti->ctx = ctx.get();
    wl_resource* res = wl_resource_create(client, &zwp_text_input_v3_interface,
                                          1, id);
    if (!res) {
        delete ti;
        return;
    }
    ti->resource = res;
    wl_resource_set_implementation(res, &kTextInputImpl, ti, ti_destroyed);

    if (!ctx) {
        OH_LOG_WARN(LOG_APP, "get_text_input without client context");
        return;
    }
    if (ctx->textInput && ctx->textInput != ti) {
        // A client should only create one; replace defensively.
        wl_resource_destroy(ctx->textInput->resource);
    }
    ctx->textInput = ti;

    // If the keyboard focus already exists, send enter immediately so the
    // client may issue enable().
    if (ctx->kbFocus) {
        ti->surface = ctx->kbFocus;
        zwp_text_input_v3_send_enter(res, ctx->kbFocus);
    }
    OH_LOG_INFO(LOG_APP, "get_text_input id=%{public}u focus=%{public}d",
                id, ctx->kbFocus ? 1 : 0);
}

static const struct zwp_text_input_manager_v3_interface kManagerImpl = {
    .destroy = manager_destroy,
    .get_text_input = manager_get_text_input,
};

void manager_bind(wl_client* client, void*, uint32_t version, uint32_t id) {
    const uint32_t v = std::min<uint32_t>(version, 1);
    wl_resource* res = wl_resource_create(
        client, &zwp_text_input_manager_v3_interface, v, id);
    if (!res) return;
    wl_resource_set_implementation(res, &kManagerImpl, nullptr, nullptr);
    OH_LOG_INFO(LOG_APP, "zwp_text_input_manager_v3 bound");
}

}  // namespace

void RegisterTextInput(wl_display* display) {
    if (!display) return;
    wl_global_create(display, &zwp_text_input_manager_v3_interface, 1,
                     nullptr, manager_bind);
}

void TextInputFocusChanged(ClientContext* ctx, wl_resource* surface) {
    if (!ctx || !ctx->textInput) return;
    auto* ti = ctx->textInput;
    if (ti->surface == surface) return;

    wl_resource* old = ti->surface;
    if (ti->resource && old) {
        zwp_text_input_v3_send_leave(ti->resource, old);
    }
    if (ti->enabled) {
        ti->enabled = false;
        EmitDisable(ti);
    }
    ti->surface = surface;
    // The client must re-enable after text-input.enter; enable state from a
    // previous surface (or from before focus existed) is no longer valid.
    ti->enabled = false;
    if (ti->resource && surface) {
        zwp_text_input_v3_send_enter(ti->resource, surface);
    }
    OH_LOG_INFO(LOG_APP, "text input focus id=%{public}d",
                surface ? WindowIdForSurface(surface) : 0);
}

void TextInputForgetSurface(ClientContext* ctx, wl_resource* surface) {
    if (!ctx || !ctx->textInput) return;
    auto* ti = ctx->textInput;
    if (ti->surface != surface) return;
    if (ti->enabled) {
        ti->enabled = false;
        EmitDisable(ti);
    }
    ti->surface = nullptr;
}

void TextInputSendCommit(uint32_t windowId, const std::string& text) {
    if (text.empty()) return;
    auto* server = WaylandServer::GetInstance();
    auto tl = server->FindToplevelShared(windowId);
    if (!tl || !tl->surface) return;
    auto ctx = server->FindClientCtx(wl_resource_get_client(tl->surface));
    if (!ctx || !ctx->textInput) return;
    auto* ti = ctx->textInput;
    if (!ti->enabled || ti->surface != tl->surface || !ti->resource) {
        OH_LOG_WARN(LOG_APP, "ime commit ignored id=%{public}u enabled=%{public}d",
                    windowId, ti->enabled ? 1 : 0);
        return;
    }
    zwp_text_input_v3_send_commit_string(ti->resource, text.c_str());
    ++ti->serial;
    zwp_text_input_v3_send_done(ti->resource, ti->serial);
    if (ti->hasSurrounding) {
        int pos = std::min<int>(ti->surroundingCursor,
                                static_cast<int>(ti->surroundingText.size()));
        ti->surroundingText.insert(pos, text);
        ti->surroundingCursor = pos + static_cast<int>(text.size());
    }
    OH_LOG_INFO(LOG_APP, "ime commit id=%{public}u bytes=%{public}zu",
                windowId, text.size());
}

void TextInputSendDelete(uint32_t windowId, uint32_t before, uint32_t after) {
    auto* server = WaylandServer::GetInstance();
    auto tl = server->FindToplevelShared(windowId);
    if (!tl || !tl->surface) return;
    auto ctx = server->FindClientCtx(wl_resource_get_client(tl->surface));
    if (!ctx || !ctx->textInput) return;
    auto* ti = ctx->textInput;
    if (!ti->enabled || ti->surface != tl->surface || !ti->resource) return;
    // IME reports characters; the protocol expects UTF-8 bytes.  Use the
    // client's surrounding-text snapshot to convert.
    uint32_t beforeBytes = before;
    uint32_t afterBytes = after;
    if (ti->hasSurrounding) {
        beforeBytes = static_cast<uint32_t>(UTF8BytesForCharsBefore(
            ti->surroundingText, ti->surroundingCursor,
            static_cast<int>(before)));
        afterBytes = static_cast<uint32_t>(UTF8BytesForCharsAfter(
            ti->surroundingText, ti->surroundingCursor,
            static_cast<int>(after)));
    }
    zwp_text_input_v3_send_delete_surrounding_text(ti->resource, beforeBytes,
                                                   afterBytes);
    ++ti->serial;
    zwp_text_input_v3_send_done(ti->resource, ti->serial);
    if (ti->hasSurrounding) {
        const int len = static_cast<int>(ti->surroundingText.size());
        int start = std::max(0, ti->surroundingCursor - static_cast<int>(beforeBytes));
        int end = std::min(len, ti->surroundingCursor + static_cast<int>(afterBytes));
        if (start < end) ti->surroundingText.erase(start, end - start);
        ti->surroundingCursor = std::max(0, std::min(start, static_cast<int>(ti->surroundingText.size())));
    }
    OH_LOG_INFO(LOG_APP,
                "ime delete id=%{public}u chars=%{public}u/%{public}u bytes=%{public}u/%{public}u",
                windowId, before, after, beforeBytes, afterBytes);
}
