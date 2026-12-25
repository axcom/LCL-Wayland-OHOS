// Reverse bridge between liblclwayland.so (Pascal Wayland client) and
// libwlhost.so (OHOS host).
//
// Direction follows fpGUI's fp_bridge_init: the Pascal client opens
// libwlhost.so, looks up lcl_bridge_init and calls it, passing its own
// callback table and receiving the host table.  libwlhost therefore never
// dlsym()s a named Pascal setter; the host resolves RunMain (2 arguments)
// first, then falls back to MainProc (no arguments).
//
// Layout rules (same as FpBridgePascalApi / FpBridgeCppApi in libfp_bridge):
//   - 32-bit version first, then naturally aligned pointer fields;
//   - bump WL_BRIDGE_VERSION here and WL_BRIDGE_VERSION in
//     pascal/wayland/lcl_ohos_bridge.pas together whenever a
//     field is added, removed or reordered;
//   - untyped void* slots carry cdecl function addresses, cast by the
//     consuming side.  The version check, not the type system, guards the
//     pairing of the two libraries.

#pragma once
#include <cstddef>
#include <cstdint>

#define WL_BRIDGE_VERSION 6

// System state / want envelope push (v6).  The host invokes this only while
// handling lcl_bridge_init() to flush already queued envelopes; Pascal must
// copy the UTF-8 JSON during the call and must not call any host API.
typedef void (*WlSystemStateUpdateFn)(const char* json);
// Runtime pull (v6).  Returns a strdup'ed UTF-8 JSON envelope; the caller
// releases it with libc free().  Returns NULL when the queue is empty.
typedef char* (*WlTakeEventFn)(void);

// Drag-and-drop callbacks (v6 reserved slots, implemented by the DnD plan):
//   drag_event(surfaceId, kind, x, y, summaryJson)
//     kind 0 = enter, 1 = move, 2 = leave; x/y are surface-local physical px.
//   drag_process_drop(surfaceId, x, y, recordsJson) -> (accept << 8) | action
//     Called synchronously on the JS thread; the Pascal trampoline only copies
//     the payload into a bounded, thread-safe queue and returns immediately
//     (0x101 = accepted/copy).  LCL dispatch happens later on the UI thread.
//   drag_end(sessionId, result)
//     result 0 = failed, 1 = successful, 2 = canceled.
// Host side:
//   drag_start(dataJson, extraJson) -> sessionId (0 = failed)
//     extraJson must contain {"surfaceId": <client wl_surface id>, ...}.
//   set_dnd_enabled(surfaceId, enabled)
typedef void (*WlDragEventFn)(uint32_t surface_id, int32_t kind, int32_t x,
                              int32_t y, const char* summary_json);
typedef int32_t (*WlDragProcessDropFn)(uint32_t surface_id, int32_t x,
                                       int32_t y, const char* records_json);
typedef void (*WlDragEndFn)(int64_t session_id, int32_t result);
typedef int64_t (*WlDragStartFn)(const char* data_json, const char* extra_json);
typedef void (*WlSetDndEnabledFn)(uint32_t surface_id, int32_t enabled);

// Pascal -> host: callbacks the host may invoke.  v2 declares the full
// event table up front so later services (tray, picker, drag-and-drop)
// can be filled in without another ABI break.  Unused slots stay null;
// see docs/OHOS_Sandbox_Clipboard_Tray_Picker_DnD_Plan.md.
typedef struct {
    int32_t version;                 // offset 0
    void* tray_event;                // offset 8
    void* file_picker_result;        // offset 16
    void* file_io_result;            // offset 24
    void* drag_event;                // offset 32
    void* drag_process_drop;         // offset 40
    void* drag_end;                  // offset 48
    // void(*)(const char* json) — v6 system state / want push.
    void* system_state_update;       // offset 56
} WlClientApi;                       // sizeof == 64 (LP64)

// Host -> Pascal: functions the client may invoke.
typedef struct {
    int32_t version;                 // offset 0
    // void(*)(uint32_t surfaceId, int32_t width, int32_t height)
    void* request_window_resize;     // offset 8
    // void(*)(uint32_t surfaceId, int32_t decorFlags)
    // bit0 = csd, bit1 = maximize button not offered
    void* request_window_decor;      // offset 16
    // int32_t(*)(uint32_t surfaceId, WlWindowMetrics* out)
    void* get_window_metrics;        // offset 24
    // The remaining slots are reserved for the sandbox / clipboard /
    // tray / picker / drag-and-drop services.
    void* get_user_dir;              // offset 32
    void* clipboard_set_text;        // offset 40
    void* clipboard_get_text;        // offset 48
    void* tray_add;                  // offset 56
    void* tray_set_menu;             // offset 64
    void* tray_remove;               // offset 72
    void* show_file_picker;          // offset 80
    void* file_io;                   // offset 88
    void* drag_start;                // offset 96
    void* set_dnd_enabled;           // offset 104
    // void(*)(uint32_t surfaceId, int32_t left, int32_t top)
    void* request_window_move;       // offset 112
    // int32_t(*)(const char*, float, int32_t, int32_t, float*, float*, float*)
    void* lclfont_measure;           // offset 120
    // void*(*)(const char*, float, int32_t, int32_t, uint32_t, int32_t*, int32_t*, int32_t*, int32_t*)
    void* lclfont_render;            // offset 128
    // void(*)(void*)
    void* lclfont_free;              // offset 136
    // Phase 3 paragraph layout API (see lclfontshim.h).
    // void*(*)(const char*, float, int32_t, int32_t, float, int32_t, int32_t)
    void* lclfont_layout_create;     // offset 144
    // void(*)(void*)
    void* lclfont_layout_destroy;    // offset 152
    // int32_t(*)(void*, float*, float*, float*, float*, int32_t*)
    void* lclfont_layout_metrics;    // offset 160
    // LclFontCharBox*(*)(void*, int32_t*)
    void* lclfont_layout_clusters;   // offset 168
    // LclFontLineRange*(*)(void*, int32_t*)
    void* lclfont_layout_lines;      // offset 176
    // int32_t(*)(void*, float, float, int32_t*, int32_t*, int32_t*)
    void* lclfont_layout_hittest;    // offset 184
    // void*(*)(void*, int32_t*, int32_t*, int32_t*, int32_t*, float*, float*)
    void* lclfont_layout_render;     // offset 192
    // char*(*)(void) — v6 runtime take_event; caller frees with libc free().
    void* take_event;                // offset 200
} WlHostApi;                         // sizeof == 208 (LP64)

// Screen geometry of one Wayland window, in physical pixels.  The host
// derives it from the OHOS windowRect plus the XComponent Area
// globalPosition (the latter carries the status-bar inset when the
// window is maximized).  All rects are screen-relative.
typedef struct {
    int32_t valid;                   // 1 = fields are populated
    int32_t generation;              // bumped by the ArkTS reporter
    int32_t content_left;            // XComponent origin
    int32_t content_top;
    int32_t content_width;
    int32_t content_height;
    int32_t work_left;               // usable screen area (system bars out)
    int32_t work_top;
    int32_t work_width;
    int32_t work_height;
    int32_t window_left;             // OHOS windowRect
    int32_t window_top;
    int32_t window_width;
    int32_t window_height;
    int32_t display_width;           // full physical display (not output)
    int32_t display_height;
    int32_t maximized;               // WMS MAXIMIZE / FULL_SCREEN
} WlWindowMetrics;                   // sizeof == 68

static_assert(sizeof(WlClientApi) == 64, "WlClientApi layout changed");
static_assert(offsetof(WlClientApi, drag_end) == 48, "WlClientApi layout changed");
static_assert(offsetof(WlClientApi, system_state_update) == 56, "WlClientApi layout changed");
static_assert(sizeof(WlHostApi) == 208, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, request_window_resize) == 8, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, get_window_metrics) == 24, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, get_user_dir) == 32, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, show_file_picker) == 80, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, set_dnd_enabled) == 104, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, request_window_move) == 112, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_measure) == 120, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_render) == 128, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_free) == 136, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_layout_create) == 144, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_layout_destroy) == 152, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_layout_metrics) == 160, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_layout_clusters) == 168, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_layout_lines) == 176, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_layout_hittest) == 184, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, lclfont_layout_render) == 192, "WlHostApi layout changed");
static_assert(offsetof(WlHostApi, take_event) == 200, "WlHostApi layout changed");
static_assert(sizeof(WlWindowMetrics) == 68, "WlWindowMetrics layout changed");

#ifdef __cplusplus
extern "C" {
#endif

// Called once by the Pascal client from RunMain/MainProc, before
// Application.Initialize.
// Returns 0 on success, -1 on a version mismatch, -2 on a null table or
// missing required entry (v6 requires clientApi->system_state_update).
// Idempotent: a later call rewrites the table and flushes events that have
// not been delivered yet.
__attribute__((visibility("default")))
int32_t lcl_bridge_init(int32_t version, const WlClientApi* client_api,
                        WlHostApi* host_api);

#ifdef __cplusplus
}
#endif
