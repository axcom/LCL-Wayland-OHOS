#pragma once

#include <native_window/external_window.h>

#include <cstdint>

// Common interface for the final presentation backend of one Wayland window.
// Both the legacy CPU shm path and the optional EGL/GLES presenter implement
// it, so WaylandServer/WindowHost can stay backend-agnostic.
class WindowRenderer {
public:
    virtual ~WindowRenderer() = default;

    virtual bool Start(OHNativeWindow* window, int width, int height,
                       uint32_t waylandId) = 0;
    virtual void Stop() = 0;
    virtual void SetSize(int width, int height) = 0;
    virtual void NotifyDirty() = 0;
    virtual uint32_t WaylandId() const = 0;
};
