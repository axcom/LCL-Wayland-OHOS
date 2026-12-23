#include "xdg-shell-server-protocol.h"
#include "wayland_server.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

#include <hilog/log.h>

#undef LOG_TAG
#define LOG_TAG "LCLXdg"

namespace {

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

static bool hasLeft(uint32_t a) {
    return a == XDG_POSITIONER_ANCHOR_LEFT || a == XDG_POSITIONER_ANCHOR_TOP_LEFT ||
           a == XDG_POSITIONER_ANCHOR_BOTTOM_LEFT;
}
static bool hasRight(uint32_t a) {
    return a == XDG_POSITIONER_ANCHOR_RIGHT || a == XDG_POSITIONER_ANCHOR_TOP_RIGHT ||
           a == XDG_POSITIONER_ANCHOR_BOTTOM_RIGHT;
}
static bool hasTop(uint32_t a) {
    return a == XDG_POSITIONER_ANCHOR_TOP || a == XDG_POSITIONER_ANCHOR_TOP_LEFT ||
           a == XDG_POSITIONER_ANCHOR_TOP_RIGHT;
}
static bool hasBottom(uint32_t a) {
    return a == XDG_POSITIONER_ANCHOR_BOTTOM || a == XDG_POSITIONER_ANCHOR_BOTTOM_LEFT ||
           a == XDG_POSITIONER_ANCHOR_BOTTOM_RIGHT;
}

static void positioner_destroy(wl_client*, wl_resource* r) { wl_resource_destroy(r); }
static void positioner_destroyed(wl_resource* r) {
    delete static_cast<PositionerData*>(wl_resource_get_user_data(r));
}
static void positioner_set_size(wl_client*, wl_resource* r, int32_t w, int32_t h) {
    auto* p = static_cast<PositionerData*>(wl_resource_get_user_data(r));
    if (p) { p->w = std::max(1, w); p->h = std::max(1, h); }
}
static void positioner_set_anchor_rect(wl_client*, wl_resource* r, int32_t x, int32_t y,
                                       int32_t w, int32_t h) {
    auto* p = static_cast<PositionerData*>(wl_resource_get_user_data(r));
    if (p) { p->ax = x; p->ay = y; p->aw = std::max(1, w); p->ah = std::max(1, h); }
}
static void positioner_set_anchor(wl_client*, wl_resource* r, uint32_t a) {
    if (auto* p = static_cast<PositionerData*>(wl_resource_get_user_data(r))) p->anchor = a;
}
static void positioner_set_gravity(wl_client*, wl_resource* r, uint32_t g) {
    if (auto* p = static_cast<PositionerData*>(wl_resource_get_user_data(r))) p->gravity = g;
}
static void positioner_set_constraint_adjustment(wl_client*, wl_resource* r, uint32_t c) {
    if (auto* p = static_cast<PositionerData*>(wl_resource_get_user_data(r))) p->constraint = c;
}
static void positioner_set_offset(wl_client*, wl_resource* r, int32_t x, int32_t y) {
    auto* p = static_cast<PositionerData*>(wl_resource_get_user_data(r));
    if (p) { p->ox = x; p->oy = y; }
}
static void positioner_set_reactive(wl_client*, wl_resource*) {}
static void positioner_set_parent_size(wl_client*, wl_resource*, int32_t, int32_t) {}
static void positioner_set_parent_configure(wl_client*, wl_resource*, uint32_t) {}

static const struct xdg_positioner_interface kPositionerImpl = {
    .destroy = positioner_destroy,
    .set_size = positioner_set_size,
    .set_anchor_rect = positioner_set_anchor_rect,
    .set_anchor = positioner_set_anchor,
    .set_gravity = positioner_set_gravity,
    .set_constraint_adjustment = positioner_set_constraint_adjustment,
    .set_offset = positioner_set_offset,
    .set_reactive = positioner_set_reactive,
    .set_parent_size = positioner_set_parent_size,
    .set_parent_configure = positioner_set_parent_configure,
};

static bool computePopup(ToplevelState* parent, const PositionerData* p,
                         int* outX, int* outY, int* outW, int* outH) {
    if (!parent || !p) return false;
    int W = std::max(1, p->w);
    int H = std::max(1, p->h);
    // xdg-shell requires the anchor rectangle to stay inside the parent
    // surface.  A client can overhang (a submenu anchored at an LCL form
    // edge that is wider than the real surface); clamp instead of letting
    // the child land outside its parent.
    double anchorX = p->ax;
    double anchorY = p->ay;
    if (parent->w > 0) {
        if (anchorX < 0) anchorX = 0;
        else if (anchorX > parent->w - 1) anchorX = parent->w - 1;
    }
    if (parent->h > 0) {
        if (anchorY < 0) anchorY = 0;
        else if (anchorY > parent->h - 1) anchorY = parent->h - 1;
    }
    double ax = anchorX + (hasLeft(p->anchor) ? 0 : hasRight(p->anchor) ? p->aw : p->aw / 2.0);
    double ay = anchorY + (hasTop(p->anchor) ? 0 : hasBottom(p->anchor) ? p->ah : p->ah / 2.0);
    int x = (int)std::lround(ax + p->ox) - parent->geomX;
    int y = (int)std::lround(ay + p->oy) - parent->geomY;
    {   /* xdg-shell gravity names the direction the popup extends towards:
           bottom_right puts the popup's top-left corner at the anchor point,
           top_left puts its bottom-right corner there. With no gravity on an
           axis the popup is centered over the anchor point. */
        if (hasLeft(p->gravity)) x -= W;
        else if (!hasRight(p->gravity)) x -= W / 2;
        if (hasTop(p->gravity)) y -= H;
        else if (!hasBottom(p->gravity)) y -= H / 2;
    }

    auto* server = WaylandServer::GetInstance();
    int workLeft = 0, workTop = 0, workWidth = 0, workHeight = 0;
    bool haveWork = server->GetHostWorkArea(&workLeft, &workTop,
                                            &workWidth, &workHeight);
    if (!haveWork) {
        int displayWidth = 0, displayHeight = 0;
        if (server->GetHostDisplaySize(&displayWidth, &displayHeight)) {
            workLeft = 0;
            workTop = 0;
            workWidth = displayWidth;
            workHeight = displayHeight;
            haveWork = true;
        }
    }
    int parentLeft = 0, parentTop = 0;
    const bool haveParentOrigin =
        server->GetHostContentOrigin(parent->id, &parentLeft, &parentTop);

    if (haveWork && haveParentOrigin) {
        // x/y above are relative to the parent's window geometry.  Constrain
        // the popup in screen space: OutputWidth() is the primary XComponent
        // size, not the display, and a maximized secondary window (or a
        // window moved near the right/bottom edge) must not pull popups back
        // into the primary window's old rectangle.
        int screenX = parentLeft + parent->geomX + x;
        int screenY = parentTop + parent->geomY + y;

        // FLIP_Y is what the LCL widgetset requests for menus.  Flip above
        // the anchor rectangle when the popup would leave the work area.
        if ((p->constraint & XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_Y) &&
            screenY + H > workTop + workHeight) {
            int above = parentTop + (int)std::lround(p->ay + p->oy) - H;
            if (above >= workTop) screenY = above;
        }
        if (p->constraint & XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_X) {
            screenX = std::clamp(screenX, workLeft,
                                 std::max(workLeft, workLeft + workWidth - W));
        }
        if (p->constraint & XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_Y) {
            screenY = std::clamp(screenY, workTop,
                                 std::max(workTop, workTop + workHeight - H));
        }
        if (screenX < workLeft) screenX = workLeft;
        if (screenX + W > workLeft + workWidth) {
            screenX = std::max(workLeft, workLeft + workWidth - W);
        }
        if (screenY < workTop) screenY = workTop;
        if (screenY + H > workTop + workHeight) {
            screenY = std::max(workTop, workTop + workHeight - H);
        }
        x = screenX - parentLeft - parent->geomX;
        y = screenY - parentTop - parent->geomY;
    } else {
        // Before the host has reported any window geometry (very early
        // startup), keep the old output-relative behavior as a fallback.
        int ow = server->OutputWidth();
        int oh = server->OutputHeight();
        if ((p->constraint & XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_Y) &&
            y + H > oh) {
            int above = (int)std::lround(p->ay + p->oy) - H - parent->geomY;
            if (above >= 0) y = above;
        }
        if (p->constraint & XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_X) {
            x = std::clamp(x, 0, std::max(0, ow - W));
        }
        if (p->constraint & XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_Y) {
            y = std::clamp(y, 0, std::max(0, oh - H));
        }
        if (x < 0) x = 0;
        if (y < 0) y = 0;
        if (x + W > ow) x = std::max(0, ow - W);
        if (y + H > oh) y = std::max(0, oh - H);
    }
    *outX = x;
    *outY = y;
    *outW = W;
    *outH = H;
    return true;
}

static void popup_send_configure(ToplevelState* st, const PositionerData* p) {
    if (!st || !st->xdgPopup || !st->xdgSurface || !p) return;
    int x, y, w, h;
    if (!computePopup(st->parent, p, &x, &y, &w, &h)) return;
    st->popupRelX = x;
    st->popupRelY = y;
    st->x = (st->parent ? st->parent->x + st->parent->geomX : 0) + x;
    st->y = (st->parent ? st->parent->y + st->parent->geomY : 0) + y;
    xdg_popup_send_configure(st->xdgPopup, x, y, w, h);
    xdg_surface_send_configure(st->xdgSurface, WaylandServer::GetInstance()->NextSerial());
}

static void popup_destroy(wl_client*, wl_resource* r) {
    auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r));
    if (st) {
        st->xdgPopup = nullptr;
        st->mapped = false;
        WaylandServer::GetInstance()->UnregisterToplevel(st->id);
    }
    wl_resource_destroy(r);
}
static void popup_grab(wl_client*, wl_resource*, wl_resource*, uint32_t) {}
static void popup_reposition(wl_client*, wl_resource* r, wl_resource* pos, uint32_t) {
    auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r));
    auto* p = static_cast<PositionerData*>(wl_resource_get_user_data(pos));
    if (st && p) popup_send_configure(st, p);
}
static const struct xdg_popup_interface kPopupImpl = {
    .destroy = popup_destroy,
    .grab = popup_grab,
    .reposition = popup_reposition,
};

static void tl_destroy(wl_client*, wl_resource* r) {
    auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r));
    if (st) st->xdgToplevel = nullptr;
    wl_resource_destroy(r);
}
static void tl_set_parent(wl_client*, wl_resource* r, wl_resource* parent) {
    auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r));
    if (!st) return;
    st->parent = parent ? WaylandServer::GetInstance()->FindToplevelByToplevelRes(parent) : nullptr;
    // A fixed-size toplevel with a parent is a modal dialog for our purposes.
    st->modal = (st->parent != nullptr) && st->fixedSize;
}
static void tl_set_title(wl_client*, wl_resource* r, const char* title) {
    if (auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r)))
        st->title = title ? title : "";
}
static void tl_set_app_id(wl_client*, wl_resource* r, const char* app) {
    auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r));
    if (!st) return;
    st->appId = app ? app : "";
    // Resizable ShowModal windows are separate OHOS main windows, so the
    // compositor needs an explicit modality signal. Fixed-size dialogs are
    // already modal OHOS subwindows and must not toggle application modality
    // here (their normal app_id is sent on CloseModal).
    if (!st->fixedSize) {
        const std::string suffix = ".modal";
        const bool modal = st->appId.size() >= suffix.size() &&
            st->appId.compare(st->appId.size() - suffix.size(), suffix.size(),
                              suffix) == 0;
        if (modal != st->modal) {
            st->modal = modal;
            WaylandServer::GetInstance()->RequestWindowModal(st->id, modal);
        }
    }
}
static void tl_show_window_menu(wl_client*, wl_resource*, wl_resource*, uint32_t, int32_t, int32_t) {}
static void tl_move(wl_client*, wl_resource* r, wl_resource*, uint32_t) {
    if (auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r))) {
        WaylandServer::GetInstance()->RequestWindowMove(st->id);
    }
}
static void tl_resize(wl_client*, wl_resource*, wl_resource*, uint32_t, uint32_t) {}
static void tl_set_max_size(wl_client*, wl_resource* r, int32_t w, int32_t h) {
    if (auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r))) {
        st->maxW = w;
        st->maxH = h;
        st->fixedSize = (st->minW > 0 && st->minH > 0 &&
                         st->minW == st->maxW && st->minH == st->maxH);
        st->modal = (st->parent != nullptr) && st->fixedSize;
    }
}
static void tl_set_min_size(wl_client*, wl_resource* r, int32_t w, int32_t h) {
    if (auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r))) {
        st->minW = w;
        st->minH = h;
        st->fixedSize = (st->minW > 0 && st->minH > 0 &&
                         st->minW == st->maxW && st->minH == st->maxH);
        st->modal = (st->parent != nullptr) && st->fixedSize;
    }
}
static void tl_set_maximized(wl_client*, wl_resource* r) {
    if (auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r)))
        WaylandServer::GetInstance()->SetToplevelMaximized(st->id, true);
}
static void tl_unset_maximized(wl_client*, wl_resource* r) {
    if (auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r)))
        WaylandServer::GetInstance()->SetToplevelMaximized(st->id, false);
}
static void tl_set_fullscreen(wl_client*, wl_resource*, wl_resource*) {}
static void tl_unset_fullscreen(wl_client*, wl_resource*) {}
static void tl_set_minimized(wl_client*, wl_resource* r) {
    if (auto* st = static_cast<ToplevelState*>(wl_resource_get_user_data(r)))
        WaylandServer::GetInstance()->RequestWindowMinimize(st->id);
}

static const struct xdg_toplevel_interface kToplevelImpl = {
    .destroy = tl_destroy,
    .set_parent = tl_set_parent,
    .set_title = tl_set_title,
    .set_app_id = tl_set_app_id,
    .show_window_menu = tl_show_window_menu,
    .move = tl_move,
    .resize = tl_resize,
    .set_max_size = tl_set_max_size,
    .set_min_size = tl_set_min_size,
    .set_maximized = tl_set_maximized,
    .unset_maximized = tl_unset_maximized,
    .set_fullscreen = tl_set_fullscreen,
    .unset_fullscreen = tl_unset_fullscreen,
    .set_minimized = tl_set_minimized,
};

static void xs_destroy(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

static void xs_get_toplevel(wl_client* c, wl_resource* xs, uint32_t id) {
    auto* d = static_cast<XdgSurfaceData*>(wl_resource_get_user_data(xs));
    if (!d) return;
    auto* self = WaylandServer::GetInstance();
    auto st = std::make_shared<ToplevelState>();
    st->id = self->NextToplevelId();
    st->surface = d->wlSurface;
    st->xdgSurface = xs;
    st->isPopup = false;
    st->x = 0;
    st->y = 0;
    wl_resource* role = wl_resource_create(c, &xdg_toplevel_interface,
                                           wl_resource_get_version(xs), id);
    if (!role) return;
    st->xdgToplevel = role;
    wl_resource_set_implementation(role, &kToplevelImpl, st.get(), nullptr);
    d->state = st;
    self->RegisterToplevel(st);
    wl_array states;
    wl_array_init(&states);
    uint32_t* p = static_cast<uint32_t*>(wl_array_add(&states, sizeof(uint32_t)));
    if (p) *p = XDG_TOPLEVEL_STATE_ACTIVATED;
    xdg_toplevel_send_configure(role, 0, 0, &states);
    wl_array_release(&states);
    xdg_surface_send_configure(xs, self->NextSerial());
    OH_LOG_INFO(LOG_APP, "toplevel=%{public}u created", st->id);
}

static void xs_get_popup(wl_client* c, wl_resource* xs, uint32_t id,
                         wl_resource* parentXs, wl_resource* pos) {
    auto* self = WaylandServer::GetInstance();
    ToplevelState* parent = parentXs ? self->FindToplevelByXdgSurface(parentXs) : nullptr;
    auto* p = static_cast<PositionerData*>(wl_resource_get_user_data(pos));
    if (!parent || !p) {
        OH_LOG_WARN(LOG_APP, "popup without parent/positioner");
        return;
    }
    auto st = std::make_shared<ToplevelState>();
    st->id = self->NextToplevelId();
    st->surface = static_cast<XdgSurfaceData*>(wl_resource_get_user_data(xs))->wlSurface;
    st->xdgSurface = xs;
    st->isPopup = true;
    st->parent = parent;
    wl_resource* role = wl_resource_create(c, &xdg_popup_interface,
                                           wl_resource_get_version(xs), id);
    if (!role) return;
    st->xdgPopup = role;
    wl_resource_set_implementation(role, &kPopupImpl, st.get(), nullptr);
    auto* d = static_cast<XdgSurfaceData*>(wl_resource_get_user_data(xs));
    if (d) d->state = st;
    self->RegisterToplevel(st);
    popup_send_configure(st.get(), p);
    OH_LOG_INFO(LOG_APP, "popup=%{public}u parent=%{public}u pos=%{public}d,%{public}d",
                st->id, parent->id, st->popupRelX, st->popupRelY);
}

static void xs_set_window_geometry(wl_client*, wl_resource* r, int32_t x, int32_t y,
                                   int32_t w, int32_t h) {
    auto* d = static_cast<XdgSurfaceData*>(wl_resource_get_user_data(r));
    if (!d || !d->state) return;
    d->state->geomX = x;
    d->state->geomY = y;
    d->state->geomW = std::max(0, w);
    d->state->geomH = std::max(0, h);
    d->state->geomValid = w > 0 && h > 0;
}

static void xs_ack_configure(wl_client*, wl_resource*, uint32_t serial) {
    OH_LOG_INFO(LOG_APP, "ack serial=%{public}u", serial);
}

static const struct xdg_surface_interface kSurfaceImpl = {
    .destroy = xs_destroy,
    .get_toplevel = xs_get_toplevel,
    .get_popup = xs_get_popup,
    .set_window_geometry = xs_set_window_geometry,
    .ack_configure = xs_ack_configure,
};

static void xdg_surface_destroyed(wl_resource* r) {
    auto* d = static_cast<XdgSurfaceData*>(wl_resource_get_user_data(r));
    if (!d) return;
    if (d->state) {
        d->state->xdgSurface = nullptr;
        WaylandServer::GetInstance()->UnregisterToplevel(d->state->id);
    }
    delete d;
}

static void wm_destroy(wl_client*, wl_resource* r) { wl_resource_destroy(r); }
static void wm_create_positioner(wl_client* c, wl_resource* r, uint32_t id) {
    auto* p = new PositionerData();
    wl_resource* res = wl_resource_create(c, &xdg_positioner_interface,
                                          wl_resource_get_version(r), id);
    if (!res) { delete p; return; }
    wl_resource_set_implementation(res, &kPositionerImpl, p, positioner_destroyed);
}
static void wm_get_xdg_surface(wl_client* c, wl_resource* r, uint32_t id, wl_resource* surface) {
    auto* d = new XdgSurfaceData();
    d->wlSurface = surface;
    wl_resource* xs = wl_resource_create(c, &xdg_surface_interface,
                                         wl_resource_get_version(r), id);
    if (!xs) { delete d; return; }
    d->xdgSurface = xs;
    wl_resource_set_implementation(xs, &kSurfaceImpl, d, xdg_surface_destroyed);
}
static void wm_pong(wl_client*, wl_resource*, uint32_t) {}

static const struct xdg_wm_base_interface kWmBaseImpl = {
    .destroy = wm_destroy,
    .create_positioner = wm_create_positioner,
    .get_xdg_surface = wm_get_xdg_surface,
    .pong = wm_pong,
};

static void wm_bind(wl_client* c, void*, uint32_t version, uint32_t id) {
    uint32_t v = std::min<uint32_t>(version, 5);
    wl_resource* r = wl_resource_create(c, &xdg_wm_base_interface, v, id);
    if (r) wl_resource_set_implementation(r, &kWmBaseImpl, nullptr, nullptr);
}

}  // namespace

extern "C" void RegisterXdgShell(wl_display* display) {
    wl_global_create(display, &xdg_wm_base_interface, 5, nullptr, wm_bind);
}
