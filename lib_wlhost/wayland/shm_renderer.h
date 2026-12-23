#pragma once

#include "window_renderer.h"

#include <native_window/external_window.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <thread>

// Legacy CPU path: one renderer per Wayland window.  It copies that window's
// last committed wl_shm pixels into its own OHNativeWindow (the XComponent
// surface of the matching OHOS main window or subwindow).
class ShmRenderer : public WindowRenderer {
public:
    ShmRenderer() = default;
    ~ShmRenderer() override = default;

    bool Start(OHNativeWindow* window, int width, int height, uint32_t waylandId) override;
    void Stop() override;
    void SetSize(int width, int height) override;
    void NotifyDirty() override;
    uint32_t WaylandId() const override { return waylandId_; }

private:
    void Loop();
    bool DrawFrame(int width, int height);

    OHNativeWindow* window_ = nullptr;
    uint32_t waylandId_ = 0;
    std::mutex windowMutex_;
    std::thread thread_;
    std::mutex mutex_;
    std::condition_variable cv_;
    bool running_ = false;
    bool dirty_ = true;
    int width_ = 0;
    int height_ = 0;
    uint64_t generation_ = 0;
};
