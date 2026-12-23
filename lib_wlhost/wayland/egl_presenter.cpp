#include "egl_presenter.h"

#include "wayland_server.h"

#include <EGL/eglext.h>

#include <hilog/log.h>

#include <algorithm>
#include <chrono>
#include <cstring>
#include <exception>

#undef LOG_TAG
#define LOG_TAG "LCLEgl"

#ifndef EGL_OPENGL_ES3_BIT
#define EGL_OPENGL_ES3_BIT 0x0040
#endif

namespace {

std::mutex gDisplayMutex;
int gDisplayRefs = 0;
EGLDisplay gDisplay = EGL_NO_DISPLAY;

bool AcquireEglDisplay(EGLDisplay& out) {
    std::lock_guard<std::mutex> lk(gDisplayMutex);
    if (gDisplayRefs == 0) {
        EGLDisplay dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (dpy == EGL_NO_DISPLAY) {
            OH_LOG_ERROR(LOG_APP, "eglGetDisplay failed");
            return false;
        }
        EGLint major = 0, minor = 0;
        if (!eglInitialize(dpy, &major, &minor)) {
            OH_LOG_ERROR(LOG_APP, "eglInitialize failed: 0x%{public}x", eglGetError());
            return false;
        }
        gDisplay = dpy;
        const char* vendor = eglQueryString(dpy, EGL_VENDOR);
        const char* version = eglQueryString(dpy, EGL_VERSION);
        OH_LOG_INFO(LOG_APP, "EGL %{public}d.%{public}d vendor=%{public}s version=%{public}s",
                    major, minor, vendor ? vendor : "", version ? version : "");
    }
    ++gDisplayRefs;
    out = gDisplay;
    return true;
}

void ReleaseEglDisplay() {
    std::lock_guard<std::mutex> lk(gDisplayMutex);
    if (gDisplayRefs <= 0) return;
    if (--gDisplayRefs == 0 && gDisplay != EGL_NO_DISPLAY) {
        eglTerminate(gDisplay);
        gDisplay = EGL_NO_DISPLAY;
    }
}

bool ChooseConfig(EGLDisplay display, bool es3, EGLConfig& config) {
    EGLint attrs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, es3 ? EGL_OPENGL_ES3_BIT : EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_NONE,
    };
    EGLint count = 0;
    config = nullptr;
    if (!eglChooseConfig(display, attrs, &config, 1, &count) || count < 1) {
        return false;
    }
    return true;
}

const char* kVertexEs3 = R"(#version 300 es
layout(location = 0) in vec2 aPos;
layout(location = 1) in vec2 aUV;
out vec2 vUV;
void main() {
    vUV = aUV;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)";

const char* kFragmentEs3 = R"(#version 300 es
precision mediump float;
in vec2 vUV;
out vec4 oColor;
uniform sampler2D uTex;
void main() {
    // wl_shm ARGB8888 stores B,G,R,A; upload as RGBA and restore order.
    oColor = texture(uTex, vUV).bgra;
}
)";

const char* kVertexEs2 = R"(
attribute vec2 aPos;
attribute vec2 aUV;
varying vec2 vUV;
void main() {
    vUV = aUV;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)";

const char* kFragmentEs2 = R"(
precision mediump float;
varying vec2 vUV;
uniform sampler2D uTex;
void main() {
    gl_FragColor = texture2D(uTex, vUV).bgra;
}
)";

GLuint CompileShader(GLenum type, const char* source) {
    GLuint shader = glCreateShader(type);
    if (shader == 0) return 0;
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint ok = 0;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[1024] = {0};
        glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
        OH_LOG_ERROR(LOG_APP, "shader compile failed: %{public}s", log);
        glDeleteShader(shader);
        return 0;
    }
    return shader;
}

GLuint BuildProgram(bool es3, GLint& texUniform) {
    GLuint vertex = CompileShader(GL_VERTEX_SHADER, es3 ? kVertexEs3 : kVertexEs2);
    GLuint fragment = CompileShader(GL_FRAGMENT_SHADER, es3 ? kFragmentEs3 : kFragmentEs2);
    if (vertex == 0 || fragment == 0) {
        if (vertex) glDeleteShader(vertex);
        if (fragment) glDeleteShader(fragment);
        return 0;
    }
    GLuint program = glCreateProgram();
    glAttachShader(program, vertex);
    glAttachShader(program, fragment);
    glBindAttribLocation(program, 0, "aPos");
    glBindAttribLocation(program, 1, "aUV");
    glLinkProgram(program);
    glDeleteShader(vertex);
    glDeleteShader(fragment);

    GLint ok = 0;
    glGetProgramiv(program, GL_LINK_STATUS, &ok);
    if (!ok) {
        char log[1024] = {0};
        glGetProgramInfoLog(program, sizeof(log), nullptr, log);
        OH_LOG_ERROR(LOG_APP, "program link failed: %{public}s", log);
        glDeleteProgram(program);
        return 0;
    }
    texUniform = glGetUniformLocation(program, "uTex");
    return program;
}

uint64_t NowUs() {
    using namespace std::chrono;
    return (uint64_t)duration_cast<microseconds>(
        steady_clock::now().time_since_epoch()).count();
}

}  // namespace

EglPresenter::~EglPresenter() {
    Stop();
}

bool EglPresenter::Start(OHNativeWindow* window, int width, int height,
                         uint32_t waylandId) {
    if (!window || width <= 0 || height <= 0) return false;
    if (running_) return true;

    window_ = window;
    waylandId_ = waylandId;
    width_.store(width);
    height_.store(height);

    EGLDisplay display = EGL_NO_DISPLAY;
    if (!AcquireEglDisplay(display)) return false;
    display_ = display;

    bool created = false;
    for (int pass = 0; pass < 2 && !created; ++pass) {
        es3_ = (pass == 0);
        if (!ChooseConfig(display_, es3_, config_)) {
            OH_LOG_WARN(LOG_APP, "no %{public}s EGL config", es3_ ? "ES3" : "ES2");
            continue;
        }
        EGLint ctxAttrs[] = {
            EGL_CONTEXT_CLIENT_VERSION, es3_ ? 3 : 2,
            EGL_NONE,
        };
        context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, ctxAttrs);
        if (context_ == EGL_NO_CONTEXT) {
            OH_LOG_WARN(LOG_APP, "eglCreateContext(%{public}s) failed: 0x%{public}x",
                        es3_ ? "ES3" : "ES2", eglGetError());
            continue;
        }
        surface_ = eglCreateWindowSurface(
            display_, config_, reinterpret_cast<EGLNativeWindowType>(window_), nullptr);
        if (surface_ == EGL_NO_SURFACE) {
            OH_LOG_WARN(LOG_APP, "eglCreateWindowSurface failed: 0x%{public}x", eglGetError());
            eglDestroyContext(display_, context_);
            context_ = EGL_NO_CONTEXT;
            continue;
        }
        created = true;
    }

    if (!created) {
        if (context_ != EGL_NO_CONTEXT) {
            eglDestroyContext(display_, context_);
            context_ = EGL_NO_CONTEXT;
        }
        ReleaseEglDisplay();
        display_ = EGL_NO_DISPLAY;
        return false;
    }

    running_ = true;
    dirty_ = true;
    try {
        thread_ = std::thread([this] { Loop(); });
    } catch (const std::exception& e) {
        OH_LOG_ERROR(LOG_APP, "render thread creation failed: %{public}s", e.what());
        running_ = false;
        if (surface_ != EGL_NO_SURFACE) {
            eglDestroySurface(display_, surface_);
            surface_ = EGL_NO_SURFACE;
        }
        if (context_ != EGL_NO_CONTEXT) {
            eglDestroyContext(display_, context_);
            context_ = EGL_NO_CONTEXT;
        }
        ReleaseEglDisplay();
        display_ = EGL_NO_DISPLAY;
        return false;
    }

    OH_LOG_INFO(LOG_APP, "presenter start id=%{public}u %{public}dx%{public}d es3=%{public}d",
                waylandId_, width, height, es3_ ? 1 : 0);
    return true;
}

void EglPresenter::Stop() {
    {
        std::lock_guard<std::mutex> lk(mutex_);
        running_ = false;
    }
    cv_.notify_all();
    if (thread_.joinable()) thread_.join();

    if (display_ != EGL_NO_DISPLAY) {
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (surface_ != EGL_NO_SURFACE) {
            eglDestroySurface(display_, surface_);
            surface_ = EGL_NO_SURFACE;
        }
        if (context_ != EGL_NO_CONTEXT) {
            eglDestroyContext(display_, context_);
            context_ = EGL_NO_CONTEXT;
        }
        ReleaseEglDisplay();
        display_ = EGL_NO_DISPLAY;
    }
    window_ = nullptr;
    width_.store(0);
    height_.store(0);
}

void EglPresenter::SetSize(int width, int height) {
    if (width <= 0 || height <= 0) return;
    const int oldW = width_.exchange(width);
    const int oldH = height_.exchange(height);
    if (oldW == width && oldH == height) return;
    resizePending_.store(true);
    {
        std::lock_guard<std::mutex> lk(mutex_);
        dirty_ = true;
    }
    cv_.notify_all();
}

void EglPresenter::NotifyDirty() {
    {
        std::lock_guard<std::mutex> lk(mutex_);
        dirty_ = true;
    }
    cv_.notify_all();
}

bool EglPresenter::RecreateSurface(int width, int height) {
    if (display_ == EGL_NO_DISPLAY || window_ == nullptr) return false;
    if (surface_ != EGL_NO_SURFACE) {
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroySurface(display_, surface_);
        surface_ = EGL_NO_SURFACE;
    }
    surface_ = eglCreateWindowSurface(
        display_, config_, reinterpret_cast<EGLNativeWindowType>(window_), nullptr);
    if (surface_ == EGL_NO_SURFACE) {
        OH_LOG_ERROR(LOG_APP, "resize: eglCreateWindowSurface failed: 0x%{public}x",
                     eglGetError());
        return false;
    }
    if (!eglMakeCurrent(display_, surface_, surface_, context_)) {
        OH_LOG_ERROR(LOG_APP, "resize: eglMakeCurrent failed: 0x%{public}x", eglGetError());
        return false;
    }
    eglSwapInterval(display_, 1);
    glViewport(0, 0, width, height);
    // The EGL context (and therefore every texture) survives a surface
    // recreation.  Keep the slots: Present() re-presents the held frame at
    // the new window size instead of letting the compositor scale the last
    // native buffer while the client prepares a new frame.
    OH_LOG_INFO(LOG_APP, "resize id=%{public}u %{public}dx%{public}d",
                waylandId_, width, height);
    return true;
}

bool EglPresenter::EnsureResources() {
    if (glReady_) return true;
    program_ = BuildProgram(es3_, texUniform_);
    if (program_ == 0) return false;

    static const float quad[] = {
        // position      // uv (row 0 is the top of the wl_shm image)
        -1.0f, -1.0f,    0.0f, 1.0f,
         1.0f, -1.0f,    1.0f, 1.0f,
        -1.0f,  1.0f,    0.0f, 0.0f,
         1.0f, -1.0f,    1.0f, 1.0f,
         1.0f,  1.0f,    1.0f, 0.0f,
        -1.0f,  1.0f,    0.0f, 0.0f,
    };
    glGenBuffers(1, &vbo_);
    glBindBuffer(GL_ARRAY_BUFFER, vbo_);
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);

    glDisable(GL_DEPTH_TEST);
    glDisable(GL_BLEND);
    glDisable(GL_CULL_FACE);
    glDisable(GL_SCISSOR_TEST);
    // The OHOS GL stack can leave a channel masked (seen as the red channel
    // dropping out, turning white surfaces cyan on some launches).  Window
    // presentation owns all four channels, so state it explicitly here and
    // again before every draw.
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glReady_ = true;
    OH_LOG_INFO(LOG_APP, "GL resources ready id=%{public}u (%{public}s)",
                waylandId_, es3_ ? "ES3" : "ES2");
    return true;
}

bool EglPresenter::Present() {
    int frameW = 0;
    int frameH = 0;
    uint64_t uploadPx = 0;
    int uploadRects = 0;
    bool uploadFull = false;
    const uint64_t t0 = NowUs();

    // Upload directly from the compositor's committed frame.  SnapshotOne()
    // used to copy the whole 9-12 MB surface first; the profile showed that
    // copy dominating the frame, so hold frameMutex only for the upload.
    // Phase 2: only the damaged rects are uploaded; the texture keeps the
    // rest of the previous frame.  A first frame, resize, or coalesced damage
    // refreshes the whole texture.
    const bool uploaded = WaylandServer::GetInstance()->WithFrame(
        waylandId_,
        [this, &frameW, &frameH, &uploadPx, &uploadRects,
         &uploadFull](const uint8_t* data, int w, int h, int stride,
                      const FrameDamage& damage) -> bool {
            if (data == nullptr || w <= 0 || h <= 0 || stride < w * 4) {
                return false;
            }
            const int rowLen = stride / 4;

            // Reuse the slot that already holds this size; otherwise evict
            // the least recently used slot.  Keeping the previous sizes is
            // what lets a restored window show its old frame at once instead
            // of scaling the maximized frame down.
            int target = -1;
            for (int i = 0; i < kTextureSlots; ++i) {
                if (slots_[i].tex != 0 && slots_[i].w == w && slots_[i].h == h) {
                    target = i;
                    break;
                }
            }
            bool fresh = false;
            if (target < 0) {
                target = 0;
                for (int i = 1; i < kTextureSlots; ++i) {
                    if (slots_[i].stamp < slots_[target].stamp) target = i;
                }
                if (slots_[target].tex != 0) {
                    glDeleteTextures(1, &slots_[target].tex);
                    slots_[target].tex = 0;
                }
                glGenTextures(1, &slots_[target].tex);
                glBindTexture(GL_TEXTURE_2D, slots_[target].tex);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
                glTexImage2D(GL_TEXTURE_2D, 0, es3_ ? GL_RGBA8 : GL_RGBA,
                             w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
                slots_[target].w = w;
                slots_[target].h = h;
                fresh = true;
            } else {
                glBindTexture(GL_TEXTURE_2D, slots_[target].tex);
            }
            slots_[target].stamp = ++texClock_;
            curSlot_ = target;

            bool needFull = damage.full || fresh;
            glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
            glPixelStorei(GL_UNPACK_ROW_LENGTH, rowLen);

            const auto uploadFullFrame = [&]() {
                if (rowLen == w) {
                    glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, h,
                                    GL_RGBA, GL_UNSIGNED_BYTE, data);
                } else if (es3_) {
                    glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, h,
                                    GL_RGBA, GL_UNSIGNED_BYTE, data);
                } else {
                    // ES2 has no core UNPACK_ROW_LENGTH; upload row by row.
                    glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
                    for (int y = 0; y < h; ++y) {
                        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, y, w, 1,
                                        GL_RGBA, GL_UNSIGNED_BYTE,
                                        data + (size_t)y * (size_t)stride);
                    }
                    glPixelStorei(GL_UNPACK_ROW_LENGTH, rowLen);
                }
                uploadPx = (uint64_t)w * (uint64_t)h;
                uploadRects = 0;
                uploadFull = true;
            };

            if (needFull) {
                uploadFullFrame();
            } else if (es3_ && !damage.rects.empty()) {
                for (const Rect& q : damage.rects) {
                    const int x0 = std::max(0, q.x);
                    const int y0 = std::max(0, q.y);
                    const int x1 = std::min(w, q.x + q.w);
                    const int y1 = std::min(h, q.y + q.h);
                    if (x1 <= x0 || y1 <= y0) continue;
                    glTexSubImage2D(
                        GL_TEXTURE_2D, 0, x0, y0, x1 - x0, y1 - y0,
                        GL_RGBA, GL_UNSIGNED_BYTE,
                        data + (size_t)y0 * (size_t)stride +
                               (size_t)x0 * 4u);
                    uploadPx += (uint64_t)(x1 - x0) * (uint64_t)(y1 - y0);
                    ++uploadRects;
                }
                uploadFull = false;
            } else if (!damage.rects.empty()) {
                uploadFullFrame();
            } else {
                // No new damage and the texture is current.
                uploadPx = 0;
                uploadRects = 0;
                uploadFull = false;
            }

            GLenum err = glGetError();
            if (err != GL_NO_ERROR) {
                // A sub-rect upload must never leave the texture partially
                // updated; retry the whole frame once, then give up so the
                // damage stays pending for the next attempt.
                OH_LOG_WARN(LOG_APP,
                            "texture upload error id=%{public}u err=0x%{public}x; full retry",
                            waylandId_, err);
                glPixelStorei(GL_UNPACK_ROW_LENGTH, rowLen);
                uploadFullFrame();
                err = glGetError();
                if (err != GL_NO_ERROR) {
                    OH_LOG_ERROR(LOG_APP,
                                 "full texture upload failed id=%{public}u err=0x%{public}x",
                                 waylandId_, err);
                    return false;
                }
            }
            glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);

            // Sample the frame's background tone from a few points away from
            // the border.  When a grow resize exposes extra window area
            // before the client's new-size frame arrives, the uncovered strip
            // is cleared to this tone instead of black.
            float bgR = 0.94f, bgG = 0.94f, bgB = 0.94f;
            {
                const int sx[4] = { w / 2, w / 4, std::max(0, w - 8), std::max(0, w - 8) };
                const int sy[4] = { std::max(0, h - 8), std::max(0, h - 8), h / 2, h / 4 };
                float sumR = 0.0f, sumG = 0.0f, sumB = 0.0f;
                int n = 0;
                for (int k = 0; k < 4; ++k) {
                    const uint8_t* p = data + (size_t)sy[k] * (size_t)stride +
                                      (size_t)sx[k] * 4u;
                    // wl_shm ARGB8888 is B,G,R,A in memory.
                    if (p[3] < 32) continue;
                    sumR += p[2] / 255.0f;
                    sumG += p[1] / 255.0f;
                    sumB += p[0] / 255.0f;
                    ++n;
                }
                if (n > 0) {
                    bgR = sumR / n;
                    bgG = sumG / n;
                    bgB = sumB / n;
                }
            }
            slots_[target].bgR = bgR;
            slots_[target].bgG = bgG;
            slots_[target].bgB = bgB;

            frameW = w;
            frameH = h;
            return true;
        });
    const uint64_t t1 = NowUs();

    // A failed upload keeps its lease for the next attempt.  Do not show an
    // older frame or complete the client's callbacks for a frame that never
    // reached the texture.
    if (!uploaded &&
        WaylandServer::GetInstance()->HasQueuedFrame(waylandId_)) {
        return false;
    }

    int viewW = width_.load();
    int viewH = height_.load();
    if (viewW <= 0 || viewH <= 0) {
        if (frameW <= 0 || frameH <= 0) return false;
        viewW = frameW;
        viewH = frameH;
    }

    // Prefer the texture that matches the window exactly: a resize back to a
    // previously seen size then shows that frame 1:1.  Otherwise draw the
    // newest frame at its own size.  Never stretch a frame across a size
    // mismatch -- the old behaviour made the whole window content zoom on
    // maximize and shrink on restore while the client prepared the next
    // frame.
    int drawSlot = -1;
    for (int i = 0; i < kTextureSlots; ++i) {
        if (slots_[i].tex != 0 && slots_[i].w == viewW && slots_[i].h == viewH) {
            drawSlot = i;
            break;
        }
    }
    if (drawSlot < 0) {
        if (slots_[curSlot_].tex == 0) return false;
        drawSlot = curSlot_;
    }
    const int texW = slots_[drawSlot].w;
    const int texH = slots_[drawSlot].h;

    glDisable(GL_DEPTH_TEST);
    glDisable(GL_BLEND);
    glDisable(GL_CULL_FACE);
    glDisable(GL_SCISSOR_TEST);
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    // A held frame smaller than the enlarged window keeps its 1:1 top-left
    // placement; the newly exposed area is filled with the frame's own
    // background tone rather than flashing black until the next frame.
    glClearColor(slots_[drawSlot].bgR, slots_[drawSlot].bgG,
                 slots_[drawSlot].bgB, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);

    // GL's y axis points up while the OHOS surface origin is top-left.
    // Anchoring the viewport at viewH - texH keeps the texture's top-left
    // corner at the window's top-left; the surface clips any overflow when
    // the held frame is larger than the restored window.  A matched texture
    // covers the whole window as before.
    glViewport(0, viewH - texH, texW, texH);

    glUseProgram(program_);
    glBindBuffer(GL_ARRAY_BUFFER, vbo_);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 16, (const void*)0);
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 16, (const void*)8);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, slots_[drawSlot].tex);
    glUniform1i(texUniform_, 0);
    glDrawArrays(GL_TRIANGLES, 0, 6);
    const uint64_t t3 = NowUs();

    if (eglSwapBuffers(display_, surface_) != EGL_TRUE) {
        OH_LOG_ERROR(LOG_APP, "eglSwapBuffers failed: 0x%{public}x", eglGetError());
        return false;
    }
    const uint64_t t4 = NowUs();

    // A real client frame now owns the display.  Report it to the host;
    // WaylandServer rejects stale sizes (after a real resize) but accepts
    // the normal <=2px rounding difference between child-window geometry
    // and the client buffer.
    if (texW > 0 && texH > 0) {
        WaylandServer::GetInstance()->NotifyFramePresented(waylandId_, texW, texH);
    }

    // Complete the wl_surface.frame callbacks collected by the commit.  The
    // shm renderer already does this; without it LCL waits for its 200 ms
    // frame-callback timeout before painting again, which caps the EGL path
    // at ~5 fps however fast the copy/upload are.
    WaylandServer::GetInstance()->NotifyPresentedFor(waylandId_);

    lastUploadUs_ = t1 - t0;
    lastUploadPx_ = uploadPx;
    lastUploadRects_ = uploadRects;
    lastUploadFull_ = uploadFull;
    lastDrawUs_ = t3 - t1;
    lastSwapUs_ = t4 - t3;
    return true;
}

void EglPresenter::DestroyResources() {
    for (auto& slot : slots_) {
        if (slot.tex != 0) {
            glDeleteTextures(1, &slot.tex);
            slot.tex = 0;
        }
        slot.w = 0;
        slot.h = 0;
        slot.stamp = 0;
    }
    curSlot_ = 0;
    texClock_ = 0;
    if (vbo_ != 0) {
        glDeleteBuffers(1, &vbo_);
        vbo_ = 0;
    }
    if (program_ != 0) {
        glDeleteProgram(program_);
        program_ = 0;
    }
    glReady_ = false;
}

void EglPresenter::Loop() {
    if (!eglMakeCurrent(display_, surface_, surface_, context_)) {
        OH_LOG_ERROR(LOG_APP, "eglMakeCurrent failed: 0x%{public}x", eglGetError());
        return;
    }
    eglSwapInterval(display_, 1);
    if (!EnsureResources()) {
        OH_LOG_ERROR(LOG_APP, "GL init failed");
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        return;
    }

    uint64_t frames = 0;
    uint64_t sumUpload = 0, sumDraw = 0, sumSwap = 0, sumTotal = 0;
    uint64_t sumUploadPx = 0, sumRects = 0, sumFull = 0;
    uint64_t maxTotal = 0;

    while (true) {
        std::unique_lock<std::mutex> lk(mutex_);
        cv_.wait(lk, [this] { return !running_ || dirty_; });
        if (!running_) break;
        dirty_ = false;
        const bool resize = resizePending_.exchange(false);
        const int width = width_.load();
        const int height = height_.load();
        lk.unlock();

        if (resize) {
            if (!RecreateSurface(width, height)) {
                continue;
            }
        }

        const uint64_t begin = NowUs();
        const bool presented = Present();
        const uint64_t end = NowUs();
        if (!presented) continue;

        ++frames;
        sumUpload += lastUploadUs_;
        sumUploadPx += lastUploadPx_;
        sumRects += (uint64_t)lastUploadRects_;
        sumFull += lastUploadFull_ ? 1u : 0u;
        sumDraw += lastDrawUs_;
        sumSwap += lastSwapUs_;
        sumTotal += end - begin;
        if (end - begin > maxTotal) maxTotal = end - begin;

        if (frames % 60 == 0) {
            OH_LOG_INFO(LOG_APP,
                        "profile egl id=%{public}u frames=%{public}llu "
                        "upload=%{public}llu px_avg=%{public}llu rects=%{public}llu "
                        "full=%{public}llu draw=%{public}llu "
                        "swap=%{public}llu total_avg=%{public}llu total_max=%{public}llu us",
                        waylandId_, (unsigned long long)frames,
                        (unsigned long long)(sumUpload / frames),
                        (unsigned long long)(sumUploadPx / frames),
                        (unsigned long long)sumRects,
                        (unsigned long long)sumFull,
                        (unsigned long long)(sumDraw / frames),
                        (unsigned long long)(sumSwap / frames),
                        (unsigned long long)(sumTotal / frames),
                        (unsigned long long)maxTotal);
        }
    }

    if (glReady_) DestroyResources();
    eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    OH_LOG_INFO(LOG_APP, "presenter loop exit id=%{public}u", waylandId_);
}
