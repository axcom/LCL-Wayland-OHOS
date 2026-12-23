#pragma once

#include "window_renderer.h"

#include <native_window/external_window.h>

#include <EGL/egl.h>
#include <GLES3/gl3.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <thread>

// Phase 1 EGL/GLES presenter: keeps the LCL software rendering and wl_shm
// path, but presents the last frame through an EGLSurface on the OHOS
// XComponent native window instead of OH_NativeWindow_RequestBuffer() +
// mmap/memcpy/FlushBuffer().  Runtime fallback: LCL_WL_RENDERER=shm forces
// the CPU renderer.
class EglPresenter : public WindowRenderer {
public:
    EglPresenter() = default;
    ~EglPresenter() override;

    bool Start(OHNativeWindow* window, int width, int height, uint32_t waylandId) override;
    void Stop() override;
    void SetSize(int width, int height) override;
    void NotifyDirty() override;
    uint32_t WaylandId() const override { return waylandId_; }

private:
    void Loop();
    bool Present();
    bool EnsureResources();
    bool RecreateSurface(int width, int height);
    void DestroyResources();

    OHNativeWindow* window_ = nullptr;
    uint32_t waylandId_ = 0;

    std::mutex mutex_;
    std::condition_variable cv_;
    std::thread thread_;
    bool running_ = false;
    bool dirty_ = true;
    std::atomic<int> width_{0};
    std::atomic<int> height_{0};
    std::atomic<bool> resizePending_{false};

    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLConfig config_ = nullptr;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLSurface surface_ = EGL_NO_SURFACE;
    bool es3_ = true;

    GLuint program_ = 0;
    GLuint vbo_ = 0;
    GLint texUniform_ = -1;
    // One texture per recent client frame size.  Keeping the previous sizes
    // lets a restored window show the exact pre-maximize frame immediately
    // instead of scaling the maximized frame down.  Three slots cover the
    // floating size plus the intermediate sizes a WMS maximize animation can
    // produce.  All slots are touched only by the render thread.
    struct TextureSlot {
        GLuint tex = 0;
        int w = 0;
        int h = 0;
        uint64_t stamp = 0;
        // Sampled background tone of the frame (RGB 0..1), used to fill any
        // area exposed by a larger window before the new-size frame arrives.
        float bgR = 1.0f;
        float bgG = 1.0f;
        float bgB = 1.0f;
    };
    static constexpr int kTextureSlots = 3;
    TextureSlot slots_[kTextureSlots];
    int curSlot_ = 0;
    uint64_t texClock_ = 0;
    bool glReady_ = false;

    uint64_t lastUploadUs_ = 0;
    uint64_t lastUploadPx_ = 0;
    int lastUploadRects_ = 0;
    bool lastUploadFull_ = false;
    uint64_t lastDrawUs_ = 0;
    uint64_t lastSwapUs_ = 0;
};
