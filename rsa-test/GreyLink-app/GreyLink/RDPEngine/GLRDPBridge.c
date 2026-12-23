// Copyright © 2026 GreyXI LLC. All rights reserved.

//
//  GLRDPBridge.c
//  GreyLink
//
//  Embedded RDP client built on FreeRDP 3.x (libfreerdp3, libfreerdp-client3, libwinpr3)
//  using FreeRDP's software GDI. See Scripts/build-freerdp-ios.sh.
//
//  If FreeRDP's headers are not available (FreeRDP.xcframework not linked yet), this
//  file compiles to a stub so the rest of the app still builds.
//

#include "GLRDPBridge.h"

#if __has_include(<freerdp/freerdp.h>)

#include <freerdp/freerdp.h>
#include <freerdp/client.h>
#include <freerdp/constants.h>
#include <freerdp/settings.h>
#include <freerdp/input.h>
#include <freerdp/version.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/error.h>
#include <winpr/synch.h>

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    rdpClientContext common;   // must be first
    GLRDPSession *session;
} GLContext;

struct GLRDPSession {
    rdpContext *context;
    GLRDPCallbacks cb;
    pthread_t thread;
    bool thread_started;
    volatile bool stopping;
    volatile bool connected;
    pthread_mutex_t io_lock;   // serialises FreeRDP I/O between worker and input calls
};

static GLRDPSession *session_of(rdpContext *context) {
    return context ? ((GLContext *)context)->session : NULL;
}

static void report_state(GLRDPSession *s, int state, const char *message) {
    if (s && s->cb.on_state) s->cb.on_state(s->cb.user, state, message ? message : "");
}

// MARK: - Drawing

static BOOL gl_end_paint(rdpContext *context) {
    GLRDPSession *s = session_of(context);
    rdpGdi *gdi = context->gdi;
    if (!s || !gdi || !gdi->primary || !gdi->primary->hdc || !gdi->primary->hdc->hwnd) return TRUE;
    HGDI_RGN invalid = gdi->primary->hdc->hwnd->invalid;
    if (!invalid || invalid->null) return TRUE;
    if (s->cb.on_frame) {
        s->cb.on_frame(s->cb.user, gdi->primary_buffer, gdi->stride, gdi->width, gdi->height,
                       invalid->x, invalid->y, invalid->w, invalid->h);
    }
    return TRUE;
}

static BOOL gl_desktop_resize(rdpContext *context) {
    GLRDPSession *s = session_of(context);
    rdpSettings *settings = context->settings;
    const UINT32 w = freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth);
    const UINT32 h = freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight);
    if (!gdi_resize(context->gdi, w, h)) return FALSE;
    if (s && s->cb.on_resize) s->cb.on_resize(s->cb.user, w, h);
    return TRUE;
}

// MARK: - Connection callbacks

static BOOL gl_pre_connect(freerdp *instance) {
    rdpSettings *settings = instance->context->settings;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_OsMajorType, OSMAJORTYPE_IOS)) return FALSE;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_OsMinorType, OSMINORTYPE_UNSPECIFIED)) return FALSE;
    return TRUE;
}

static BOOL gl_post_connect(freerdp *instance) {
    GLRDPSession *s = session_of(instance->context);
    if (!gdi_init(instance, PIXEL_FORMAT_BGRX32)) return FALSE;
    instance->context->update->EndPaint = gl_end_paint;
    instance->context->update->DesktopResize = gl_desktop_resize;
    rdpGdi *gdi = instance->context->gdi;
    if (s && s->cb.on_resize) s->cb.on_resize(s->cb.user, gdi->width, gdi->height);
    if (s) s->connected = true;
    report_state(s, GL_RDP_STATE_CONNECTED, "Connected");
    return TRUE;
}

static void gl_post_disconnect(freerdp *instance) {
    GLRDPSession *s = session_of(instance->context);
    if (s) s->connected = false;
    gdi_free(instance);
}

static DWORD gl_verify_certificate_ex(freerdp *instance, const char *host, UINT16 port,
                                      const char *common_name, const char *subject,
                                      const char *issuer, const char *fingerprint, DWORD flags) {
    (void)flags;
    GLRDPSession *s = session_of(instance->context);
    if (!s || !s->cb.on_verify_certificate) return GL_RDP_CERT_REJECT;
    return (DWORD)s->cb.on_verify_certificate(s->cb.user, host, port, common_name, subject,
                                              issuer, fingerprint, false);
}

static DWORD gl_verify_changed_certificate_ex(freerdp *instance, const char *host, UINT16 port,
                                              const char *common_name, const char *subject,
                                              const char *issuer, const char *new_fingerprint,
                                              const char *old_subject, const char *old_issuer,
                                              const char *old_fingerprint, DWORD flags) {
    (void)old_subject; (void)old_issuer; (void)old_fingerprint; (void)flags;
    GLRDPSession *s = session_of(instance->context);
    if (!s || !s->cb.on_verify_certificate) return GL_RDP_CERT_REJECT;
    return (DWORD)s->cb.on_verify_certificate(s->cb.user, host, port, common_name, subject,
                                              issuer, new_fingerprint, true);
}

static BOOL gl_client_new(freerdp *instance, rdpContext *context) {
    (void)context;
    instance->PreConnect = gl_pre_connect;
    instance->PostConnect = gl_post_connect;
    instance->PostDisconnect = gl_post_disconnect;
    instance->VerifyCertificateEx = gl_verify_certificate_ex;
    instance->VerifyChangedCertificateEx = gl_verify_changed_certificate_ex;
    return TRUE;
}

static void gl_client_free(freerdp *instance, rdpContext *context) {
    (void)instance; (void)context;
}

// MARK: - Worker thread

static void describe_error(rdpContext *context, char *out, size_t size, const char *prefix) {
    const UINT32 code = freerdp_get_last_error(context);
    const char *name = freerdp_get_last_error_name(code);
    const char *text = freerdp_get_last_error_string(code);
    snprintf(out, size, "%s [%s] %s", prefix, name ? name : "?", text ? text : "");
}

static void *gl_worker(void *arg) {
    GLRDPSession *s = (GLRDPSession *)arg;
    freerdp *instance = s->context->instance;
    char message[512];

    report_state(s, GL_RDP_STATE_CONNECTING, "Connecting");
    if (!freerdp_connect(instance)) {
        if (s->stopping) {
            report_state(s, GL_RDP_STATE_DISCONNECTED, "Cancelled");
        } else {
            describe_error(s->context, message, sizeof message, "Connection failed:");
            report_state(s, GL_RDP_STATE_FAILED, message);
        }
        return NULL;
    }

    while (!s->stopping && !freerdp_shall_disconnect_context(s->context)) {
        HANDLE handles[MAXIMUM_WAIT_OBJECTS] = { 0 };
        const DWORD count = freerdp_get_event_handles(s->context, handles, ARRAYSIZE(handles));
        if (count == 0) break;
        const DWORD status = WaitForMultipleObjects(count, handles, FALSE, 100);
        if (status == WAIT_FAILED) break;
        pthread_mutex_lock(&s->io_lock);
        const BOOL ok = freerdp_check_event_handles(s->context);
        pthread_mutex_unlock(&s->io_lock);
        if (!ok) break;
    }

    const UINT32 code = freerdp_get_last_error(s->context);
    const bool clean = s->stopping || code == FREERDP_ERROR_SUCCESS;
    if (!clean) describe_error(s->context, message, sizeof message, "Disconnected:");
    pthread_mutex_lock(&s->io_lock);
    freerdp_disconnect(instance);
    pthread_mutex_unlock(&s->io_lock);
    report_state(s, GL_RDP_STATE_DISCONNECTED,
                 clean ? (s->stopping ? "Disconnected" : "The remote session ended") : message);
    return NULL;
}

// MARK: - Public API

bool gl_rdp_available(void) { return true; }

const char *gl_rdp_version(void) { return FREERDP_VERSION_FULL; }

GLRDPSession *gl_rdp_create(const GLRDPConfig *config, GLRDPCallbacks callbacks) {
    if (!config || !config->host) return NULL;

    RDP_CLIENT_ENTRY_POINTS entry;
    memset(&entry, 0, sizeof entry);
    entry.Size = sizeof(RDP_CLIENT_ENTRY_POINTS);
    entry.Version = RDP_CLIENT_INTERFACE_VERSION;
    entry.ContextSize = sizeof(GLContext);
    entry.ClientNew = gl_client_new;
    entry.ClientFree = gl_client_free;

    rdpContext *context = freerdp_client_context_new(&entry);
    if (!context) return NULL;

    GLRDPSession *s = calloc(1, sizeof *s);
    if (!s) { freerdp_client_context_free(context); return NULL; }
    s->context = context;
    s->cb = callbacks;
    pthread_mutex_init(&s->io_lock, NULL);
    ((GLContext *)context)->session = s;

    rdpSettings *st = context->settings;
    BOOL ok = TRUE;
    ok &= freerdp_settings_set_string(st, FreeRDP_ServerHostname, config->host);
    ok &= freerdp_settings_set_uint32(st, FreeRDP_ServerPort, config->port ? config->port : 3389);
    if (config->username && *config->username) ok &= freerdp_settings_set_string(st, FreeRDP_Username, config->username);
    if (config->password && *config->password) ok &= freerdp_settings_set_string(st, FreeRDP_Password, config->password);
    if (config->domain && *config->domain) ok &= freerdp_settings_set_string(st, FreeRDP_Domain, config->domain);

    const UINT32 width = config->width >= 640 ? (config->width & ~3u) : 1280;
    const UINT32 height = config->height >= 480 ? config->height : 720;
    ok &= freerdp_settings_set_uint32(st, FreeRDP_DesktopWidth, width);
    ok &= freerdp_settings_set_uint32(st, FreeRDP_DesktopHeight, height);
    ok &= freerdp_settings_set_uint32(st, FreeRDP_ColorDepth, 32);
    ok &= freerdp_settings_set_bool(st, FreeRDP_SoftwareGdi, TRUE);
    // Plain bitmap / surface updates through the software GDI; no dynamic channels needed.
    ok &= freerdp_settings_set_bool(st, FreeRDP_SupportGraphicsPipeline, FALSE);
    // Efficient codecs the software GDI decodes: RemoteFX and NSCodec surface commands.
    ok &= freerdp_settings_set_bool(st, FreeRDP_RemoteFxCodec, TRUE);
    ok &= freerdp_settings_set_bool(st, FreeRDP_NSCodec, TRUE);
    ok &= freerdp_settings_set_bool(st, FreeRDP_FastPathOutput, TRUE);
    ok &= freerdp_settings_set_bool(st, FreeRDP_AllowFontSmoothing, TRUE);
    ok &= freerdp_settings_set_bool(st, FreeRDP_AutoReconnectionEnabled, FALSE);
    ok &= freerdp_settings_set_bool(st, FreeRDP_ConsoleSession, config->admin_session ? TRUE : FALSE);

    // Only the core channels (rdpdr, drdynvc, rdpgfx, disp, cliprdr, …) are built in.
    // FreeRDP fails pre-connect if a setting asks for a channel that isn't built, so
    // switch off the features whose channels are left out (drives, printers, smart
    // cards, audio, RemoteApp). Clipboard is off until it is wired to UIPasteboard.
    static const FreeRDP_Settings_Keys_Bool no_channels[] = {
        FreeRDP_DeviceRedirection, FreeRDP_RedirectDrives, FreeRDP_RedirectHomeDrive,
        FreeRDP_RedirectSerialPorts, FreeRDP_RedirectParallelPorts, FreeRDP_RedirectSmartCards,
        FreeRDP_RedirectPrinters, FreeRDP_RedirectClipboard, FreeRDP_AudioPlayback,
        FreeRDP_AudioCapture, FreeRDP_MultiTouchInput, FreeRDP_SupportDisplayControl,
        FreeRDP_SupportEchoChannel, FreeRDP_SupportGeometryTracking, FreeRDP_SupportVideoOptimized,
        FreeRDP_EncomspVirtualChannel, FreeRDP_RemdeskVirtualChannel, FreeRDP_RemoteApplicationMode,
        FreeRDP_SupportSSHAgentChannel
    };
    for (size_t i = 0; i < ARRAYSIZE(no_channels); i++)
        ok &= freerdp_settings_set_bool(st, no_channels[i], FALSE);

    if (config->gateway && *config->gateway) {
        ok &= freerdp_settings_set_string(st, FreeRDP_GatewayHostname, config->gateway);
        ok &= freerdp_settings_set_bool(st, FreeRDP_GatewayEnabled, TRUE);
        ok &= freerdp_settings_set_bool(st, FreeRDP_GatewayUseSameCredentials, TRUE);
    }

    if (!ok) { gl_rdp_free(s); return NULL; }
    return s;
}

bool gl_rdp_start(GLRDPSession *s) {
    if (!s || s->thread_started) return false;
    s->stopping = false;
    if (pthread_create(&s->thread, NULL, gl_worker, s) != 0) return false;
    s->thread_started = true;
    return true;
}

void gl_rdp_stop(GLRDPSession *s) {
    if (!s) return;
    s->stopping = true;
    if (s->context) freerdp_abort_connect_context(s->context);
    if (s->thread_started) {
        pthread_join(s->thread, NULL);
        s->thread_started = false;
    }
}

void gl_rdp_free(GLRDPSession *s) {
    if (!s) return;
    gl_rdp_stop(s);
    if (s->context) freerdp_client_context_free(s->context);
    pthread_mutex_destroy(&s->io_lock);
    free(s);
}

void gl_rdp_send_mouse(GLRDPSession *s, uint16_t flags, uint16_t x, uint16_t y) {
    if (!s || !s->connected || !s->context->input) return;
    pthread_mutex_lock(&s->io_lock);
    freerdp_input_send_mouse_event(s->context->input, flags, x, y);
    pthread_mutex_unlock(&s->io_lock);
}

void gl_rdp_send_wheel(GLRDPSession *s, int16_t delta, bool horizontal, uint16_t x, uint16_t y) {
    if (!s || !s->connected || !s->context->input || delta == 0) return;
    if (delta > 255) delta = 255;
    if (delta < -255) delta = -255;
    // Rotation is a 9-bit two's-complement value; bit 8 doubles as the NEGATIVE flag.
    uint16_t flags = (uint16_t)(horizontal ? GL_PTR_HWHEEL : GL_PTR_WHEEL) | ((uint16_t)delta & 0x01FF);
    pthread_mutex_lock(&s->io_lock);
    freerdp_input_send_mouse_event(s->context->input, flags, x, y);
    pthread_mutex_unlock(&s->io_lock);
}

void gl_rdp_send_unicode(GLRDPSession *s, uint16_t code_unit) {
    if (!s || !s->connected || !s->context->input) return;
    pthread_mutex_lock(&s->io_lock);
    freerdp_input_send_unicode_keyboard_event(s->context->input, 0, code_unit);
    freerdp_input_send_unicode_keyboard_event(s->context->input, KBD_FLAGS_RELEASE, code_unit);
    pthread_mutex_unlock(&s->io_lock);
}

void gl_rdp_send_scancode(GLRDPSession *s, uint32_t scancode, bool down) {
    if (!s || !s->connected || !s->context->input) return;
    pthread_mutex_lock(&s->io_lock);
    freerdp_input_send_keyboard_event_ex(s->context->input, down ? TRUE : FALSE, FALSE, scancode);
    pthread_mutex_unlock(&s->io_lock);
}

#else  // FreeRDP not linked: stub implementation

bool gl_rdp_available(void) { return false; }
const char *gl_rdp_version(void) { return "unavailable"; }
GLRDPSession *gl_rdp_create(const GLRDPConfig *config, GLRDPCallbacks callbacks) {
    (void)config; (void)callbacks; return 0;
}
bool gl_rdp_start(GLRDPSession *session) { (void)session; return false; }
void gl_rdp_stop(GLRDPSession *session) { (void)session; }
void gl_rdp_free(GLRDPSession *session) { (void)session; }
void gl_rdp_send_mouse(GLRDPSession *s, uint16_t f, uint16_t x, uint16_t y) { (void)s; (void)f; (void)x; (void)y; }
void gl_rdp_send_wheel(GLRDPSession *s, int16_t d, bool h, uint16_t x, uint16_t y) { (void)s; (void)d; (void)h; (void)x; (void)y; }
void gl_rdp_send_unicode(GLRDPSession *s, uint16_t c) { (void)s; (void)c; }
void gl_rdp_send_scancode(GLRDPSession *s, uint32_t c, bool d) { (void)s; (void)c; (void)d; }

#endif
