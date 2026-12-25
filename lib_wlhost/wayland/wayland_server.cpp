#include "wayland_server.h"

#include "egl_presenter.h"
#include "profile_util.h"
#include "shm_renderer.h"

#include <native_window/external_window.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <poll.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <hilog/log.h>

#undef LOG_TAG
#define LOG_TAG "LCLWayland"

extern "C" {
#ifndef MFD_CLOEXEC
#define MFD_CLOEXEC 0x0001
#endif
int memfd_create(const char* name, unsigned int flags);
void RegisterXdgShell(wl_display* display);
void RegisterDataDevice(wl_display* display);
}

namespace {

constexpr int kShadowReserve = 0;  // CSD margins live inside the window

void WaylandLogHandler(const char* fmt, va_list args) {
    char buf[1024];
    vsnprintf(buf, sizeof(buf), fmt, args);
    OH_LOG_ERROR(LOG_APP, "libwayland: %{public}s", buf);
}

std::string JsonEscape(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if ((unsigned char)c < 0x20) {
                    char buf[8];
                    snprintf(buf, sizeof(buf), "\\u%04x", (unsigned char)c);
                    out += buf;
                } else {
                    out += c;
                }
        }
    }
    return out;
}

struct RegionData {
    std::vector<Rect> rects;
};

struct ConfigureCtx {
    uint32_t id = 0;
    int w = 0;
    int h = 0;
    bool max = false;
};

struct PositionerData {
    int32_t w = 0, h = 0;
    int32_t ax = 0, ay = 0, aw = 0, ah = 0;
    uint32_t anchor = XDG_POSITIONER_ANCHOR_NONE;
    uint32_t gravity = XDG_POSITIONER_GRAVITY_NONE;
    uint32_t constraint = XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_NONE;
    int32_t ox = 0, oy = 0;
};

struct XdgSurfaceData {
    wl_resource* wlSurface = nullptr;
    wl_resource* xdgSurface = nullptr;
    std::shared_ptr<ToplevelState> state;
};

// A client may destroy its wl_callback proxy at any time (typically while a
// window closes).  The compositor keeps raw wl_resource pointers in the
// per-toplevel pending-present list and in the global present queue; without
// this hook, PresentIdle would send wl_callback.done on freed memory, which
// corrupts the connection and makes the client see "Wayland connection
// closed by server".
//
// Do not touch the SurfaceState stored in the resource user data here: the
// surface may already be gone (and SurfaceState freed) while the callback
// resource outlives it during client/display teardown.  Unlinking from the
// global queues is enough; callbacks still owned by a live surface are
// removed from SurfaceState::frameCallbacks in surface_resource_destroyed.
static void frame_callback_destroyed(wl_resource* r) {
    WaylandServer::GetInstance()->ForgetFrameCallback(r);
}

// The client may destroy a wl_buffer after we sent release; until then the
// resource normally outlives the lease.  This guard makes a premature destroy
// safe: the lease keeps the pointer but WithFrame/ReleaseIdle skip it.
static void buffer_resource_destroyed(wl_listener* listener, void*) {
    auto* d = reinterpret_cast<LeaseDestroyListener*>(listener);
    if (d->lease) d->lease->buffer = nullptr;
}

static void surface_resource_destroyed(wl_resource* r) {
    auto* s = static_cast<SurfaceState*>(wl_resource_get_user_data(r));
    if (!s) return;
    WaylandServer::GetInstance()->ForgetSurface(r);
    for (auto* cb : s->frameCallbacks) {
        // The surface resource is about to disappear and takes SurfaceState
        // with it; make sure a later callback destroy cannot dereference it.
        wl_resource_set_user_data(cb, nullptr);
        wl_resource_set_destructor(cb, nullptr);
        WaylandServer::GetInstance()->ForgetFrameCallback(cb);
    }
    s->frameCallbacks.clear();
    auto* self = WaylandServer::GetInstance();
    if (s->surface) {
        auto* st = self->FindToplevelBySurface(r);
        if (st) self->UnregisterToplevel(st->id);
    }
    delete s;
}

static void region_resource_destroyed(wl_resource* r) {
    delete static_cast<RegionData*>(wl_resource_get_user_data(r));
}

static void positioner_resource_destroyed(wl_resource* r) {
    delete static_cast<PositionerData*>(wl_resource_get_user_data(r));
}

static void xdg_surface_resource_destroyed(wl_resource* r) {
    auto* d = static_cast<XdgSurfaceData*>(wl_resource_get_user_data(r));
    if (!d) return;
    if (d->state) {
        if (d->state->xdgSurface == r) d->state->xdgSurface = nullptr;
        if (d->state->xdgToplevel) {
            wl_resource_set_user_data(d->state->xdgToplevel, nullptr);
        }
        WaylandServer::GetInstance()->UnregisterToplevel(d->state->id);
    }
    delete d;
}

static void touch_release(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

static const struct wl_surface_interface kSurfaceImpl = {
    .destroy = WaylandServer::surface_destroy,
    .attach = WaylandServer::surface_attach,
    .damage = WaylandServer::surface_damage,
    .frame = WaylandServer::surface_frame,
    .set_opaque_region = WaylandServer::surface_set_opaque_region,
    .set_input_region = WaylandServer::surface_set_input_region,
    .commit = WaylandServer::surface_commit,
    .set_buffer_transform = WaylandServer::surface_set_buffer_transform,
    .set_buffer_scale = WaylandServer::surface_set_buffer_scale,
    .damage_buffer = WaylandServer::surface_damage_buffer,
    .offset = WaylandServer::surface_offset,
};

static const struct wl_region_interface kRegionImpl = {
    .destroy = WaylandServer::region_destroy,
    .add = WaylandServer::region_add,
    .subtract = WaylandServer::region_subtract,
};

static const struct wl_compositor_interface kCompositorImpl = {
    .create_surface = WaylandServer::compositor_create_surface,
    .create_region = WaylandServer::compositor_create_region,
};

static const struct wl_seat_interface kSeatImpl = {
    .get_pointer = WaylandServer::seat_get_pointer,
    .get_keyboard = WaylandServer::seat_get_keyboard,
    .get_touch = WaylandServer::seat_get_touch,
    .release = WaylandServer::seat_release,
};

static const struct wl_keyboard_interface kKeyboardImpl = {
    .release = WaylandServer::keyboard_release,
};

static const struct wl_pointer_interface kPointerImpl = {
    .set_cursor = WaylandServer::pointer_set_cursor,
    .release = WaylandServer::pointer_release,
};

static const struct wl_output_interface kOutputImpl = {
    .release = WaylandServer::output_release,
};

static const struct wl_touch_interface kTouchImpl = {
    .release = touch_release,
};

static void OnWlClientCreated(wl_listener*, void* data) {
    WaylandServer::GetInstance()->GetOrCreateClientCtx(static_cast<wl_client*>(data));
}

static void OnWlClientDestroyed(wl_listener* listener, void*) {
    ClientContext* ctx = nullptr;
    ctx = wl_container_of(listener, ctx, destroyListener);
    if (!ctx) return;
    WaylandServer::GetInstance()->CleanupClient(ctx->client);
    WaylandServer::GetInstance()->EraseClientCtx(ctx->client);
}

}  // namespace

WaylandServer* WaylandServer::GetInstance() {
    static WaylandServer server;
    return &server;
}

bool WaylandServer::Start(const std::string& socketPath, int width, int height,
                          float density) {
    if (running_.load()) return true;
    outputW_ = std::max(1, width);
    outputH_ = std::max(1, height);
    if (density > 0.1f) outputDensity_.store(density);

    wl_log_set_handler_server(WaylandLogHandler);
    unlink(socketPath.c_str());
    display_ = wl_display_create();
    if (!display_) {
        OH_LOG_ERROR(LOG_APP, "wl_display_create failed");
        return false;
    }

    clientCreatedListener_.notify = OnWlClientCreated;
    wl_display_add_client_created_listener(display_, &clientCreatedListener_);

    auto slash = socketPath.find_last_of('/');
    std::string dir = (slash == std::string::npos) ? "/tmp" : socketPath.substr(0, slash);
    std::string name = (slash == std::string::npos) ? socketPath : socketPath.substr(slash + 1);
    socketPath_ = socketPath;
    setenv("XDG_RUNTIME_DIR", dir.c_str(), 1);
    if (wl_display_add_socket(display_, name.c_str()) != 0) {
        OH_LOG_ERROR(LOG_APP, "wl_display_add_socket(%{public}s) failed", name.c_str());
        wl_display_destroy(display_);
        display_ = nullptr;
        return false;
    }
    setenv("WAYLAND_DISPLAY", name.c_str(), 1);
    setenv("XDG_SESSION_TYPE", "wayland", 1);

    wl_global_create(display_, &wl_compositor_interface, 4, this, compositor_bind);
    wl_display_init_shm(display_);
    wl_global_create(display_, &wl_output_interface, 4, this, output_bind);
    wl_global_create(display_, &wl_seat_interface, 1, this, seat_bind);
    RegisterXdgShell(display_);
    RegisterDataDevice(display_);
    RegisterTextInput(display_);
    BuildKeymapFd();

    running_.store(true);
    loopThread_ = std::thread([this] { Loop(); });
    OH_LOG_INFO(LOG_APP, "started socket=%{public}s output=%{public}dx%{public}d density=%{public}.4f",
                socketPath_.c_str(), outputW_, outputH_, outputDensity_.load());
    return true;
}

void WaylandServer::Stop() {
    if (!running_.exchange(false)) return;
    if (display_) wl_display_terminate(display_);
    if (loopThread_.joinable()) loopThread_.join();

    // Stop every presenter before the clients/display disappear.  The GL
    // presenter may still be inside WithFrame reading a client wl_shm buffer;
    // destroying the display clients underneath it would unmap that memory.
    {
        std::vector<std::shared_ptr<WindowHost>> hosts;
        {
            std::lock_guard<std::mutex> lk(hostsMutex_);
            for (auto& kv : hosts_) hosts.push_back(kv.second);
            hosts_.clear();
        }
        for (auto& h : hosts) {
            if (h->renderer) h->renderer->Stop();
            if (h->window) OH_NativeWindow_DestroyNativeWindow(h->window);
        }
    }

    if (display_) {
        wl_display_destroy_clients(display_);
        wl_display_destroy(display_);
        display_ = nullptr;
    }
    // Every resource destroy listener has run by now, so the leases no longer
    // reference a live wl_buffer.  Drop the pool references that kept the shm
    // mappings alive for the renderer.
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        for (auto& kv : toplevels_) {
            for (auto& lease : kv.second->frames) {
                if (lease && lease->pool) wl_shm_pool_unref(lease->pool);
            }
            kv.second->frames.clear();
        }
        toplevels_.clear();
    }
    {
        std::lock_guard<std::mutex> lk(releaseMutex_);
        for (auto& lease : releaseQueue_) {
            if (lease && lease->pool) wl_shm_pool_unref(lease->pool);
        }
        releaseQueue_.clear();
    }
    {
        std::lock_guard<std::mutex> lk(clientsMutex_);
        clients_.clear();
    }
    {
        std::lock_guard<std::mutex> lk(seatMutex_);
        keyboards_.clear();
        pointers_.clear();
        outputs_.clear();
    }
    if (keymapFd_ >= 0) {
        close(keymapFd_);
        keymapFd_ = -1;
    }
    pointerFocus_ = nullptr;
    keyboardFocus_ = nullptr;
    pointerFocusState_ = nullptr;
    OH_LOG_INFO(LOG_APP, "stopped");
}

void WaylandServer::Loop() {
    wl_event_loop* loop = wl_display_get_event_loop(display_);
    int epfd = wl_event_loop_get_fd(loop);
    while (running_.load()) {
        struct pollfd pfd { epfd, POLLIN, 0 };
        poll(&pfd, 1, 20);
        std::lock_guard<std::recursive_mutex> guard(wlMutex_);
        wl_event_loop_dispatch(loop, 0);
        wl_display_flush_clients(display_);
    }
}

void WaylandServer::SetHostScreenMetrics(uint32_t id,
                                         int contentLeft, int contentTop,
                                         int workLeft, int workTop,
                                         int workWidth, int workHeight,
                                         int displayWidth, int displayHeight) {
    std::lock_guard<std::mutex> lk(hostScreenMutex_);
    if (workWidth > 0 && workHeight > 0) {
        hostWorkLeft_ = workLeft;
        hostWorkTop_ = workTop;
        hostWorkWidth_ = workWidth;
        hostWorkHeight_ = workHeight;
    }
    if (displayWidth > 0 && displayHeight > 0) {
        hostDisplayWidth_ = displayWidth;
        hostDisplayHeight_ = displayHeight;
        // Content origin is meaningful even when the window sits at 0,0.
        if (id != 0) hostContentOrigins_[id] = {contentLeft, contentTop};
    }
}

bool WaylandServer::GetHostWorkArea(int* left, int* top,
                                    int* width, int* height) const {
    std::lock_guard<std::mutex> lk(hostScreenMutex_);
    if (hostWorkWidth_ <= 0 || hostWorkHeight_ <= 0) return false;
    if (left) *left = hostWorkLeft_;
    if (top) *top = hostWorkTop_;
    if (width) *width = hostWorkWidth_;
    if (height) *height = hostWorkHeight_;
    return true;
}

bool WaylandServer::GetHostDisplaySize(int* width, int* height) const {
    std::lock_guard<std::mutex> lk(hostScreenMutex_);
    if (hostDisplayWidth_ <= 0 || hostDisplayHeight_ <= 0) return false;
    if (width) *width = hostDisplayWidth_;
    if (height) *height = hostDisplayHeight_;
    return true;
}

bool WaylandServer::GetHostContentOrigin(uint32_t id,
                                         int* left, int* top) const {
    std::lock_guard<std::mutex> lk(hostScreenMutex_);
    auto it = hostContentOrigins_.find(id);
    if (it == hostContentOrigins_.end()) return false;
    if (left) *left = it->second.first;
    if (top) *top = it->second.second;
    return true;
}

void WaylandServer::SetOutputSize(int w, int h, float density) {
    w = std::max(1, w);
    h = std::max(1, h);
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    float d = outputDensity_.load();
    if (density > 0.1f) {
        outputDensity_.store(density);
        d = density;
    }
    if (w == outputW_ && h == outputH_) return;
    outputW_ = w;
    outputH_ = h;
    // Physical pixels at 96*density DPI: the client renders 1:1.
    const double dpi = 96.0 * d;
    int mmW = dpi > 0 ? (int)std::lround(w * 25.4 / dpi) : (w * 254) / 960;
    int mmH = dpi > 0 ? (int)std::lround(h * 25.4 / dpi) : (h * 254) / 960;
    for (auto* out : outputs_) {
        uint32_t ver = wl_resource_get_version(out);
        wl_output_send_geometry(out, 0, 0, mmW, mmH, WL_OUTPUT_SUBPIXEL_UNKNOWN,
                                "OHOS", "XComponent", WL_OUTPUT_TRANSFORM_NORMAL);
        wl_output_send_mode(out, WL_OUTPUT_MODE_CURRENT | WL_OUTPUT_MODE_PREFERRED,
                            w, h, 60000);
        if (ver >= 2) wl_output_send_scale(out, 1);
        if (ver >= 4) {
            wl_output_send_name(out, "OHOS-0");
            wl_output_send_description(out, "OHOS XComponent");
        }
        if (ver >= 2) wl_output_send_done(out);
    }
    std::vector<std::shared_ptr<ToplevelState>> states;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        for (auto& kv : toplevels_) states.push_back(kv.second);
    }
    for (auto& st : states) {
        // The output describes the primary XComponent.  Only toplevel 1
        // is hosted there; dialogs and secondary main windows have their
        // own OHOS windows and are configured by ResizeWindow(id) or by
        // their own XComponent area changes.  Broadcasting here used to
        // resize every open dialog whenever the primary window changed.
        if (st->id != 1 || st->isPopup || !st->xdgToplevel) continue;
        int cw = st->maximized ? w : std::max(1, w - kShadowReserve);
        int ch = st->maximized ? h : std::max(1, h - kShadowReserve);
        SendConfigureNow(st.get(), cw, ch, st->maximized);
    }
    NotifyDirty();
}

void WaylandServer::RegisterToplevel(std::shared_ptr<ToplevelState> st) {
    const uint32_t topId = st->id;
    const bool isPopup = st->isPopup;
    bool pendingFound = false;
    bool pendingCsd = false;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        if (st->surface) {
            uint32_t surfaceId = wl_resource_get_id(st->surface);
            auto it = pendingCsd_.find(surfaceId);
            if (it != pendingCsd_.end()) {
                pendingCsd = it->second;
                st->csd.store(pendingCsd);
                pendingCsd_.erase(it);
                pendingFound = true;
            }
            auto mit = pendingNoMaximize_.find(surfaceId);
            if (mit != pendingNoMaximize_.end()) {
                st->noMaximize.store(mit->second);
                pendingNoMaximize_.erase(mit);
            }
        }
        toplevels_[topId] = std::move(st);
    }
    // The primary toplevel has no {"type":"create"} event (its OHOS window
    // already exists), so push the decor policy at registration time.  For
    // secondary windows the create JSON carries csd instead.
    if (pendingFound && !isPopup && topId == 1) {
        EmitWindowEvent("{\"type\":\"decor\",\"id\":1,\"csd\":" +
                        std::string(pendingCsd ? "true" : "false") + "}");
    }
}

void WaylandServer::UnregisterToplevel(uint32_t id) {
    std::shared_ptr<ToplevelState> victim;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        auto it = toplevels_.find(id);
        if (it == toplevels_.end()) return;
        if (it->second && it->second->surface) {
            uint32_t sid = wl_resource_get_id(it->second->surface);
            pendingSurfaceMoves_.erase(sid);
            pendingNoMaximize_.erase(sid);
        }
        victim = std::move(it->second);
        toplevels_.erase(it);
    }
    if (victim) {
        if (victim->createSent && id != 1) {
            EmitWindowEvent("{\"type\":\"destroy\",\"id\":" + std::to_string(id) + "}");
        }
        victim->surface = nullptr;
        victim->xdgSurface = nullptr;
        victim->xdgToplevel = nullptr;
        victim->xdgPopup = nullptr;
    }
    DetachWindow(id);
    if (victim) {
        std::deque<std::shared_ptr<FrameLease>> pending;
        {
            std::lock_guard<std::mutex> fl(victim->frameMutex);
            pending.swap(victim->frames);
        }
        for (auto& lease : pending) QueueBufferRelease(lease);
    }
    if (pointerFocusState_ == victim.get()) {
        pointerFocusState_ = nullptr;
        pointerFocus_ = nullptr;
    }
}

ToplevelState* WaylandServer::FindToplevel(uint32_t id) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    auto it = toplevels_.find(id);
    return it == toplevels_.end() ? nullptr : it->second.get();
}

std::shared_ptr<ToplevelState> WaylandServer::FindToplevelShared(uint32_t id) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    auto it = toplevels_.find(id);
    return it == toplevels_.end() ? nullptr : it->second;
}

ToplevelState* WaylandServer::FindToplevelBySurface(wl_resource* surface) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    for (auto& kv : toplevels_) {
        if (kv.second->surface == surface) return kv.second.get();
    }
    return nullptr;
}

uint32_t WaylandServer::WindowIdForSurface(uint32_t surfaceId) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    for (const auto& kv : toplevels_) {
        if (kv.second->surface &&
            wl_resource_get_id(kv.second->surface) == surfaceId) {
            return kv.first;
        }
    }
    return 0;
}

uint32_t WaylandServer::SurfaceIdForWindow(uint32_t windowId) {
    auto st = FindToplevelShared(windowId);
    if (!st || !st->surface) return 0;
    return wl_resource_get_id(st->surface);
}

ToplevelState* WaylandServer::FindToplevelByXdgSurface(wl_resource* xdgSurface) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    for (auto& kv : toplevels_) {
        if (kv.second->xdgSurface == xdgSurface) return kv.second.get();
    }
    return nullptr;
}

ToplevelState* WaylandServer::FindToplevelByToplevelRes(wl_resource* toplevel) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    for (auto& kv : toplevels_) {
        if (kv.second->xdgToplevel == toplevel) return kv.second.get();
    }
    return nullptr;
}

ToplevelState* WaylandServer::FindToplevelByPopupRes(wl_resource* popup) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    for (auto& kv : toplevels_) {
        if (kv.second->xdgPopup == popup) return kv.second.get();
    }
    return nullptr;
}

void WaylandServer::SendConfigureNow(ToplevelState* st, int w, int h, bool maximized) {
    if (!st || !st->xdgToplevel || !st->xdgSurface) return;
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    w = std::max(1, w);
    h = std::max(1, h);
    wl_array states;
    wl_array_init(&states);
    uint32_t* p = static_cast<uint32_t*>(wl_array_add(&states, sizeof(uint32_t)));
    if (p) *p = XDG_TOPLEVEL_STATE_ACTIVATED;
    if (maximized) {
        uint32_t* m = static_cast<uint32_t*>(wl_array_add(&states, sizeof(uint32_t)));
        if (m) *m = XDG_TOPLEVEL_STATE_MAXIMIZED;
    }
    xdg_toplevel_send_configure(st->xdgToplevel, w, h, &states);
    wl_array_release(&states);
    xdg_surface_send_configure(st->xdgSurface, wl_display_next_serial(display_));
    st->configured = true;
    st->evW = w;
    st->evH = h;
    // ResizeWindow is called from the ArkTS/UI thread, outside the Wayland
    // event-loop dispatch.  Without an explicit flush the configure can sit
    // in the server's outgoing buffer until some unrelated client event wakes
    // the loop; the client then keeps painting (and the presenter keeps
    // showing) the old size for many seconds after a maximize/restore.
    if (display_) wl_display_flush_clients(display_);
}

void WaylandServer::SendInitialConfigure(ToplevelState* st) {
    if (!st || st->isPopup) return;
    int w = st->maximized ? outputW_ : std::max(1, outputW_ - kShadowReserve);
    int h = st->maximized ? outputH_ : std::max(1, outputH_ - kShadowReserve);
    SendConfigureNow(st, w, h, st->maximized);
    OH_LOG_INFO(LOG_APP, "initial configure id=%{public}u %{public}dx%{public}d",
                st->id, w, h);
}

void WaylandServer::SendToplevelConfigure(uint32_t id, int w, int h, bool maximized) {
    auto* ctx = new ConfigureCtx{id, w, h, maximized};
    wl_event_loop* loop = wl_display_get_event_loop(display_);
    if (!loop) { delete ctx; return; }
    wl_event_loop_add_idle(loop, ConfigureIdle, ctx);
}

void WaylandServer::SendIdleConfigure(uint32_t id, int w, int h, bool maximized) {
    SendToplevelConfigure(id, w, h, maximized);
}

void WaylandServer::ConfigureIdle(void* data) {
    auto* ctx = static_cast<ConfigureCtx*>(data);
    if (!ctx) return;
    auto st = WaylandServer::GetInstance()->FindToplevelShared(ctx->id);
    if (st) WaylandServer::GetInstance()->SendConfigureNow(st.get(), ctx->w, ctx->h, ctx->max);
    delete ctx;
}

void WaylandServer::SetToplevelMaximized(uint32_t id, bool on) {
    auto st = FindToplevelShared(id);
    if (!st) return;
    // LCL calls ShowWindow(SW_SHOWNORMAL) on every form show.  Before the
    // window is first mapped this would otherwise inject a configure with the
    // primary output rectangle into a freshly created secondary window,
    // making its first commit (and the create event) use the wrong size.
    if (!st->mapped && st->maximized == on) return;
    st->maximized = on;
    // Drive the OHOS window for real; the client configure follows when the
    // WindowStage area changes.  The primary window is included so an
    // application-drawn title bar can maximize its bsNone form.
    if (!st->isPopup) {
        EmitWindowEvent("{\"type\":\"maximize\",\"id\":" + std::to_string(id) +
                        ",\"on\":" + (on ? "true" : "false") + "}");
    }
    // For the primary host the OHOS resize flows back through
    // windowSizeChange/SetOutputSize; configuring here would first apply the
    // old output size.  Secondary windows keep the direct configure.
    if (id == 1) return;
    int w = on ? outputW_ : std::max(1, outputW_ - kShadowReserve);
    int h = on ? outputH_ : std::max(1, outputH_ - kShadowReserve);
    SendConfigureNow(st.get(), w, h, on);
}

bool WaylandServer::WithFrame(uint32_t id, const FrameView& fn) {
    std::shared_ptr<ToplevelState> st;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        auto it = toplevels_.find(id);
        if (it == toplevels_.end()) return false;
        st = it->second;
    }
    if (!st || !st->mapped) return false;

    std::lock_guard<std::mutex> fl(st->frameMutex);
    if (st->frames.empty()) return false;

    // Normal queue length is one.  If a commit raced in, keep the newest
    // full frame and return the older (never presented) buffers.
    auto lease = st->frames.back();
    if (!lease || !lease->data) {
        st->frames.pop_back();
        if (lease) QueueBufferRelease(lease);
        return false;
    }
    bool forcedFull = false;
    while (st->frames.size() > 1) {
        auto old = st->frames.front();
        st->frames.pop_front();
        QueueBufferRelease(old);
        forcedFull = true;
    }
    if (forcedFull) lease->damage.full = true;

    FrameDamage damage = lease->damage;
    damage.full = damage.full || forcedFull;

    // upload from the pool mapping held by the lease.  The client may have
    // destroyed the wl_buffer already; the external pool ref keeps the data
    // mapped until QueueBufferRelease drops it.
    const bool ok = lease->width > 0 && lease->height > 0 &&
        lease->stride >= lease->width * 4 &&
        fn(lease->data, lease->width, lease->height, lease->stride, damage);

    if (!ok) {
        // Keep the lease and its damage so the next Present retries.  Never
        // release here: the client would be free to overwrite pixels that
        // have not reached the texture yet.
        return false;
    }

    st->frames.pop_back();
    QueueBufferRelease(lease);
    return true;
}

bool WaylandServer::HasQueuedFrame(uint32_t id) {
    std::shared_ptr<ToplevelState> st;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        auto it = toplevels_.find(id);
        if (it == toplevels_.end()) return false;
        st = it->second;
    }
    if (!st) return false;
    std::lock_guard<std::mutex> fl(st->frameMutex);
    return !st->frames.empty();
}

bool WaylandServer::SnapshotOne(uint32_t id, RenderSurface& out) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    auto it = toplevels_.find(id);
    if (it == toplevels_.end()) return false;
    auto& st = it->second;
    if (!st->mapped) return false;

    std::lock_guard<std::mutex> fl(st->frameMutex);
    if (st->frames.empty()) return false;

    while (st->frames.size() > 1) {
        auto old = st->frames.front();
        st->frames.pop_front();
        QueueBufferRelease(old);
    }
    auto lease = st->frames.back();
    if (!lease || !lease->data) {
        st->frames.pop_back();
        if (lease) QueueBufferRelease(lease);
        return false;
    }

    const int w = lease->width;
    const int h = lease->height;
    const int stride = lease->stride;
    if (w <= 0 || h <= 0 || stride < w * 4) {
        st->frames.pop_back();
        QueueBufferRelease(lease);
        return false;
    }
    out.pixels.resize((size_t)w * (size_t)h * 4u);

    const uint8_t* src = lease->data;
    for (int y = 0; y < h; ++y) {
        memcpy(out.pixels.data() + (size_t)y * (size_t)w * 4u,
               src + (size_t)y * (size_t)stride, (size_t)w * 4u);
    }

    out.id = st->id;
    out.isPopup = st->isPopup;
    out.w = w;
    out.h = h;
    // Per-window renderers always blit the surface at its own origin.
    out.x = 0;
    out.y = 0;

    st->frames.pop_back();
    QueueBufferRelease(lease);
    return true;
}

int32_t WaylandServer::WindowKindOf(const ToplevelState* st) const {
    if (!st) return 0;
    if (st->isPopup) return 2;
    if (st->id == 1) return 0;
    if (st->fixedSize || st->modal) return 1;
    return 0;
}

void WaylandServer::EmitWindowEvent(const std::string& json) {
    OH_LOG_INFO(LOG_APP, "windowEvent %{public}s", json.c_str());
    std::function<void(const std::string&)> cb;
    {
        std::lock_guard<std::mutex> lk(windowCbMutex_);
        cb = windowCb_;
    }
    if (cb) cb(json);
}

void WaylandServer::SetWindowEventCallback(std::function<void(const std::string&)> cb) {
    std::lock_guard<std::mutex> lk(windowCbMutex_);
    windowCb_ = std::move(cb);
}

void WaylandServer::PostWindowEvent(const std::string& json) {
    EmitWindowEvent(json);
}

void WaylandServer::RequestWindowMove(uint32_t id) {
    // The CSD title bar press already reached the client; hand the drag to
    // the OHOS window that hosts this Wayland toplevel.  ArkTS will either
    // use startMoving() or track the pointer with moveWindowToGlobal().
    EmitWindowEvent("{\"type\":\"move\",\"id\":" + std::to_string(id) + "}");
}

void WaylandServer::RequestWindowMinimize(uint32_t id) {
    // xdg_toplevel.set_minimized from the client (LCL WindowState or the
    // application-drawn title bar) -> OHOS Window.minimize().
    EmitWindowEvent("{\"type\":\"minimize\",\"id\":" + std::to_string(id) + "}");
}

void WaylandServer::SetToplevelCsdBySurface(uint32_t surfaceId, bool csd,
                                            bool noMaximize) {
    std::shared_ptr<ToplevelState> st;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        for (const auto& entry : toplevels_) {
            auto* cur = entry.second.get();
            if (cur && cur->surface &&
                wl_resource_get_id(cur->surface) == surfaceId) {
                st = entry.second;
                break;
            }
        }
        if (!st) {
            // The xdg_toplevel request may still be in the client's outgoing
            // buffer; RegisterToplevel consumes this and folds it into the
            // create event (secondary) or emits a decor event (primary).
            pendingCsd_[surfaceId] = csd;
            pendingNoMaximize_[surfaceId] = noMaximize;
        }
    }
    if (!st) {
        OH_LOG_INFO(LOG_APP,
                    "SetToplevelCsd surface=%{public}u pending csd=%{public}d noMax=%{public}d",
                    surfaceId, csd ? 1 : 0, noMaximize ? 1 : 0);
        return;
    }
    const bool changed = st->csd.exchange(csd) != csd;
    st->noMaximize.store(noMaximize);
    OH_LOG_INFO(LOG_APP,
                "SetToplevelCsd surface=%{public}u id=%{public}u csd=%{public}d noMax=%{public}d",
                surfaceId, st->id, csd ? 1 : 0, noMaximize ? 1 : 0);
    if (changed && !st->isPopup) {
        EmitWindowEvent("{\"type\":\"decor\",\"id\":" + std::to_string(st->id) +
                        ",\"csd\":" + (csd ? "true" : "false") + "}");
    }
}

void WaylandServer::RequestWindowModal(uint32_t id, bool on) {
    // A resizable TForm.ShowModal is a separate OHOS main window.  ArkTS
    // turns this into WindowStage.setWindowModal(), which gives it the same
    // application-wide modality as a fixed-size modal subwindow.
    EmitWindowEvent("{\"type\":\"modal\",\"id\":" + std::to_string(id) +
                    ",\"on\":" + (on ? "true" : "false") + "}");
}

void WaylandServer::RequestWindowResize(uint32_t id, int w, int h) {
    if (id == 0 || w <= 0 || h <= 0) return;
    OH_LOG_INFO(LOG_APP, "RequestWindowResize id=%{public}u %{public}dx%{public}d px",
                id, w, h);
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        auto it = toplevels_.find(id);
        // A maximize/restore cycle must keep the WMS-owned geometry.  The
        // LCL configure that follows maximize is applied with
        // ApplyingConfigure and must not bounce back as a resize request.
        if (it != toplevels_.end() && it->second && it->second->maximized) {
            return;
        }
    }
    // Send the resize request in physical pixels unchanged.  Converting to vp
    // here and multiplying back by density in ArkTS used to turn e.g.
    // 708x297 px into 352x148 vp -> 708x298 px, creating a spurious 1px host
    // resize that invalidated an already-presented startup frame.
    EmitWindowEvent("{\"type\":\"resize\",\"id\":" + std::to_string(id) +
                    ",\"w\":" + std::to_string(w) +
                    ",\"h\":" + std::to_string(h) +
                    ",\"px\":1}");
}

void WaylandServer::RequestWindowResizeBySurface(uint32_t surfaceId, int w,
                                                 int h) {
    uint32_t id = 0;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        for (const auto& entry : toplevels_) {
            auto* st = entry.second.get();
            if (st && st->surface &&
                wl_resource_get_id(st->surface) == surfaceId) {
                id = st->id;
                break;
            }
        }
    }
    OH_LOG_INFO(LOG_APP, "RequestWindowResizeBySurface surface=%{public}u id=%{public}u",
                surfaceId, id);
    if (id != 0) RequestWindowResize(id, w, h);
}

void WaylandServer::RequestWindowMoveBySurface(uint32_t surfaceId, int32_t left,
                                               int32_t top) {
    uint32_t id = 0;
    bool createSent = false;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        for (const auto& entry : toplevels_) {
            auto* st = entry.second.get();
            if (st && st->surface &&
                wl_resource_get_id(st->surface) == surfaceId) {
                id = st->id;
                createSent = st->createSent.load();
                break;
            }
        }
        // A dialog's SetBounds runs before its first commit, while the
        // xdg_toplevel may still sit in the client's outgoing buffer.  Keep
        // the target for MaybeSendWindowCreate so the OHOS subwindow is
        // created at the LCL position instead of the owner center.
        if (id != 1 && (id == 0 || !createSent)) {
            pendingSurfaceMoves_[surfaceId] = {left, top};
            OH_LOG_INFO(LOG_APP,
                        "pending move surface=%{public}u id=%{public}u %{public}d,%{public}d",
                        surfaceId, id, left, top);
            return;
        }
    }
    OH_LOG_INFO(LOG_APP, "host move request surface=%{public}u id=%{public}u %{public}d,%{public}d",
                surfaceId, id, left, top);
    EmitWindowEvent("{\"type\":\"move_abs\",\"id\":" + std::to_string(id) +
                    ",\"x\":" + std::to_string(left) +
                    ",\"y\":" + std::to_string(top) + "}");
}

void WaylandServer::MaybeSendWindowCreate(ToplevelState* st) {
    if (!st || st->id == 1 || st->createSent) return;
    if (st->w <= 0 || st->h <= 0) return;
    int reqLeft = 0, reqTop = 0;
    bool hasReq = false;
    {
        // Take the same lock as RequestWindowMoveBySurface: either the
        // pre-map target is already queued and consumed here, or the move
        // callback observes createSent and emits a normal move_abs.
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        st->createSent = true;
        if (st->surface) {
            auto it = pendingSurfaceMoves_.find(wl_resource_get_id(st->surface));
            if (it != pendingSurfaceMoves_.end()) {
                reqLeft = it->second.first;
                reqTop = it->second.second;
                hasReq = true;
                pendingSurfaceMoves_.erase(it);
            }
        }
    }
    const bool sub = st->isPopup || st->fixedSize;
    // LCL calls TCustomForm.Show before WidgetSet.ShowModal, so a modal
    // dialog's xdg_toplevel.parent is often Application.MainForm even when
    // the dialog was opened from a secondary main window.  Prefer the main
    // window under the pointer (the one the user just clicked); fall back to
    // keyboard focus, then the declared parent, then the primary window.
    ToplevelState* owner = st->parent;
    if (!st->isPopup && st->fixedSize) {
        auto mainOwner = [](ToplevelState* x) -> ToplevelState* {
            int guard = 0;
            while (x && (x->isPopup || x->fixedSize) && guard++ < 8)
                x = x->parent;
            return (x && !x->isPopup && !x->fixedSize) ? x : nullptr;
        };
        ToplevelState* pf = mainOwner(pointerFocusState_);
        ToplevelState* kf = mainOwner(FindToplevelBySurface(keyboardFocus_));
        if (pf == st) pf = nullptr;
        if (kf == st) kf = nullptr;
        if (pf == nullptr && kf != nullptr) pf = kf;
        owner = mainOwner(st->parent);
        if (owner == st) owner = nullptr;
        if (pf != nullptr) owner = pf;
        if (owner == nullptr) owner = FindToplevel(1);
        if (owner == st) owner = nullptr;
    }
    int rx = 0, ry = 0;
    if (st->isPopup) {
        rx = st->popupRelX;
        ry = st->popupRelY;
    } else if (st->fixedSize && owner) {
        rx = std::max(0, (owner->w - st->w) / 2);
        ry = std::max(0, (owner->h - st->h) / 2);
    }
    uint32_t parentId = 0;
    if (st->isPopup || !st->fixedSize)
        parentId = st->parent ? st->parent->id : (owner ? owner->id : 0);
    else
        parentId = owner ? owner->id : (st->parent ? st->parent->id : 0);
    // Wayland/LCL now use physical pixels; ArkTS window events stay in vp
    // (WindowRegistry / WindowChromeController / EntryAbility apply the display density).
    float d = owner ? WindowDensity(owner->id) : OutputDensity();
    if (d <= 0.1f) d = 1.0f;
    auto toVp = [d](int px) { return (int)std::lround(px / d); };
    std::string json = "{\"type\":\"create\",\"id\":" + std::to_string(st->id) +
        ",\"kind\":\"" + (sub ? "sub" : "main") + "\"" +
        ",\"parent\":" + std::to_string(parentId) +
        ",\"title\":\"" + JsonEscape(st->title) + "\"" +
        ",\"x\":" + std::to_string(toVp(rx)) + ",\"y\":" + std::to_string(toVp(ry)) +
        ",\"w\":" + std::to_string(toVp(st->w)) +
        ",\"h\":" + std::to_string(toVp(st->h)) +
        ",\"modal\":" + ((st->modal && !st->isPopup) ? "true" : "false") +
        ",\"popup\":" + (st->isPopup ? "true" : "false") +
        ",\"csd\":" + (st->csd.load() ? "true" : "false") +
        ",\"maximize\":" + (st->noMaximize.load() ? "false" : "true");
    if (hasReq && !st->isPopup) {
        // Physical-pixel LCL position, already in the content-origin space
        // used by ClientToScreen.  ArkTS creates the subwindow/float sub there
        // instead of at the owner-centered guess above.  Resizable secondary
        // toplevels can be hosted as float subwindows when
        // AppConfig.SECONDARY_WINDOW_USE_MAIN_ABILITY is false, so they need
        // the same pre-map position as fixed-size dialogs.
        json += ",\"absx\":" + std::to_string(reqLeft) +
                ",\"absy\":" + std::to_string(reqTop);
    }
    json += "}";
    OH_LOG_INFO(LOG_APP, "windowCreate %{public}s", json.c_str());
    EmitWindowEvent(json);
}

bool WaylandServer::AttachWindow(uint32_t id, uint64_t surfaceId, int pxW,
                                 int pxH, float density) {
    if (density <= 0.1f) density = 1.0f;
    if (pxW <= 0 || pxH <= 0) return false;
    {
        std::lock_guard<std::mutex> lk(hostsMutex_);
        auto it = hosts_.find(id);
        if (it != hosts_.end()) {
            auto& h = it->second;
            const bool sizeChanged = (h->pxW != pxW || h->pxH != pxH);
            h->pxW = pxW;
            h->pxH = pxH;
            h->density = density;
            if (sizeChanged) {
                ++h->sizeGen;
                h->lastFrameReadyGen = 0;
            }
            if (id == 1 && density > 0.1f) outputDensity_.store(density);
            if (h->renderer) h->renderer->SetSize(pxW, pxH);
            return true;
        }
    }
    // The Wayland state may not exist yet on the very first attach; allow a
    // host anyway so the surface can be created before the first commit.
    OHNativeWindow* win = nullptr;
    int rc = OH_NativeWindow_CreateNativeWindowFromSurfaceId(surfaceId, &win);
    if (rc != 0 || !win) {
        OH_LOG_ERROR(LOG_APP, "CreateNativeWindowFromSurfaceId(%{public}u) rc=%{public}d",
                     id, rc);
        return false;
    }
    int lw = std::max(1, pxW);
    int lh = std::max(1, pxH);

    // EGL presenter first (Phase 1): it removes the native buffer
    // request/mmap/memcpy/FlushBuffer round trip.  LCL still renders through
    // wl_shm; only the final presentation changes.  LCL_WL_RENDERER=shm
    // forces the legacy CPU path.
    const char* rendererMode = getenv("LCL_WL_RENDERER");
    const bool preferGl = !(rendererMode && strcmp(rendererMode, "shm") == 0);
    std::shared_ptr<WindowRenderer> renderer;
    if (preferGl) {
        auto gl = std::make_shared<EglPresenter>();
        if (gl->Start(win, lw, lh, id)) {
            renderer = gl;
        } else {
            OH_LOG_WARN(LOG_APP, "EGL presenter failed for id=%{public}u, falling back to shm",
                        id);
        }
    }
    if (!renderer) {
        auto shm = std::make_shared<ShmRenderer>();
        if (!shm->Start(win, lw, lh, id)) {
            OH_NativeWindow_DestroyNativeWindow(win);
            return false;
        }
        renderer = shm;
    }
    OH_LOG_INFO(LOG_APP, "renderer id=%{public}u backend=%{public}s",
                id, preferGl && std::dynamic_pointer_cast<EglPresenter>(renderer) ? "egl" : "shm");
    auto host = std::make_shared<WindowHost>();
    host->window = win;
    host->renderer = renderer;
    host->waylandId = id;
    host->pxW = pxW;
    host->pxH = pxH;
    host->density = density;
    host->sizeGen = 1;
    host->lastFrameReadyGen = 0;
    {
        std::lock_guard<std::mutex> lk(hostsMutex_);
        hosts_[id] = host;
    }
    if (id == 1 && density > 0.1f) outputDensity_.store(density);
    OH_LOG_INFO(LOG_APP, "attach window id=%{public}u sid=%{public}llu %{public}dx%{public}d density=%{public}.4f",
                id, (unsigned long long)surfaceId, lw, lh, density);
    return true;
}

float WaylandServer::WindowDensity(uint32_t id) {
    std::lock_guard<std::mutex> lk(hostsMutex_);
    auto it = hosts_.find(id);
    if (it != hosts_.end() && it->second && it->second->density > 0.1f) {
        return it->second->density;
    }
    return outputDensity_.load();
}

void WaylandServer::DetachWindow(uint32_t id) {
    std::shared_ptr<WindowHost> host;
    {
        std::lock_guard<std::mutex> lk(hostsMutex_);
        auto it = hosts_.find(id);
        if (it == hosts_.end()) return;
        host = it->second;
        hosts_.erase(it);
    }
    if (host->renderer) host->renderer->Stop();
    if (host->window) OH_NativeWindow_DestroyNativeWindow(host->window);
}

void WaylandServer::ResizeWindow(uint32_t id, int pxW, int pxH, float density) {
    if (density <= 0.1f) density = 1.0f;
    int lw = std::max(1, pxW);
    int lh = std::max(1, pxH);
    {
        std::lock_guard<std::mutex> lk(hostsMutex_);
        auto it = hosts_.find(id);
        if (it != hosts_.end()) {
            const bool sizeChanged = (it->second->pxW != pxW || it->second->pxH != pxH);
            it->second->pxW = pxW;
            it->second->pxH = pxH;
            it->second->density = density;
            if (sizeChanged) {
                ++it->second->sizeGen;
                it->second->lastFrameReadyGen = 0;
            }
            if (it->second->renderer) it->second->renderer->SetSize(lw, lh);
        }
    }
    if (id == 1) outputDensity_.store(density);
    // Secondary main windows follow the OHOS window size; the client will
    // repaint when it receives the configure.  Keep the primary's existing
    // resize path in napi_init (which also updates the output size).
    if (id != 1) {
        auto st = FindToplevelShared(id);
        if (st && !st->isPopup && st->xdgToplevel) {
            int cw = st->maximized ? lw : std::max(1, lw - kShadowReserve);
            int ch = st->maximized ? lh : std::max(1, lh - kShadowReserve);
            SendConfigureNow(st.get(), cw, ch, st->maximized);
        }
    }
}

void WaylandServer::FocusWindow(uint32_t id) {
    auto st = FindToplevelShared(id);
    if (!st || !st->surface) return;
    auto ctx = FindClientCtx(wl_resource_get_client(st->surface));
    if (ctx) SetKeyboardFocusForCtx(ctx, st->surface);
}

void WaylandServer::SendWindowClosed(uint32_t id) {
    // Called from ArkTS (UI thread) when an OHOS secondary window is closed.
    // Hold the compositor lock and flush so the close request reaches the
    // client even while the ability is being destroyed.
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    auto st = FindToplevelShared(id);
    if (!st) return;
    if (st->isPopup && st->xdgPopup) {
        xdg_popup_send_popup_done(st->xdgPopup);
    } else if (st->xdgToplevel) {
        xdg_toplevel_send_close(st->xdgToplevel);
    }
    if (display_) wl_display_flush_clients(display_);
}

void WaylandServer::PostAppExit() {
    // The Pascal application finished its main loop (the LCL main form was
    // closed).  Ask ArkTS to destroy the OHOS windows and end the ability.
    EmitWindowEvent("{\"type\":\"exit\"}");
}

ToplevelState* WaylandServer::HitTest(int x, int y, int* sx, int* sy) {
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    ToplevelState* best = nullptr;
    int bestLocalX = 0, bestLocalY = 0;
    for (auto& kv : toplevels_) {
        auto* st = kv.second.get();
        int lx = x - st->x;
        int ly = y - st->y;
        bool hit = false;
        if (st->mapped) {
            if (st->inputSet) {
                for (auto& r : st->inputRects) {
                    if (lx >= r.x && lx < r.x + r.w && ly >= r.y && ly < r.y + r.h) {
                        hit = true;
                        break;
                    }
                }
            } else if (st->geomValid) {
                hit = lx >= st->geomX && lx < st->geomX + st->geomW &&
                      ly >= st->geomY && ly < st->geomY + st->geomH;
            } else {
                hit = lx >= 0 && lx < st->w && ly >= 0 && ly < st->h;
            }
        }
        if (!hit) continue;
        // Z-order: popups sit above normal toplevels, and within each class
        // the most recently created window is on top. The main window is
        // created first, so dialogs (id > 1) cover it.
        bool candPopup = st->isPopup;
        bool bestPopup = (best != nullptr) && best->isPopup;
        bool take = (best == nullptr)
                 || (candPopup && !bestPopup)
                 || (candPopup == bestPopup && st->id >= best->id);
        if (take) {
            best = st;
            bestLocalX = lx;
            bestLocalY = ly;
        }
    }
    if (best) {
        if (sx) *sx = bestLocalX;
        if (sy) *sy = bestLocalY;
    }
    return best;
}

void WaylandServer::SetPointerFocus(ToplevelState* st, int sx, int sy, bool forceEnter) {
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    wl_resource* surf = st ? st->surface : nullptr;
    if (pointerFocus_ == surf && !forceEnter) {
        for (auto* p : pointers_) {
            wl_pointer_send_motion(p, (uint32_t)std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now().time_since_epoch()).count(),
                wl_fixed_from_double(sx), wl_fixed_from_double(sy));
        }
        return;
    }
    uint32_t serial = wl_display_next_serial(display_);
    if (pointerFocus_) {
        for (auto* p : pointers_) wl_pointer_send_leave(p, serial, pointerFocus_);
    }
    pointerFocus_ = surf;
    pointerFocusState_ = st;
    if (surf) {
        for (auto* p : pointers_) {
            wl_pointer_send_enter(p, serial, surf, wl_fixed_from_double(sx),
                                  wl_fixed_from_double(sy));
        }
    }
}

void WaylandServer::DispatchMotion(uint32_t targetId, double x, double y) {
    ToplevelState* st = FindToplevel(targetId);
    if (!st) {
        DispatchLeave(targetId);
        return;
    }
    SetPointerFocus(st, (int)x, (int)y, false);
}

void WaylandServer::DispatchLeave(uint32_t targetId) {
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    if (!pointerFocus_) return;
    if (targetId != 0) {
        ToplevelState* cur = pointerFocusState_;
        if (!cur || cur->id != targetId) return;
    }
    uint32_t serial = wl_display_next_serial(display_);
    for (auto* p : pointers_) wl_pointer_send_leave(p, serial, pointerFocus_);
    pointerFocus_ = nullptr;
    pointerFocusState_ = nullptr;
}

void WaylandServer::DismissPopups() {
    std::vector<std::shared_ptr<ToplevelState>> states;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        for (auto& kv : toplevels_) {
            if (kv.second->isPopup && kv.second->mapped) states.push_back(kv.second);
        }
    }
    for (auto& st : states) {
        if (st->xdgPopup) {
            xdg_popup_send_popup_done(st->xdgPopup);
            st->mapped = false;
            st->dirty.store(true);
        }
    }
    if (!states.empty()) NotifyDirty();
}

void WaylandServer::DismissPopupsFromHost() {
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    DismissPopups();
    if (display_) wl_display_flush_clients(display_);
}

void WaylandServer::DispatchButton(uint32_t targetId, uint32_t button, bool pressed) {
    ToplevelState* st = FindToplevel(targetId);
    if (!st) {
        if (pressed) DismissPopups();
        return;
    }
    if (pointerFocus_ != st->surface) {
        SetPointerFocus(st, 0, 0, true);
    }
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    uint32_t serial = wl_display_next_serial(display_);
    for (auto* p : pointers_) {
        wl_pointer_send_button(p, serial,
            (uint32_t)std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now().time_since_epoch()).count(),
            button, pressed ? WL_POINTER_BUTTON_STATE_PRESSED
                            : WL_POINTER_BUTTON_STATE_RELEASED);
        if (wl_resource_get_version(p) >= 5) wl_pointer_send_frame(p);
    }
}

void WaylandServer::DispatchAxis(uint32_t targetId, double value) {
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    if (!pointerFocus_) return;
    if (targetId != 0 && pointerFocusState_ && pointerFocusState_->id != targetId) return;
    uint32_t t = (uint32_t)std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
    for (auto* p : pointers_) {
        wl_pointer_send_axis(p, t, WL_POINTER_AXIS_VERTICAL_SCROLL,
                             wl_fixed_from_double(value));
        if (wl_resource_get_version(p) >= 5) wl_pointer_send_frame(p);
    }
}

void WaylandServer::DispatchKey(uint32_t targetId, uint32_t evdev, bool pressed) {
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    if (!keyboardFocus_) return;
    auto kbs = KeyboardsForClient(wl_resource_get_client(keyboardFocus_));
    uint32_t serial = wl_display_next_serial(display_);
    uint32_t t = (uint32_t)std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
    for (auto* k : kbs) {
        wl_keyboard_send_key(k, serial, t, evdev,
                             pressed ? WL_KEYBOARD_KEY_STATE_PRESSED
                                     : WL_KEYBOARD_KEY_STATE_RELEASED);
    }
}

void WaylandServer::DispatchModifiers(uint32_t targetId, uint32_t d, uint32_t l,
                                      uint32_t lk, uint32_t g) {
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    if (!keyboardFocus_) return;
    auto kbs = KeyboardsForClient(wl_resource_get_client(keyboardFocus_));
    uint32_t serial = wl_display_next_serial(display_);
    for (auto* k : kbs) wl_keyboard_send_modifiers(k, serial, d, l, lk, g);
}

void WaylandServer::DispatchImeCommit(uint32_t targetId, const std::string& text) {
    TextInputSendCommit(targetId, text);
}

void WaylandServer::DispatchImeDelete(uint32_t targetId, uint32_t before,
                                      uint32_t after) {
    TextInputSendDelete(targetId, before, after);
}

void WaylandServer::EnqueueInput(const InputEvent& ev) {
    // NAPI input can arrive after the UIAbility destroyed the window and
    // Stop() has already torn the display down.  Touching libwayland then
    // dereferences a null display (wl_display_get_event_loop).
    if (!running_.load() || display_ == nullptr) return;
    {
        std::lock_guard<std::mutex> lk(inputMutex_);
        if (inputQueue_.size() > 512) {
            // Drop motion under pressure, never keys/buttons.
            if (ev.kind == InputEvent::Motion) return;
            inputQueue_.pop_front();
        }
        inputQueue_.push_back(ev);
    }
    if (!inputIdleQueued_.exchange(true)) {
        wl_event_loop* loop = wl_display_get_event_loop(display_);
        if (loop) wl_event_loop_add_idle(loop, InputIdle, this);
    }
}

void WaylandServer::InputIdle(void* data) {
    auto* self = static_cast<WaylandServer*>(data);
    self->inputIdleQueued_.store(false);
    self->DrainInput();
}

void WaylandServer::DrainInput() {
    std::deque<InputEvent> q;
    {
        std::lock_guard<std::mutex> lk(inputMutex_);
        q.swap(inputQueue_);
    }
    for (auto& ev : q) {
        switch (ev.kind) {
            case InputEvent::Motion:
                DispatchMotion(ev.targetId, ev.x, ev.y);
                break;
            case InputEvent::Button:
                DispatchButton(ev.targetId, ev.button, ev.pressed);
                break;
            case InputEvent::Axis:
                DispatchAxis(ev.targetId, ev.value);
                break;
            case InputEvent::Leave:
                DispatchLeave(ev.targetId);
                break;
            case InputEvent::Key:
                DispatchKey(ev.targetId, ev.key, ev.pressed);
                break;
            case InputEvent::Modifiers:
                DispatchModifiers(ev.targetId, ev.depressed, ev.latched,
                                  ev.locked, ev.group);
                break;
            case InputEvent::ImeCommit:
                DispatchImeCommit(ev.targetId, ev.text);
                break;
            case InputEvent::ImeDelete:
                DispatchImeDelete(ev.targetId, ev.before, ev.after);
                break;
        }
    }
    {
        std::lock_guard<std::mutex> lk(inputMutex_);
        if (!inputQueue_.empty() && !inputIdleQueued_.exchange(true)) {
            wl_event_loop* loop = wl_display_get_event_loop(display_);
            if (loop) wl_event_loop_add_idle(loop, InputIdle, this);
        }
    }
}

void WaylandServer::PostPointerMotionFor(uint32_t id, double x, double y) {
    InputEvent ev{}; ev.kind = InputEvent::Motion; ev.targetId = id;
    ev.x = x; ev.y = y; EnqueueInput(ev);
}
void WaylandServer::PostPointerButtonFor(uint32_t id, uint32_t button, bool pressed) {
    InputEvent ev{}; ev.kind = InputEvent::Button; ev.targetId = id;
    ev.button = button; ev.pressed = pressed; EnqueueInput(ev);
}
void WaylandServer::PostPointerAxisFor(uint32_t id, double value) {
    InputEvent ev{}; ev.kind = InputEvent::Axis; ev.targetId = id;
    ev.value = value; EnqueueInput(ev);
}
void WaylandServer::PostPointerLeaveFor(uint32_t id) {
    InputEvent ev{}; ev.kind = InputEvent::Leave; ev.targetId = id; EnqueueInput(ev);
}
void WaylandServer::PostKeyFor(uint32_t id, uint32_t evdev, bool pressed) {
    InputEvent ev{}; ev.kind = InputEvent::Key; ev.targetId = id;
    ev.key = evdev; ev.pressed = pressed; EnqueueInput(ev);
}
void WaylandServer::PostModifiersFor(uint32_t id, uint32_t d, uint32_t l,
                                     uint32_t lk, uint32_t g) {
    InputEvent ev{}; ev.kind = InputEvent::Modifiers; ev.targetId = id;
    ev.depressed = d; ev.latched = l; ev.locked = lk; ev.group = g;
    EnqueueInput(ev);
}

void WaylandServer::PostImeCommit(uint32_t id, const std::string& text) {
    InputEvent ev{}; ev.kind = InputEvent::ImeCommit; ev.targetId = id;
    ev.text = text;
    EnqueueInput(ev);
}

void WaylandServer::PostImeDelete(uint32_t id, uint32_t before, uint32_t after) {
    InputEvent ev{}; ev.kind = InputEvent::ImeDelete; ev.targetId = id;
    ev.before = before; ev.after = after;
    EnqueueInput(ev);
}

void WaylandServer::PostPointerMotion(double x, double y) { PostPointerMotionFor(1, x, y); }
void WaylandServer::PostPointerButton(uint32_t button, bool pressed) { PostPointerButtonFor(1, button, pressed); }
void WaylandServer::PostPointerAxis(double value) { PostPointerAxisFor(1, value); }
void WaylandServer::PostPointerLeave() { PostPointerLeaveFor(1); }
void WaylandServer::PostKey(uint32_t evdev, bool pressed) { PostKeyFor(1, evdev, pressed); }
void WaylandServer::PostModifiers(uint32_t d, uint32_t l, uint32_t lk, uint32_t g) {
    PostModifiersFor(1, d, l, lk, g);
}

void WaylandServer::SendCloseAll() {
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    std::lock_guard<std::mutex> lk(toplevelsMutex_);
    for (auto& kv : toplevels_) {
        auto& st = kv.second;
        if (!st->isPopup && st->xdgToplevel) xdg_toplevel_send_close(st->xdgToplevel);
    }
    if (display_) wl_display_flush_clients(display_);
}

void WaylandServer::SetDirtyCallback(std::function<void()> cb) {
    std::lock_guard<std::mutex> lk(dirtyCbMutex_);
    dirtyCb_ = std::move(cb);
}

void WaylandServer::NotifyDirty() {
    std::vector<std::shared_ptr<WindowHost>> hosts;
    {
        std::lock_guard<std::mutex> lk(hostsMutex_);
        for (auto& kv : hosts_) hosts.push_back(kv.second);
    }
    for (auto& h : hosts) {
        if (h->renderer) h->renderer->NotifyDirty();
    }
    std::function<void()> cb;
    {
        std::lock_guard<std::mutex> lk(dirtyCbMutex_);
        cb = dirtyCb_;
    }
    if (cb) cb();
}

void WaylandServer::ForgetFrameCallback(wl_resource* cb) {
    if (!cb) return;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        for (auto& kv : toplevels_) {
            auto& st = kv.second;
            std::lock_guard<std::mutex> fl(st->frameMutex);
            auto it = std::find(st->pendingPresent.begin(), st->pendingPresent.end(), cb);
            if (it != st->pendingPresent.end()) st->pendingPresent.erase(it);
        }
    }
    {
        std::lock_guard<std::mutex> lk(presentMutex_);
        auto it = std::find(presentCallbacks_.begin(), presentCallbacks_.end(), cb);
        if (it != presentCallbacks_.end()) presentCallbacks_.erase(it);
    }
}

void WaylandServer::NotifyFramePresented(uint32_t id, int frameW, int frameH) {
    if (id == 0 || frameW <= 0 || frameH <= 0) return;
    int gen = 0;
    {
        std::lock_guard<std::mutex> lk(hostsMutex_);
        auto it = hosts_.find(id);
        if (it == hosts_.end() || !it->second) return;
        WindowHost& host = *it->second;
        // Different OHOS/EGL paths can round the window vs the client buffer
        // by one pixel (e.g. a 279px child window receiving a 280px buffer).
        // Accept a small tolerance; a stale-size frame after a real resize is
        // far outside this range and stays rejected.
        if (std::abs(frameW - host.pxW) > 2 || std::abs(frameH - host.pxH) > 2) {
            static std::atomic<int> s_mismatch{0};
            if (s_mismatch.fetch_add(1) < 16) {
                OH_LOG_INFO(LOG_APP,
                            "frameReady size mismatch id=%{public}u frame=%{public}dx%{public}d host=%{public}dx%{public}d",
                            id, frameW, frameH, host.pxW, host.pxH);
            }
            return;
        }
        if (host.lastFrameReadyGen == (uint64_t)host.sizeGen) return;
        host.lastFrameReadyGen = (uint64_t)host.sizeGen;
        gen = host.sizeGen;
    }
    OH_LOG_INFO(LOG_APP, "frameReady id=%{public}u %{public}dx%{public}d gen=%{public}d",
                id, frameW, frameH, gen);
    EmitWindowEvent("{\"type\":\"frameReady\",\"id\":" + std::to_string(id) +
                    ",\"w\":" + std::to_string(frameW) +
                    ",\"h\":" + std::to_string(frameH) +
                    ",\"gen\":" + std::to_string(gen) + "}");
}

void WaylandServer::NotifyPresentedFor(uint32_t id) {
    std::vector<wl_resource*> callbacks;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        auto it = toplevels_.find(id);
        if (it != toplevels_.end()) {
            auto& st = it->second;
            std::lock_guard<std::mutex> fl(st->frameMutex);
            for (auto* cb : st->pendingPresent) callbacks.push_back(cb);
            st->pendingPresent.clear();
        }
    }
    if (callbacks.empty()) return;
    {
        std::lock_guard<std::mutex> lk(presentMutex_);
        for (auto* cb : callbacks) presentCallbacks_.push_back(cb);
    }
    if (!presentIdleQueued_.exchange(true)) {
        wl_event_loop* loop = wl_display_get_event_loop(display_);
        if (loop) wl_event_loop_add_idle(loop, PresentIdle, this);
    }
}

void WaylandServer::PresentIdle(void* data) {
    auto* self = static_cast<WaylandServer*>(data);
    self->presentIdleQueued_.store(false);
    std::vector<wl_resource*> callbacks;
    {
        std::lock_guard<std::mutex> lk(self->presentMutex_);
        callbacks.swap(self->presentCallbacks_);
    }
    uint32_t t = (uint32_t)std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
    std::lock_guard<std::recursive_mutex> guard(self->wlMutex_);
    for (auto* cb : callbacks) {
        wl_callback_send_done(cb, t);
        wl_resource_destroy(cb);
    }
}

void WaylandServer::QueueBufferRelease(
    std::shared_ptr<FrameLease> lease) {
    if (!lease) return;
    {
        std::lock_guard<std::mutex> lk(releaseMutex_);
        releaseQueue_.push_back(std::move(lease));
    }
    if (!releaseIdleQueued_.exchange(true)) {
        wl_event_loop* loop = wl_display_get_event_loop(display_);
        if (loop) wl_event_loop_add_idle(loop, ReleaseIdle, this);
    }
}

void WaylandServer::ReleaseIdle(void* data) {
    auto* self = static_cast<WaylandServer*>(data);
    self->releaseIdleQueued_.store(false);

    std::vector<std::shared_ptr<FrameLease>> queue;
    {
        std::lock_guard<std::mutex> lk(self->releaseMutex_);
        queue.swap(self->releaseQueue_);
    }
    if (queue.empty()) return;

    std::lock_guard<std::recursive_mutex> guard(self->wlMutex_);
    for (auto& lease : queue) {
        if (lease->buffer) {
            // This libwayland has no wl_resource_remove_destroy_listener();
            // listeners are linked directly into the resource's destroy list.
            wl_list_remove(&lease->destroy.listener.link);
            wl_buffer_send_release(lease->buffer);
            lease->buffer = nullptr;
        }
        // Drop the compositor's mapping reference.  The client may already
        // have destroyed every buffer in this pool; the ref is what kept the
        // pages mapped while the renderer was uploading them.
        if (lease->pool) {
            wl_shm_pool_unref(lease->pool);
            lease->pool = nullptr;
        }
    }
    if (self->display_) wl_display_flush_clients(self->display_);
}

bool WaylandServer::BuildKeymapFd() {
    static const char kKeymap[] =
        "xkb_keymap {\n"
        "  xkb_keycodes  { include \"evdev+aliases(qwerty)\" };\n"
        "  xkb_types     { include \"complete\" };\n"
        "  xkb_compat    { include \"complete\" };\n"
        "  xkb_symbols   { include \"pc+us+inet(evdev)\" };\n"
        "};\n";
    keymapSize_ = sizeof(kKeymap);
    int fd = memfd_create("lcl-wl-xkb", MFD_CLOEXEC);
    if (fd < 0) {
        const char* tmp = getenv("TMPDIR");
        char path[256];
        snprintf(path, sizeof(path), "%s/lcl-wl-keymap-%d", tmp ? tmp : "/tmp", (int)getpid());
        fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0600);
        if (fd >= 0) unlink(path);
    }
    if (fd < 0) {
        OH_LOG_WARN(LOG_APP, "keymap fd create failed: %{public}s", strerror(errno));
        return false;
    }
    if (ftruncate(fd, (off_t)keymapSize_) != 0) {
        close(fd);
        return false;
    }
    void* p = mmap(nullptr, keymapSize_, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (p == MAP_FAILED) { close(fd); return false; }
    memcpy(p, kKeymap, keymapSize_);
    munmap(p, keymapSize_);
    keymapFd_ = fd;
    return true;
}

void WaylandServer::SendKeymap(wl_resource* kb) {
    if (keymapFd_ >= 0) {
        wl_keyboard_send_keymap(kb, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1,
                                keymapFd_, (uint32_t)keymapSize_);
    }
}

void WaylandServer::compositor_bind(wl_client* c, void*, uint32_t version, uint32_t id) {
    uint32_t v = std::min<uint32_t>(version, 4);
    wl_resource* res = wl_resource_create(c, &wl_compositor_interface, v, id);
    if (res) wl_resource_set_implementation(res, &kCompositorImpl, GetInstance(), nullptr);
}

void WaylandServer::compositor_create_surface(wl_client* c, wl_resource* res, uint32_t id) {
    auto* s = new SurfaceState();
    wl_resource* surf = wl_resource_create(c, &wl_surface_interface,
                                           wl_resource_get_version(res), id);
    if (!surf) { delete s; return; }
    s->surface = surf;
    wl_resource_set_implementation(surf, &kSurfaceImpl, s, surface_resource_destroyed);
}

void WaylandServer::compositor_create_region(wl_client* c, wl_resource* res, uint32_t id) {
    auto* r = new RegionData();
    wl_resource* reg = wl_resource_create(c, &wl_region_interface,
                                          wl_resource_get_version(res), id);
    if (!reg) { delete r; return; }
    wl_resource_set_implementation(reg, &kRegionImpl, r, region_resource_destroyed);
}

void WaylandServer::surface_destroy(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

void WaylandServer::surface_attach(wl_client*, wl_resource* r, wl_resource* buffer,
                                   int32_t, int32_t) {
    auto* s = static_cast<SurfaceState*>(wl_resource_get_user_data(r));
    if (!s) return;
    if (s->pendingBuffer && s->pendingBuffer != buffer) {
        wl_buffer_send_release(s->pendingBuffer);
    }
    s->pendingBuffer = buffer;
    s->attachNull = (buffer == nullptr);
}

void WaylandServer::surface_damage(wl_client*, wl_resource* r, int32_t x, int32_t y,
                                   int32_t w, int32_t h) {
    auto* s = static_cast<SurfaceState*>(wl_resource_get_user_data(r));
    if (!s || w <= 0 || h <= 0) return;
    // wl_surface.damage is surface-local; convert to buffer pixels.  The LCL
    // client writes physical pixels and leaves the scale at 1, but honoring
    // set_buffer_scale keeps this correct if it ever starts using one.
    const int32_t sc = std::max(1, s->scale);
    s->pendingDamage.push_back(Rect{x * sc, y * sc, w * sc, h * sc});
}

void WaylandServer::surface_damage_buffer(wl_client*, wl_resource* r, int32_t x, int32_t y,
                                          int32_t w, int32_t h) {
    auto* s = static_cast<SurfaceState*>(wl_resource_get_user_data(r));
    if (!s || w <= 0 || h <= 0) return;
    // damage_buffer coordinates are already buffer pixels.
    s->pendingDamage.push_back(Rect{x, y, w, h});
}

void WaylandServer::surface_frame(wl_client* c, wl_resource* r, uint32_t id) {
    auto* s = static_cast<SurfaceState*>(wl_resource_get_user_data(r));
    if (!s) return;
    wl_resource* cb = wl_resource_create(c, &wl_callback_interface, 1, id);
    if (cb) {
        wl_resource_set_user_data(cb, s);
        wl_resource_set_destructor(cb, frame_callback_destroyed);
        s->frameCallbacks.push_back(cb);
    }
}

void WaylandServer::surface_set_input_region(wl_client*, wl_resource* r, wl_resource* region) {
    auto* self = GetInstance();
    auto* st = self->FindToplevelBySurface(r);
    if (!st) return;
    st->inputRects.clear();
    st->inputSet = false;
    if (region) {
        auto* rd = static_cast<RegionData*>(wl_resource_get_user_data(region));
        if (rd && !rd->rects.empty()) {
            st->inputRects = rd->rects;
            st->inputSet = true;
        }
    }
    (void)self;
}

void WaylandServer::surface_commit(wl_client* client, wl_resource* r) {
    auto* self = GetInstance();
    auto* s = static_cast<SurfaceState*>(wl_resource_get_user_data(r));
    if (!s) return;

    auto* st = self->FindToplevelBySurface(r);
    auto now = (uint32_t)std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();

    auto finishCallbacksNow = [&]() {
        for (auto* cb : s->frameCallbacks) {
            wl_callback_send_done(cb, now);
            wl_resource_destroy(cb);
        }
        s->frameCallbacks.clear();
    };

    if (!st) {
        s->pendingDamage.clear();
        if (s->pendingBuffer) {
            wl_buffer_send_release(s->pendingBuffer);
            s->pendingBuffer = nullptr;
        }
        s->attachNull = false;
        finishCallbacksNow();
        return;
    }

    // Detach every committed frame from this toplevel.  Leases are placed on
    // the compositor-thread release queue; their shm buffers stay alive until
    // the client is told it may reuse them.
    auto dropFrames = [&]() {
        std::deque<std::shared_ptr<FrameLease>> old;
        {
            std::lock_guard<std::mutex> fl(st->frameMutex);
            old.swap(st->frames);
            st->mapped = false;
        }
        for (auto& lease : old) self->QueueBufferRelease(lease);
    };

    if (s->attachNull) {
        s->attachNull = false;
        s->pendingDamage.clear();
        dropFrames();
        st->dirty.store(true);
    }

    if (s->pendingBuffer) {
        wl_shm_buffer* shm = wl_shm_buffer_get(s->pendingBuffer);
        if (!shm) {
            s->pendingDamage.clear();
            wl_buffer_send_release(s->pendingBuffer);
            s->pendingBuffer = nullptr;
            finishCallbacksNow();
            return;
        }

        const int32_t bw = wl_shm_buffer_get_width(shm);
        const int32_t bh = wl_shm_buffer_get_height(shm);
        const int32_t stride = wl_shm_buffer_get_stride(shm);
        if (bw <= 0 || bh <= 0 || stride < bw * 4 ||
            wl_shm_buffer_get_format(shm) != WL_SHM_FORMAT_ARGB8888) {
            s->pendingDamage.clear();
            wl_buffer_send_release(s->pendingBuffer);
            s->pendingBuffer = nullptr;
            finishCallbacksNow();
            return;
        }

        const uint64_t pc0 = wlprofile::NowUs();
        // Get the compositor mapping and pin the pool with an external ref.
        // The renderer reads this memory directly; the client is free to
        // destroy its buffers (and unmap the pool) as soon as it changes the
        // surface size, which a theme switch does.
        const uint8_t* data = static_cast<const uint8_t*>(
            wl_shm_buffer_get_data(shm));
        wl_shm_pool* pool = wl_shm_buffer_ref_pool(shm);
        auto lease = std::make_shared<FrameLease>();
        lease->buffer = s->pendingBuffer;
        lease->pool = pool;
        lease->data = data;
        lease->width = bw;
        lease->height = bh;
        lease->stride = stride;
        lease->damage.rects = std::move(s->pendingDamage);
        s->pendingDamage.clear();

        // A buffer with no damage, too many rects, or one full-cover rect is
        // conservatively uploaded as a whole surface.
        if (lease->damage.rects.empty() || lease->damage.rects.size() > 16) {
            lease->damage.full = true;
        } else if (lease->damage.rects.size() == 1) {
            const Rect& q = lease->damage.rects[0];
            if (q.x <= 0 && q.y <= 0 &&
                q.x + q.w >= bw && q.y + q.h >= bh) {
                lease->damage.full = true;
            }
        }
        if (lease->damage.full) lease->damage.rects.clear();

        lease->destroy.lease = lease.get();
        lease->destroy.listener.notify = &buffer_resource_destroyed;
        wl_resource_add_destroy_listener(
            lease->buffer, &lease->destroy.listener);

        {
            std::lock_guard<std::mutex> fl(st->frameMutex);
            bool dropped = !st->frames.empty();
            while (!st->frames.empty()) {
                auto old = st->frames.front();
                st->frames.pop_front();
                self->QueueBufferRelease(old);
            }
            if (!st->mapped || st->w != bw || st->h != bh) {
                lease->damage.full = true;
                lease->damage.rects.clear();
            }
            if (dropped) {
                lease->damage.full = true;
                lease->damage.rects.clear();
            }
            st->frames.push_back(lease);
            st->w = bw;
            st->h = bh;
            st->mapped = true;
            st->dirty.store(true);
        }
        const uint64_t pc1 = wlprofile::NowUs();

        s->pendingBuffer = nullptr;
        self->MaybeSendWindowCreate(st);
        self->NotifyDirty();

        {
            static thread_local uint64_t sFrames = 0;
            static thread_local uint64_t sTotal = 0, sMax = 0, sFull = 0;
            ++sFrames;
            sTotal += pc1 - pc0;
            if (pc1 - pc0 > sMax) sMax = pc1 - pc0;
            sFull += lease->damage.full ? 1 : 0;
            if (sFrames % 60 == 0) {
                OH_LOG_INFO(LOG_APP,
                            "profile commit frames=%{public}llu "
                            "enqueue_avg=%{public}llu enqueue_max=%{public}llu "
                            "full=%{public}llu us",
                            (unsigned long long)sFrames,
                            (unsigned long long)(sTotal / sFrames),
                            (unsigned long long)sMax,
                            (unsigned long long)sFull);
            }
        }
    }
    s->pendingDamage.clear();

    {
        std::lock_guard<std::mutex> fl(st->frameMutex);
        for (auto* cb : s->frameCallbacks) st->pendingPresent.push_back(cb);
        s->frameCallbacks.clear();
    }

    if (st->firstCommit.exchange(false)) {
        if (!st->isPopup) {
            // The first toplevel is the application window: force it to the
            // output size. Any later toplevel is a dialog/utility window that
            // already chose its own size; configuring it to the full output
            // would stretch it over the whole screen (and move its controls,
            // which were laid out for the smaller client size). Only echo the
            // size back when the client declared a valid window geometry.
            if (st->id > 1) {
                if (st->geomValid && st->geomW > 0 && st->geomH > 0) {
                    self->SendConfigureNow(st, st->geomW, st->geomH, st->maximized);
                }
                int sw = st->w + kShadowReserve;
                int sh = st->h;
                st->x = std::max(0, (self->OutputWidth() - sw) / 2);
                st->y = std::max(0, (self->OutputHeight() - sh) / 2);
            } else {
                self->SendInitialConfigure(st);
            }
            if (auto ctx = self->FindClientCtx(client)) {
                // Fixed-size dialogs are hosted by an OHOS subwindow whose
                // page calls focusWindow(id) when it gains focus.  Taking
                // keyboard focus here would make MaybeSendWindowCreate pick
                // the dialog itself as its owner before its parent is set.
                if (st->isPopup || !st->fixedSize) {
                    self->SetKeyboardFocusForCtx(ctx, r);
                }
            }
        }
    }
}

void WaylandServer::surface_set_buffer_transform(wl_client*, wl_resource* r, int32_t v) {
    if (auto* s = static_cast<SurfaceState*>(wl_resource_get_user_data(r))) s->transform = v;
}
void WaylandServer::surface_set_buffer_scale(wl_client*, wl_resource* r, int32_t v) {
    if (auto* s = static_cast<SurfaceState*>(wl_resource_get_user_data(r))) s->scale = std::max(1, v);
}

void WaylandServer::region_destroy(wl_client*, wl_resource* r) { wl_resource_destroy(r); }
void WaylandServer::region_add(wl_client*, wl_resource* r, int32_t x, int32_t y, int32_t w, int32_t h) {
    auto* rd = static_cast<RegionData*>(wl_resource_get_user_data(r));
    if (rd) rd->rects.push_back(Rect{x, y, w, h});
}
void WaylandServer::region_subtract(wl_client*, wl_resource* r, int32_t x, int32_t y, int32_t w, int32_t h) {
    auto* rd = static_cast<RegionData*>(wl_resource_get_user_data(r));
    if (!rd) return;
    // The LCL widgetset only adds one rectangle.  Keep the implementation
    // simple but safe: drop any rectangle which intersects the subtract rect.
    rd->rects.erase(std::remove_if(rd->rects.begin(), rd->rects.end(), [&](const Rect& q) {
        return !(q.x + q.w <= x || x + w <= q.x || q.y + q.h <= y || y + h <= q.y);
    }), rd->rects.end());
}

void WaylandServer::seat_bind(wl_client* c, void*, uint32_t version, uint32_t id) {
    uint32_t v = std::min<uint32_t>(version, 8);
    wl_resource* res = wl_resource_create(c, &wl_seat_interface, v, id);
    if (!res) return;
    wl_resource_set_implementation(res, &kSeatImpl, GetInstance(), nullptr);
    wl_seat_send_capabilities(res, WL_SEAT_CAPABILITY_POINTER | WL_SEAT_CAPABILITY_KEYBOARD);
    if (v >= 2) wl_seat_send_name(res, "lcl-seat");
}

void WaylandServer::seat_get_keyboard(wl_client* c, wl_resource* sr, uint32_t id) {
    auto* self = GetInstance();
    wl_resource* kb = wl_resource_create(c, &wl_keyboard_interface,
                                         wl_resource_get_version(sr), id);
    if (!kb) return;
    wl_resource_set_implementation(kb, &kKeyboardImpl, self, [](wl_resource* r) {
        auto* s = WaylandServer::GetInstance();
        std::lock_guard<std::mutex> lk(s->seatMutex_);
        s->keyboards_.erase(std::remove(s->keyboards_.begin(), s->keyboards_.end(), r),
                            s->keyboards_.end());
    });
    {
        std::lock_guard<std::mutex> lk(self->seatMutex_);
        self->keyboards_.push_back(kb);
    }
    self->SendKeymap(kb);
    if (wl_resource_get_version(kb) >= 4) wl_keyboard_send_repeat_info(kb, 25, 250);
    auto ctx = self->FindClientCtx(c);
    if (ctx && ctx->kbFocus) {
        wl_array keys;
        wl_array_init(&keys);
        wl_keyboard_send_enter(kb, self->NextSerial(), ctx->kbFocus, &keys);
        wl_array_release(&keys);
    }
}

void WaylandServer::seat_get_pointer(wl_client* c, wl_resource* sr, uint32_t id) {
    auto* self = GetInstance();
    wl_resource* p = wl_resource_create(c, &wl_pointer_interface,
                                        wl_resource_get_version(sr), id);
    if (!p) return;
    wl_resource_set_implementation(p, &kPointerImpl, self, [](wl_resource* r) {
        auto* s = WaylandServer::GetInstance();
        std::lock_guard<std::mutex> lk(s->seatMutex_);
        s->pointers_.erase(std::remove(s->pointers_.begin(), s->pointers_.end(), r),
                           s->pointers_.end());
    });
    std::lock_guard<std::mutex> lk(self->seatMutex_);
    self->pointers_.push_back(p);
}

void WaylandServer::seat_get_touch(wl_client* c, wl_resource* sr, uint32_t id) {
    wl_resource* t = wl_resource_create(c, &wl_touch_interface,
                                        wl_resource_get_version(sr), id);
    if (t) wl_resource_set_implementation(t, &kTouchImpl, GetInstance(), nullptr);
}

void WaylandServer::seat_release(wl_client*, wl_resource* r) { wl_resource_destroy(r); }
void WaylandServer::keyboard_release(wl_client*, wl_resource* r) { wl_resource_destroy(r); }
void WaylandServer::pointer_release(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

void WaylandServer::output_bind(wl_client* c, void*, uint32_t version, uint32_t id) {
    auto* self = GetInstance();
    uint32_t v = std::min<uint32_t>(version, 4);
    wl_resource* out = wl_resource_create(c, &wl_output_interface, v, id);
    if (!out) return;
    wl_resource_set_implementation(out, &kOutputImpl, self, [](wl_resource* r) {
        auto* s = WaylandServer::GetInstance();
        std::lock_guard<std::mutex> lk(s->seatMutex_);
        s->outputs_.erase(std::remove(s->outputs_.begin(), s->outputs_.end(), r),
                          s->outputs_.end());
    });
    {
        std::lock_guard<std::mutex> lk(self->seatMutex_);
        self->outputs_.push_back(out);
    }
    float d = self->outputDensity_.load();
    if (d <= 0.1f) d = 1.0f;
    int mmW = (int)std::lround(self->outputW_ * 25.4 / (96.0 * d));
    int mmH = (int)std::lround(self->outputH_ * 25.4 / (96.0 * d));
    wl_output_send_geometry(out, 0, 0, mmW, mmH, WL_OUTPUT_SUBPIXEL_UNKNOWN,
                            "OHOS", "XComponent", WL_OUTPUT_TRANSFORM_NORMAL);
    wl_output_send_mode(out, WL_OUTPUT_MODE_CURRENT | WL_OUTPUT_MODE_PREFERRED,
                        self->outputW_, self->outputH_, 60000);
    if (v >= 2) wl_output_send_scale(out, 1);
    if (v >= 4) {
        wl_output_send_name(out, "OHOS-0");
        wl_output_send_description(out, "OHOS embedded output");
    }
    if (v >= 2) wl_output_send_done(out);
}

void WaylandServer::output_release(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

void WaylandServer::CleanupClient(wl_client* c) {
    std::vector<uint32_t> ids;
    {
        std::lock_guard<std::mutex> lk(toplevelsMutex_);
        for (auto& kv : toplevels_) {
            if (kv.second->surface && wl_resource_get_client(kv.second->surface) == c)
                ids.push_back(kv.first);
        }
    }
    for (auto id : ids) UnregisterToplevel(id);
}

std::shared_ptr<ClientContext> WaylandServer::GetOrCreateClientCtx(wl_client* c) {
    if (!c) return nullptr;
    std::lock_guard<std::mutex> lk(clientsMutex_);
    auto it = clients_.find(c);
    if (it != clients_.end()) return it->second;
    auto ctx = std::make_shared<ClientContext>();
    ctx->client = c;
    ctx->id = "c" + std::to_string(++clientSeq_);
    uid_t uid = 0;
    gid_t gid = 0;
    wl_client_get_credentials(c, &ctx->pid, &uid, &gid);
    ctx->destroyListener.notify = OnWlClientDestroyed;
    wl_client_add_destroy_listener(c, &ctx->destroyListener);
    clients_[c] = ctx;
    return ctx;
}

std::shared_ptr<ClientContext> WaylandServer::FindClientCtx(wl_client* c) {
    if (!c) return nullptr;
    std::lock_guard<std::mutex> lk(clientsMutex_);
    auto it = clients_.find(c);
    return it == clients_.end() ? nullptr : it->second;
}

void WaylandServer::EraseClientCtx(wl_client* c) {
    std::lock_guard<std::mutex> lk(clientsMutex_);
    clients_.erase(c);
}

void WaylandServer::ForgetSurface(wl_resource* surface) {
    if (!surface) return;
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    if (keyboardFocus_ == surface) keyboardFocus_ = nullptr;
    if (pointerFocus_ == surface) {
        pointerFocus_ = nullptr;
        pointerFocusState_ = nullptr;
    }
    // The surface is going away; drop any text-input focus/enable state and
    // tell ArkTS to close the IME panel.
    if (auto ctx = FindClientCtx(wl_resource_get_client(surface))) {
        TextInputForgetSurface(ctx.get(), surface);
    }
    std::lock_guard<std::mutex> lk(clientsMutex_);
    for (auto& kv : clients_) {
        auto& ctx = kv.second;
        if (!ctx) continue;
        if (ctx->kbFocus == surface) ctx->kbFocus = nullptr;
        if (ctx->ptrFocus == surface) ctx->ptrFocus = nullptr;
    }
}

std::vector<wl_resource*> WaylandServer::KeyboardsForClient(wl_client* client) {
    std::vector<wl_resource*> out;
    std::lock_guard<std::mutex> lk(seatMutex_);
    for (auto* k : keyboards_) {
        if (wl_resource_get_client(k) == client) out.push_back(k);
    }
    return out;
}

void WaylandServer::SetKeyboardFocusForCtx(const std::shared_ptr<ClientContext>& ctx,
                                           wl_resource* surface) {
    if (!ctx) return;
    std::lock_guard<std::recursive_mutex> guard(wlMutex_);
    if (ctx->kbFocus == surface) return;
    // Never mix clients: libwayland rejects an event whose object argument
    // belongs to a different client than the target resource and drops that
    // client's connection.
    auto kbs = KeyboardsForClient(ctx->client);
    uint32_t serial = wl_display_next_serial(display_);
    if (ctx->kbFocus) {
        for (auto* k : kbs) wl_keyboard_send_leave(k, serial, ctx->kbFocus);
    }
    ctx->kbFocus = surface;
    keyboardFocus_ = surface;
    if (surface) {
        wl_array keys;
        wl_array_init(&keys);
        for (auto* k : kbs) wl_keyboard_send_enter(k, serial, surface, &keys);
        wl_array_release(&keys);
    }
    // Keep zwp_text_input_v3 focus in sync with the keyboard focus.  The
    // client only sends enable() after receiving text-input.enter.
    TextInputFocusChanged(ctx.get(), surface);
}
