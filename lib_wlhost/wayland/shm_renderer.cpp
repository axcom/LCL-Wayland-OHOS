#include "shm_renderer.h"

#include "profile_util.h"
#include "wayland_server.h"

#include <native_buffer/buffer_common.h>
#include <native_window/buffer_handle.h>

#include <algorithm>
#include <chrono>
#include <climits>
#include <cstring>
#include <sys/mman.h>
#include <unistd.h>

#include <hilog/log.h>

#undef LOG_TAG
#define LOG_TAG "LCLRender"

bool ShmRenderer::Start(OHNativeWindow* window, int width, int height,
                        uint32_t waylandId) {
    if (!window || width <= 0 || height <= 0) return false;
    {
        std::lock_guard<std::mutex> lk(windowMutex_);
        window_ = window;
        width_ = width;
        height_ = height;
        waylandId_ = waylandId;
        OH_NativeWindow_NativeWindowHandleOpt(window_, SET_BUFFER_GEOMETRY, width_, height_);
        OH_NativeWindow_NativeWindowHandleOpt(window_, SET_FORMAT,
                                              NATIVEBUFFER_PIXEL_FMT_BGRA_8888);
    }
    {
        std::lock_guard<std::mutex> lk(mutex_);
        running_ = true;
        dirty_ = true;
    }
    thread_ = std::thread([this] { Loop(); });
    OH_LOG_INFO(LOG_APP, "started wayland=%{public}u %{public}dx%{public}d",
                waylandId, width, height);
    return true;
}

void ShmRenderer::Stop() {
    {
        std::lock_guard<std::mutex> lk(mutex_);
        running_ = false;
    }
    cv_.notify_all();
    if (thread_.joinable()) thread_.join();
    OH_LOG_INFO(LOG_APP, "stopped wayland=%{public}u", waylandId_);
}

void ShmRenderer::SetSize(int width, int height) {
    if (width <= 0 || height <= 0) return;
    {
        std::lock_guard<std::mutex> lk(windowMutex_);
        width_ = width;
        height_ = height;
        if (window_) {
            OH_NativeWindow_NativeWindowHandleOpt(window_, SET_BUFFER_GEOMETRY, width, height);
        }
        ++generation_;
    }
    NotifyDirty();
}

void ShmRenderer::NotifyDirty() {
    {
        std::lock_guard<std::mutex> lk(mutex_);
        dirty_ = true;
    }
    cv_.notify_one();
}

void ShmRenderer::Loop() {
    while (true) {
        int w = 0, h = 0;
        {
            std::unique_lock<std::mutex> lk(mutex_);
            cv_.wait_for(lk, std::chrono::milliseconds(16),
                         [this] { return !running_ || dirty_; });
            if (!running_) break;
            if (!dirty_) continue;
            dirty_ = false;
        }
        {
            std::lock_guard<std::mutex> lk(windowMutex_);
            w = width_;
            h = height_;
        }
        if (!DrawFrame(w, h)) {
            std::this_thread::sleep_for(std::chrono::milliseconds(16));
            NotifyDirty();
        }
    }
}

bool ShmRenderer::DrawFrame(int width, int height) {
    if (width <= 0 || height <= 0) return false;
    OHNativeWindow* win = nullptr;
    uint32_t waylandId = 0;
    {
        std::lock_guard<std::mutex> lk(windowMutex_);
        win = window_;
        waylandId = waylandId_;
    }
    if (!win) return false;

    const uint64_t p0 = wlprofile::NowUs();
    RenderSurface item;
    bool hasPixels = WaylandServer::GetInstance()->SnapshotOne(waylandId, item);
    const uint64_t p1 = wlprofile::NowUs();
    if (hasPixels) {
        // The snapshot is always a full surface starting at (0,0); scene
        // coordinates in item.x/item.y are irrelevant for a per-window blit.
        item.x = 0;
        item.y = 0;
        if (item.w > 0 && item.h > 0 && (item.w != width || item.h != height)) {
            // The client painted a new surface size; let the native buffer
            // follow it.  The XComponent keeps its own size and scales.
            {
                std::lock_guard<std::mutex> lk(windowMutex_);
                width_ = item.w;
                height_ = item.h;
            }
            OH_NativeWindow_NativeWindowHandleOpt(win, SET_BUFFER_GEOMETRY, item.w, item.h);
            width = item.w;
            height = item.h;
        }
    }

    OHNativeWindowBuffer* buffer = nullptr;
    int fenceFd = -1;
    int rc = OH_NativeWindow_NativeWindowRequestBuffer(win, &buffer, &fenceFd);
    if (rc != 0 || !buffer) {
        static std::atomic<int> s_log{0};
        if (s_log.fetch_add(1) < 5)
            OH_LOG_WARN(LOG_APP, "RequestBuffer failed rc=%{public}d", rc);
        return false;
    }
    BufferHandle* handle = OH_NativeWindow_GetBufferHandleFromNative(buffer);
    if (!handle || handle->fd < 0 || handle->size <= 0) {
        if (fenceFd >= 0) close(fenceFd);
        OH_LOG_WARN(LOG_APP, "bad buffer handle");
        return false;
    }
    void* mapped = mmap(nullptr, (size_t)handle->size, PROT_READ | PROT_WRITE,
                        MAP_SHARED, handle->fd, 0);
    if (mapped == MAP_FAILED) {
        OH_LOG_WARN(LOG_APP, "mmap failed size=%{public}d", handle->size);
        if (fenceFd >= 0) close(fenceFd);
        return false;
    }

    // Never trust the requested geometry: the consumer may still hand back a
    // buffer allocated for the previous size (or a default one).  Clamp every
    // write to what the mapped handle can actually hold, otherwise a resize
    // races the render thread and memcpy runs past the mapping (SIGSEGV).
    int dstStride = handle->stride > 0 ? handle->stride / 4 : 0;
    int bufW = handle->width > 0 ? handle->width : width;
    int bufH = handle->height > 0 ? handle->height : height;
    int drawW = std::min(width, std::min(bufW, dstStride));
    size_t rowBytes = (size_t)dstStride * 4;
    int maxRows = rowBytes > 0 ? (int)std::min<size_t>((size_t)handle->size / rowBytes,
                                                       (size_t)INT_MAX) : 0;
    int drawH = std::min(height, std::min(bufH, maxRows));
    if (drawW <= 0 || drawH <= 0 || dstStride <= 0) {
        static std::atomic<int> s_log{0};
        if (s_log.fetch_add(1) < 5)
            OH_LOG_WARN(LOG_APP, "draw clamp empty %{public}dx%{public}d handle=%{public}dx%{public}d stride=%{public}d size=%{public}d",
                        width, height, handle->width, handle->height,
                        handle->stride, handle->size);
        if (fenceFd >= 0) close(fenceFd);
        munmap(mapped, (size_t)handle->size);
        return false;
    }
    if (drawW != width || drawH != height) {
        static std::atomic<int> s_log{0};
        if (s_log.fetch_add(1) < 10)
            OH_LOG_WARN(LOG_APP, "clamped %{public}dx%{public}d -> %{public}dx%{public}d handle=%{public}dx%{public}d",
                        width, height, drawW, drawH, handle->width, handle->height);
    }

    uint32_t* dst = static_cast<uint32_t*>(mapped);
    for (int y = 0; y < drawH; ++y) {
        uint32_t* row = dst + (size_t)y * dstStride;
        for (int x = 0; x < drawW; ++x) row[x] = 0xFF202020;
    }
    const uint64_t p2 = wlprofile::NowUs();

    if (hasPixels) {
        int srcW = item.w;
        if (srcW > 0) {
            size_t srcRowBytes = (size_t)srcW * 4;
            size_t srcRows = srcRowBytes > 0 ? item.pixels.size() / srcRowBytes : 0;
            int copyW = std::min(drawW, srcW);
            int copyH = std::min(drawH, (int)std::min<size_t>(srcRows, (size_t)INT_MAX));
            for (int y = 0; y < copyH; ++y) {
                const uint32_t* srcRow = reinterpret_cast<const uint32_t*>(
                    item.pixels.data() + (size_t)y * srcRowBytes);
                uint32_t* dstRow = dst + (size_t)y * dstStride;
                memcpy(dstRow, srcRow, (size_t)copyW * 4);
            }
        }
    }

    const uint64_t p3 = wlprofile::NowUs();
    Region region{};
    region.rects = nullptr;
    region.rectNumber = 0;
    rc = OH_NativeWindow_NativeWindowFlushBuffer(win, buffer, fenceFd, region);
    if (fenceFd >= 0) close(fenceFd);
    munmap(mapped, (size_t)handle->size);
    if (rc != 0) {
        static std::atomic<int> s_log{0};
        if (s_log.fetch_add(1) < 5)
            OH_LOG_WARN(LOG_APP, "FlushBuffer failed rc=%{public}d", rc);
        return false;
    }
    // Only a real client frame counts for startup reveal; the #202020
    // fill above is just a placeholder while no client buffer exists.
    if (hasPixels && item.w > 0 && item.h > 0) {
        WaylandServer::GetInstance()->NotifyFramePresented(waylandId, item.w, item.h);
    }
    WaylandServer::GetInstance()->NotifyPresentedFor(waylandId);

    const uint64_t p4 = wlprofile::NowUs();
    static thread_local uint64_t sFrames = 0;
    static thread_local uint64_t sSnap = 0, sFill = 0, sCopy = 0, sFlush = 0;
    static thread_local uint64_t sTotal = 0, sMax = 0;
    ++sFrames;
    sSnap += p1 - p0;
    sFill += p2 - p1;
    sCopy += p3 - p2;
    sFlush += p4 - p3;
    sTotal += p4 - p0;
    if (p4 - p0 > sMax) sMax = p4 - p0;
    if (sFrames % 60 == 0) {
        OH_LOG_INFO(LOG_APP,
                    "profile shm id=%{public}u frames=%{public}llu snap=%{public}llu "
                    "fill=%{public}llu copy=%{public}llu flush=%{public}llu "
                    "total_avg=%{public}llu total_max=%{public}llu us",
                    waylandId, (unsigned long long)sFrames,
                    (unsigned long long)(sSnap / sFrames),
                    (unsigned long long)(sFill / sFrames),
                    (unsigned long long)(sCopy / sFrames),
                    (unsigned long long)(sFlush / sFrames),
                    (unsigned long long)(sTotal / sFrames),
                    (unsigned long long)sMax);
    }
    return true;
}
