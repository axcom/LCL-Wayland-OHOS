#pragma once
// Embedded single-output Wayland compositor for the LCL Wayland widgetset.
// The compositor owns one logical output that is rendered into an OHOS
// XComponent native window by shm_renderer.cpp.

#include <wayland-server-core.h>
#include <wayland-server-protocol.h>
#include <xdg-shell-server-protocol.h>
#include <native_window/external_window.h>

#include "window_renderer.h"

#include <atomic>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

struct Rect {
    int32_t x = 0;
    int32_t y = 0;
    int32_t w = 0;
    int32_t h = 0;
};

// Damage the renderer still has to consume for one surface.  Coordinates are
// buffer pixels.  full means the renderer must refresh the whole surface
// (first frame, resize, or too many scattered rects).
struct FrameDamage {
    bool full = false;
    std::vector<Rect> rects;
};

struct TextInputState;

// One committed client buffer waiting to be uploaded by the renderer.
// The wl_shm mapping is read directly; the buffer is released only after
// the GL upload has consumed the memory.
struct FrameLease;

struct LeaseDestroyListener {
    wl_listener listener{};
    FrameLease* lease = nullptr;
};

struct FrameLease {
    wl_resource* buffer = nullptr;
    // The compositor's own mmap of the client pool.  wl_shm_buffer_begin_access
    // only tracks SIGBUS, it does NOT keep the mapping alive: destroying the
    // last buffer unmaps the pool immediately.  LCL destroys its buffers when
    // a theme switch resizes the window, so hold an external pool reference
    // (wl_shm_buffer_ref_pool) until the GL upload has finished.
    wl_shm_pool* pool = nullptr;
    const uint8_t* data = nullptr;
    int width = 0;
    int height = 0;
    int stride = 0;
    FrameDamage damage;
    // Cleared by the wl_resource destroy listener if the client destroys the
    // buffer before we have uploaded/returned it.  Written on the compositor
    // thread only (the renderer reads data/pool, never buffer).
    LeaseDestroyListener destroy;
};

// One Wayland window's OHOS side.  Created when ArkTS attaches the
// XComponent surface for a toplevel/popup; the renderer only ever draws that
// one Wayland window.
struct WindowHost {
    OHNativeWindow* window = nullptr;
    std::shared_ptr<WindowRenderer> renderer;
    uint32_t waylandId = 0;
    int pxW = 0;
    int pxH = 0;
    float density = 1.0f;
    // Incremented whenever the host surface size changes.  The startup
    // gate only accepts a frameReady event whose dimensions match the
    // current host size, and at most one notification per sizeGen.
    int sizeGen = 1;
    uint64_t lastFrameReadyGen = 0;
};

// One xdg_toplevel or xdg_popup.  Kept deliberately close to BetterSH's
// ToplevelState so that the xdg_shell code is easy to compare.
struct ToplevelState {
    uint32_t id = 0;
    wl_resource* surface = nullptr;      // wl_surface
    wl_resource* xdgSurface = nullptr;   // xdg_surface
    wl_resource* xdgToplevel = nullptr;  // null for popups
    wl_resource* xdgPopup = nullptr;     // null for toplevels
    bool isPopup = false;
    ToplevelState* parent = nullptr;     // popup parent / toplevel parent

    std::string title;
    std::string appId;
    bool maximized = false;
    // LCL BorderStyle = bsNone: the client draws its own title bar, so the
    // OHOS host hides the system window buttons for this toplevel.  Written
    // from the Pascal/NAPI thread, read on the compositor thread.
    std::atomic<bool> csd{false};
    // True when the LCL/TyControls form does not offer a maximize button
    // (BorderIcons/Resizable/ShowMaximize).  Such resizable secondary windows
    // are hosted as OHOS subwindows + enableDrag regardless of
    // SECONDARY_WINDOW_USE_MAIN_ABILITY; false is the compatible default.
    std::atomic<bool> noMaximize{false};

    // LCL semantics: fixed-size dialogs set min_size == max_size (non-zero).
    // toplevel id=1 is always the application main window.
    int32_t minW = 0, minH = 0, maxW = 0, maxH = 0;
    bool fixedSize = false;
    std::atomic<bool> createSent{false};
    bool modal = false;

    // xdg_surface.set_window_geometry (surface-local coordinates)
    int32_t geomX = 0, geomY = 0, geomW = 0, geomH = 0;
    bool geomValid = false;

    // Surface origin in output logical coordinates.
    int32_t x = 0, y = 0;
    // Popup position relative to the parent window geometry.
    int32_t popupRelX = 0, popupRelY = 0;

    // One committed frame waiting for the renderer.  Protected by
    // frameMutex.  Usually at most one entry; a new commit drops the old
    // one (which was never presented) and forces a full upload.
    std::mutex frameMutex;
    std::deque<std::shared_ptr<FrameLease>> frames;
    int w = 0, h = 0;
    bool mapped = false;
    std::atomic<bool> dirty{false};
    std::atomic<bool> firstCommit{true};
    bool configured = false;
    int evW = 0, evH = 0;

    // Input region (surface-local); empty means the whole surface.
    bool inputSet = false;
    std::vector<Rect> inputRects;

    // Frame callbacks which have not been presented yet.
    std::vector<wl_resource*> pendingPresent;
};

struct RenderSurface {
    uint32_t id = 0;
    bool isPopup = false;
    int32_t x = 0;
    int32_t y = 0;
    int32_t w = 0;
    int32_t h = 0;
    std::vector<uint8_t> pixels;
};

struct SurfaceState {
    wl_resource* surface = nullptr;
    wl_resource* pendingBuffer = nullptr;
    bool attachNull = false;
    int32_t scale = 1;
    int32_t transform = 0;
    // wl_surface.damage / damage_buffer rects for the pending commit.
    // Compositor thread only; converted to buffer pixels by surface_damage.
    std::vector<Rect> pendingDamage;
    std::vector<wl_resource*> frameCallbacks;
};

struct ClientContext {
    wl_client* client = nullptr;
    std::string id;
    pid_t pid = -1;
    wl_resource* kbFocus = nullptr;
    wl_resource* ptrFocus = nullptr;
    TextInputState* textInput = nullptr;
    wl_listener destroyListener{};
};

// zwp_text_input_manager_v3 (text_input.cpp).  Focus helpers are called from
// the compositor thread; commit/delete are fed from the ArkTS IME through
// WaylandServer's input queue.
void RegisterTextInput(wl_display* display);
void TextInputFocusChanged(ClientContext* ctx, wl_resource* surface);
void TextInputForgetSurface(ClientContext* ctx, wl_resource* surface);
void TextInputSendCommit(uint32_t windowId, const std::string& text);
void TextInputSendDelete(uint32_t windowId, uint32_t before, uint32_t after);

class WaylandServer {
public:
    static WaylandServer* GetInstance();

    // width/height are physical pixels (the size of the XComponent surface).
    bool Start(const std::string& socketPath, int width, int height, float density);
    void Stop();
    bool IsRunning() const { return running_.load(); }

    wl_display* GetDisplay() const { return display_; }
    const std::string& GetSocketPath() const { return socketPath_; }
    uint32_t NextSerial() { return wl_display_next_serial(display_); }
    uint32_t NextToplevelId() { return ++toplevelSeq_; }

    // Output geometry is physical pixels; density is the OHOS display density.
    // The Wayland output tracks the primary XComponent, which is smaller than
    // the display whenever the primary window is not maximized.  Popup
    // positioning must use the host-reported screen/work area instead.
    void SetOutputSize(int w, int h, float density = 0.0f);
    int OutputWidth() const { return outputW_; }
    int OutputHeight() const { return outputH_; }
    float OutputDensity() const { return outputDensity_.load(); }

    // Host-reported screen geometry (physical pixels).  SetWindowMetrics()
    // forwards each ArkTS report here; the compositor uses it to constrain
    // xdg_popup positioners to the real work area rather than to the primary
    // XComponent size.
    void SetHostScreenMetrics(uint32_t id, int contentLeft, int contentTop,
                              int workLeft, int workTop,
                              int workWidth, int workHeight,
                              int displayWidth, int displayHeight);
    bool GetHostWorkArea(int* left, int* top, int* width, int* height) const;
    bool GetHostDisplaySize(int* width, int* height) const;
    bool GetHostContentOrigin(uint32_t id, int* left, int* top) const;
    // Density of the OHOS window hosting a Wayland toplevel; falls back to the
    // output density before the window has been attached.
    float WindowDensity(uint32_t id);

    // Toplevel/popup table.
    void RegisterToplevel(std::shared_ptr<ToplevelState> st);
    // Drop focus references to a wl_surface that is being destroyed.  Must
    // run from the surface resource destructor while the resource is still
    // valid; UnregisterToplevel may run later (xdg_surface destroy) when
    // victim->surface is already freed.
    void ForgetSurface(wl_resource* surface);
    void UnregisterToplevel(uint32_t id);
    ToplevelState* FindToplevel(uint32_t id);
    std::shared_ptr<ToplevelState> FindToplevelShared(uint32_t id);
    ToplevelState* FindToplevelBySurface(wl_resource* surface);
    ToplevelState* FindToplevelByXdgSurface(wl_resource* xdgSurface);
    ToplevelState* FindToplevelByToplevelRes(wl_resource* toplevel);
    ToplevelState* FindToplevelByPopupRes(wl_resource* popup);
    // Map a client-side wl_surface id back to the compositor's window id,
    // for host services that only know the surface (resize, decor, metrics).
    uint32_t WindowIdForSurface(uint32_t surfaceId);
    // Inverse mapping for drag-and-drop: OHOS/Wayland window id -> client
    // wl_surface object id.  Returns 0 when the window has no live surface.
    uint32_t SurfaceIdForWindow(uint32_t windowId);
    // Close every mapped xdg_popup (menus, dropdowns, tooltips) from the
    // ArkTS side when the owning window moves or changes state.  Takes the
    // compositor lock so the event is safe on the UI thread.
    void DismissPopupsFromHost();
    ToplevelState* HitTest(int x, int y, int* sx = nullptr, int* sy = nullptr);

    // Configure helpers.  May be called from the NAPI/UI thread.
    void SendToplevelConfigure(uint32_t id, int w, int h, bool maximized);
    void SendConfigureNow(ToplevelState* st, int w, int h, bool maximized);
    void SendInitialConfigure(ToplevelState* st);

    // Renderer snapshot for one Wayland window.
    bool SnapshotOne(uint32_t id, RenderSurface& out);
    // Zero-copy frame view for the GL presenter: the callback runs while the
    // frame mutex is held, so it must only upload/copy the pixels, not block
    // on the compositor or acquire other locks.  damage describes the pixels
    // changed since the previous callback; a successful callback consumes it.
    using FrameView = std::function<bool(const uint8_t* data, int w, int h,
                                         int stride,
                                         const FrameDamage& damage)>;
    bool WithFrame(uint32_t id, const FrameView& fn);
    // True when a client commit is queued but not presented yet.  The EGL
    // presenter uses it to tell "nothing new to upload" (redraw the held
    // frame at the new window size) from "upload failed, retry" (do not
    // complete the client's frame callbacks for a frame that never reached
    // the screen).
    bool HasQueuedFrame(uint32_t id);

    // OHOS window hosts (one per Wayland window).
    bool AttachWindow(uint32_t id, uint64_t surfaceId, int pxW, int pxH,
                      float density);
    void DetachWindow(uint32_t id);
    void ResizeWindow(uint32_t id, int pxW, int pxH, float density);
    void FocusWindow(uint32_t id);
    void SetWindowEventCallback(std::function<void(const std::string&)> cb);
    void SendWindowClosed(uint32_t id);
    // Emit {"type":"exit"} to ArkTS when the Pascal client ends its main loop.
    void PostAppExit();

    // Input.  The For variants target one OHOS window; the old variants are
    // kept for the primary window (id=1).
    void PostPointerMotionFor(uint32_t id, double x, double y);
    void PostPointerButtonFor(uint32_t id, uint32_t button, bool pressed);
    void PostPointerAxisFor(uint32_t id, double value);
    void PostPointerLeaveFor(uint32_t id);
    void PostKeyFor(uint32_t id, uint32_t evdev, bool pressed);
    void PostModifiersFor(uint32_t id, uint32_t depressed, uint32_t latched,
                          uint32_t locked, uint32_t group);
    // ArkTS IME -> Wayland text-input-v3.  Queued and sent on the compositor
    // thread so libwayland is never touched from the NAPI thread.
    void PostImeCommit(uint32_t id, const std::string& text);
    void PostImeDelete(uint32_t id, uint32_t before, uint32_t after);
    void PostWindowEvent(const std::string& json);
    // xdg_toplevel.move -> ArkTS window drag bridge.
    void RequestWindowMove(uint32_t id);
    // xdg_toplevel.set_minimized -> ArkTS Window.minimize() bridge.
    void RequestWindowMinimize(uint32_t id);
    // LCL BorderStyle -> OHOS system window buttons.  The Pascal client knows
    // only its wl_surface id and may report before the toplevel exists, so a
    // pending value is kept until RegisterToplevel consumes it.
    void SetToplevelCsdBySurface(uint32_t surfaceId, bool csd,
                                 bool noMaximize = false);
    // Resizable ShowModal -> OHOS application modality bridge.
    void RequestWindowModal(uint32_t id, bool on);
    // LCL form SetBounds -> OHOS window resize bridge.  The Pascal client
    // knows only its wl_surface id, so the surface-id entry point maps it to
    // the compositor's toplevel id before emitting the ArkTS event.
    void RequestWindowResize(uint32_t id, int w, int h);
    void RequestWindowResizeBySurface(uint32_t surfaceId, int w, int h);
    // LCL SetBounds position -> OHOS window move bridge.  If the toplevel's
    // create event has not been sent yet, the position is kept by surface id
    // and folded into that create event instead of being emitted early.
    void RequestWindowMoveBySurface(uint32_t surfaceId, int32_t left, int32_t top);
    void PostPointerMotion(double x, double y);
    void PostPointerButton(uint32_t button, bool pressed);
    void PostPointerAxis(double value);
    void PostPointerLeave();
    void PostKey(uint32_t evdev, bool pressed);
    void PostModifiers(uint32_t depressed, uint32_t latched,
                       uint32_t locked, uint32_t group);

    // Called by the renderer after FlushBuffer / eglSwapBuffers.
    void NotifyPresentedFor(uint32_t id);
    // Called after a renderer presents a real client frame.  Emits a
    // one-shot {"type":"frameReady"} event only when frameW/frameH match
    // the current host surface size.
    void NotifyFramePresented(uint32_t id, int frameW, int frameH);
    // Drop a frame callback that the client destroyed before we sent done.
    void ForgetFrameCallback(wl_resource* cb);
    void SetDirtyCallback(std::function<void()> cb);
    void NotifyDirty();
    void SendCloseAll();

    // Compatibility hooks used by the ported xdg_shell.cpp.
    void FireToplevelEvent(uint32_t, const char*, const char* = "{}") {}
    void ReleasePointerButtons(uint32_t) {}
    void SetToplevelMaximized(uint32_t id, bool on);
    void SendIdleConfigure(uint32_t id, int w, int h, bool maximized);
    void SetKeyboardFocusForCtx(const std::shared_ptr<ClientContext>& ctx,
                               wl_resource* surface);
    std::vector<wl_resource*> KeyboardsForClient(wl_client* client);
    std::shared_ptr<ClientContext> GetOrCreateClientCtx(wl_client* c);
    std::shared_ptr<ClientContext> FindClientCtx(wl_client* c);
    void EraseClientCtx(wl_client* c);
    void CleanupClient(wl_client* c);

    // wl_compositor / wl_surface / wl_region entry points.
    static void compositor_bind(wl_client*, void*, uint32_t, uint32_t);
    static void compositor_create_surface(wl_client*, wl_resource*, uint32_t);
    static void compositor_create_region(wl_client*, wl_resource*, uint32_t);
    static void surface_destroy(wl_client*, wl_resource*);
    static void surface_attach(wl_client*, wl_resource*, wl_resource*, int32_t, int32_t);
    static void surface_damage(wl_client*, wl_resource*, int32_t, int32_t, int32_t, int32_t);
    static void surface_frame(wl_client*, wl_resource*, uint32_t);
    static void surface_set_opaque_region(wl_client*, wl_resource*, wl_resource*) {}
    static void surface_set_input_region(wl_client*, wl_resource*, wl_resource*);
    static void surface_commit(wl_client*, wl_resource*);
    static void surface_set_buffer_transform(wl_client*, wl_resource*, int32_t);
    static void surface_set_buffer_scale(wl_client*, wl_resource*, int32_t);
    static void surface_damage_buffer(wl_client*, wl_resource*, int32_t, int32_t, int32_t, int32_t);
    static void surface_offset(wl_client*, wl_resource*, int32_t, int32_t) {}
    static void region_destroy(wl_client*, wl_resource*);
    static void region_add(wl_client*, wl_resource*, int32_t, int32_t, int32_t, int32_t);
    static void region_subtract(wl_client*, wl_resource*, int32_t, int32_t, int32_t, int32_t);

    // wl_seat / wl_keyboard / wl_pointer / wl_output.
    static void seat_bind(wl_client*, void*, uint32_t, uint32_t);
    static void seat_get_pointer(wl_client*, wl_resource*, uint32_t);
    static void seat_get_keyboard(wl_client*, wl_resource*, uint32_t);
    static void seat_get_touch(wl_client*, wl_resource*, uint32_t);
    static void seat_release(wl_client*, wl_resource*);
    static void keyboard_release(wl_client*, wl_resource*);
    static void pointer_release(wl_client*, wl_resource*);
    static void pointer_set_cursor(wl_client*, wl_resource*, uint32_t,
                                   wl_resource*, int32_t, int32_t) {}
    static void output_bind(wl_client*, void*, uint32_t, uint32_t);
    static void output_release(wl_client*, wl_resource*);

private:
    WaylandServer() = default;
    ~WaylandServer() = default;

    void Loop();
    void DrainInput();
    static void InputIdle(void* data);
    static void ConfigureIdle(void* data);
    static void PresentIdle(void* data);
    void QueueBufferRelease(std::shared_ptr<FrameLease> lease);
    static void ReleaseIdle(void* data);

    struct InputEvent {
        enum Kind {
            Motion, Button, Axis, Leave, Key, Modifiers,
            ImeCommit, ImeDelete
        } kind;
        uint32_t targetId = 0;
        double x = 0, y = 0;
        uint32_t button = 0;
        bool pressed = false;
        double value = 0;
        uint32_t key = 0;
        uint32_t depressed = 0, latched = 0, locked = 0, group = 0;
        std::string text;
        uint32_t before = 0, after = 0;
    };

    void EnqueueInput(const InputEvent& ev);
    void DispatchMotion(uint32_t targetId, double x, double y);
    void DispatchButton(uint32_t targetId, uint32_t button, bool pressed);
    void DispatchAxis(uint32_t targetId, double value);
    void DispatchLeave(uint32_t targetId);
    void DispatchKey(uint32_t targetId, uint32_t evdev, bool pressed);
    void DispatchModifiers(uint32_t targetId, uint32_t d, uint32_t l,
                           uint32_t lk, uint32_t g);
    void DispatchImeCommit(uint32_t targetId, const std::string& text);
    void DispatchImeDelete(uint32_t targetId, uint32_t before, uint32_t after);
    void DismissPopups();
    void SetPointerFocus(ToplevelState* st, int sx, int sy, bool forceEnter);
    void SendKeymap(wl_resource* keyboard);
    bool BuildKeymapFd();
    void MaybeSendWindowCreate(ToplevelState* st);
    void EmitWindowEvent(const std::string& json);
    int32_t WindowKindOf(const ToplevelState* st) const;
    void SyncWindowSizeFromHost(ToplevelState* st);

    wl_display* display_ = nullptr;
    std::string socketPath_;
    std::thread loopThread_;
    std::atomic<bool> running_{false};
    int outputW_ = 1024;
    int outputH_ = 768;
    std::atomic<float> outputDensity_{1.0f};

    // Host screen/work geometry.  Kept separate from outputW_/H_: the latter
    // is the primary XComponent (roughly the primary window size), while a
    // popup on a maximized secondary window must still fit the real display.
    mutable std::mutex hostScreenMutex_;
    int hostWorkLeft_ = 0;
    int hostWorkTop_ = 0;
    int hostWorkWidth_ = 0;
    int hostWorkHeight_ = 0;
    int hostDisplayWidth_ = 0;
    int hostDisplayHeight_ = 0;
    std::unordered_map<uint32_t, std::pair<int, int>> hostContentOrigins_;

    std::recursive_mutex wlMutex_;
    std::mutex toplevelsMutex_;
    std::unordered_map<uint32_t, std::shared_ptr<ToplevelState>> toplevels_;
    // Geometry-free decor flags reported before their xdg_toplevel registered,
    // keyed by wl_surface id.  Consumed by RegisterToplevel.
    std::unordered_map<uint32_t, bool> pendingCsd_;
    std::unordered_map<uint32_t, bool> pendingNoMaximize_;
    // LCL SetBounds positions reported before the toplevel's create event,
    // keyed by wl_surface id.  Consumed by MaybeSendWindowCreate so a fixed
    // dialog's OHOS subwindow is created at the LCL position instead of the
    // owner-centered guess.
    std::unordered_map<uint32_t, std::pair<int32_t, int32_t>> pendingSurfaceMoves_;
    std::atomic<uint32_t> toplevelSeq_{0};

    std::mutex clientsMutex_;
    std::unordered_map<wl_client*, std::shared_ptr<ClientContext>> clients_;
    std::atomic<int> clientSeq_{0};

    // wl_seat resources (one client in practice).
    std::mutex seatMutex_;
    std::vector<wl_resource*> keyboards_;
    std::vector<wl_resource*> pointers_;
    std::vector<wl_resource*> outputs_;

    wl_resource* pointerFocus_ = nullptr;    // wl_surface
    wl_resource* keyboardFocus_ = nullptr;   // wl_surface
    ToplevelState* pointerFocusState_ = nullptr;

    int keymapFd_ = -1;
    size_t keymapSize_ = 0;

    std::mutex inputMutex_;
    std::deque<InputEvent> inputQueue_;
    std::atomic<bool> inputIdleQueued_{false};

    std::mutex presentMutex_;
    std::vector<wl_resource*> presentCallbacks_;
    std::atomic<bool> presentIdleQueued_{false};

    // wl_buffer.release must be sent on the compositor thread.  The GL
    // presenter queues leases here after glTexSubImage2D, and this idle
    // callback drains them under wlMutex_.
    std::mutex releaseMutex_;
    std::vector<std::shared_ptr<FrameLease>> releaseQueue_;
    std::atomic<bool> releaseIdleQueued_{false};

    std::mutex hostsMutex_;
    std::unordered_map<uint32_t, std::shared_ptr<WindowHost>> hosts_;

    std::mutex windowCbMutex_;
    std::function<void(const std::string&)> windowCb_;

    std::mutex dirtyCbMutex_;
    std::function<void()> dirtyCb_;

    wl_listener clientCreatedListener_{};
};
