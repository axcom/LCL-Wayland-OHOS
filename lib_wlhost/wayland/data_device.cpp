// Minimal wl_data_device_manager implementation for the embedded compositor.
//
// The demo runs one client that both copies and pastes.  A full
// implementation would move data between clients over a pipe; here the same
// client already short-circuits that path (see ClipboardGetData in
// customdrawnwinapi_wayland.inc) when it owns the selection, so the
// compositor only has to publish the selection as a wl_data_offer with the
// offered mime types.
//
// Everything is single-threaded: all entry points run on the wl_event_loop
// thread.  Drag-and-drop is intentionally not implemented; start_drag is
// accepted and ignored.

#include "wayland_server.h"

#include <algorithm>
#include <cstring>
#include <string>
#include <vector>

#include <unistd.h>

#include <hilog/log.h>

#undef LOG_TAG
#define LOG_TAG "LCLDataDevice"

namespace {

struct SourceState {
    wl_resource* res = nullptr;
    std::vector<std::string> mimes;
};

struct OfferState {
    wl_resource* res = nullptr;
    wl_resource* source = nullptr;  // wl_data_source resource
};

std::vector<wl_resource*> g_devices;   // wl_data_device resources
std::vector<OfferState*> g_offers;     // offers for the current selection
SourceState* g_source = nullptr;       // current selection source

void RemoveDevice(wl_resource* r) {
    g_devices.erase(std::remove(g_devices.begin(), g_devices.end(), r),
                    g_devices.end());
}

void DestroyOffers() {
    auto offers = g_offers;
    g_offers.clear();
    for (auto* o : offers) {
        if (o->res) {
            // The resource destroy handler (OfferDestroyed) deletes the state
            // after we clear the user data, so do not delete it here too.
            wl_resource_set_user_data(o->res, nullptr);
            wl_resource_destroy(o->res);
        }
        delete o;
    }
}

void SendSelectionNull() {
    for (auto* d : g_devices) {
        if (d) wl_data_device_send_selection(d, nullptr);
    }
}

void OfferDestroyed(wl_resource* r) {
    auto* o = static_cast<OfferState*>(wl_resource_get_user_data(r));
    if (!o) return;
    g_offers.erase(std::remove(g_offers.begin(), g_offers.end(), o),
                   g_offers.end());
    delete o;
}

void OfferAccept(wl_client*, wl_resource*, uint32_t, const char*) {}
void OfferReceive(wl_client*, wl_resource* r, const char* mime, int32_t fd) {
    auto* o = static_cast<OfferState*>(wl_resource_get_user_data(r));
    if (!o || !o->source) {
        close(fd);
        return;
    }
    // Hand the write end to the source client, which writes the payload and
    // closes it.  The receiver reads until EOF.
    wl_data_source_send_send(o->source, mime, fd);
    close(fd);  // the send event took a dup of the fd
}
void OfferDestroy(wl_client*, wl_resource* r) { wl_resource_destroy(r); }
void OfferFinish(wl_client*, wl_resource*) {}
void OfferSetActions(wl_client*, wl_resource*, uint32_t, uint32_t) {}

const struct wl_data_offer_interface kOfferImpl = {
    .accept = OfferAccept,
    .receive = OfferReceive,
    .destroy = OfferDestroy,
    .finish = OfferFinish,
    .set_actions = OfferSetActions,
};

void SourceOffer(wl_client*, wl_resource* r, const char* mime) {
    auto* s = static_cast<SourceState*>(wl_resource_get_user_data(r));
    if (!s || !mime) return;
    s->mimes.emplace_back(mime);
    if (s != g_source) return;
    // Selection is already published; extend the existing offers.
    for (auto* o : g_offers) {
        if (o && o->res) wl_data_offer_send_offer(o->res, mime);
    }
}

void SourceDestroyed(wl_resource* r) {
    auto* s = static_cast<SourceState*>(wl_resource_get_user_data(r));
    if (!s) return;
    if (s == g_source) {
        g_source = nullptr;
        DestroyOffers();
        SendSelectionNull();
    }
    delete s;
}

void SourceSetActions(wl_client*, wl_resource*, uint32_t) {}

void SourceDestroy(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

const struct wl_data_source_interface kSourceImpl = {
    .offer = SourceOffer,
    .destroy = SourceDestroy,
    .set_actions = SourceSetActions,
};

void PublishSelection(wl_client* client) {
    DestroyOffers();
    if (!g_source) {
        SendSelectionNull();
        return;
    }
    uint32_t version = wl_resource_get_version(g_source->res);
    for (auto* d : g_devices) {
        if (!d) continue;
        wl_resource* offer = wl_resource_create(client, &wl_data_offer_interface,
                                                std::min<uint32_t>(version, 3), 0);
        if (!offer) continue;
        auto* state = new OfferState();
        state->res = offer;
        state->source = g_source->res;
        wl_resource_set_implementation(offer, &kOfferImpl, state, OfferDestroyed);
        wl_data_device_send_data_offer(d, offer);
        for (auto& m : g_source->mimes) {
            wl_data_offer_send_offer(offer, m.c_str());
        }
        wl_data_device_send_selection(d, offer);
        g_offers.push_back(state);
        OH_LOG_INFO(LOG_APP, "selection offer published mimes=%{public}zu",
                    g_source->mimes.size());
    }
}

void DeviceStartDrag(wl_client*, wl_resource*, wl_resource* source, wl_resource*,
                     wl_resource*, uint32_t) {
    // Drag-and-drop is not supported.  Cancel the source so a client waiting
    // for a drag result does not hang.
    if (source) wl_data_source_send_cancelled(source);
}

void DeviceSetSelection(wl_client* client, wl_resource*, wl_resource* source,
                        uint32_t) {
    if (source == (g_source ? g_source->res : nullptr)) {
        // Same source re-set (for example after another offer): refresh.
        PublishSelection(client);
        return;
    }
    if (g_source) {
        if (g_source->res != source) {
            wl_data_source_send_cancelled(g_source->res);
        }
        SourceState* old = g_source;
        g_source = nullptr;
        DestroyOffers();
        // The client owns the resource; destroy it now that it is no longer
        // the selection.  Its destroy handler sees g_source != old.
        if (old->res) wl_resource_destroy(old->res);
    }
    auto* s = source
        ? static_cast<SourceState*>(wl_resource_get_user_data(source))
        : nullptr;
    g_source = s;
    PublishSelection(client);
}

void DeviceRelease(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

void DeviceDestroyed(wl_resource* r) { RemoveDevice(r); }

const struct wl_data_device_interface kDeviceImpl = {
    .start_drag = DeviceStartDrag,
    .set_selection = DeviceSetSelection,
    .release = DeviceRelease,
};

void ManagerCreateDataSource(wl_client* client, wl_resource* mgr, uint32_t id) {
    wl_resource* res = wl_resource_create(client, &wl_data_source_interface,
                                          wl_resource_get_version(mgr), id);
    if (!res) return;
    auto* s = new SourceState();
    s->res = res;
    wl_resource_set_implementation(res, &kSourceImpl, s, SourceDestroyed);
}

void ManagerGetDataDevice(wl_client* client, wl_resource* mgr, uint32_t id,
                          wl_resource*) {
    wl_resource* res = wl_resource_create(client, &wl_data_device_interface,
                                          wl_resource_get_version(mgr), id);
    if (!res) return;
    wl_resource_set_implementation(res, &kDeviceImpl, nullptr, DeviceDestroyed);
    g_devices.push_back(res);
    // A device created after a selection already exists must learn about it.
    if (g_source) PublishSelection(client);
}

const struct wl_data_device_manager_interface kManagerImpl = {
    .create_data_source = ManagerCreateDataSource,
    .get_data_device = ManagerGetDataDevice,
};

void ManagerBind(wl_client* client, void*, uint32_t version, uint32_t id) {
    wl_resource* res = wl_resource_create(client, &wl_data_device_manager_interface,
                                          std::min<uint32_t>(version, 3), id);
    if (res) wl_resource_set_implementation(res, &kManagerImpl, nullptr, nullptr);
}

}  // namespace

extern "C" void RegisterDataDevice(wl_display* display) {
    wl_global_create(display, &wl_data_device_manager_interface, 3, nullptr,
                     ManagerBind);
}
