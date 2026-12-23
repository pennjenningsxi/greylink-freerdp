// Copyright © 2026 GreyXI LLC. All rights reserved.

//
//  GLRDPBridge.h
//  GreyLink
//
//  A small, FreeRDP-free C interface to GreyLink's embedded RDP engine.
//  Swift only sees these types; FreeRDP's own headers stay inside GLRDPBridge.c.
//  When FreeRDP.xcframework is not linked, the bridge compiles to a stub and
//  gl_rdp_available() returns false.
//

#ifndef GLRDPBridge_h
#define GLRDPBridge_h

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Session states reported through GLRDPCallbacks.on_state.
enum {
    GL_RDP_STATE_CONNECTING   = 0,
    GL_RDP_STATE_CONNECTED    = 1,
    GL_RDP_STATE_DISCONNECTED = 2,
    GL_RDP_STATE_FAILED       = 3
};

/// Certificate decisions returned from on_verify_certificate.
enum {
    GL_RDP_CERT_REJECT       = 0,
    GL_RDP_CERT_ACCEPT_ALWAYS = 1,
    GL_RDP_CERT_ACCEPT_ONCE   = 2
};

/// Pointer flags (values from MS-RDPBCGR TS_POINTER_EVENT).
enum {
    GL_PTR_WHEEL_NEGATIVE = 0x0100,
    GL_PTR_WHEEL          = 0x0200,
    GL_PTR_HWHEEL         = 0x0400,
    GL_PTR_MOVE           = 0x0800,
    GL_PTR_BUTTON1        = 0x1000,   // left
    GL_PTR_BUTTON2        = 0x2000,   // right
    GL_PTR_BUTTON3        = 0x4000,   // middle
    GL_PTR_DOWN           = 0x8000
};

/// Opaque session handle.
typedef struct GLRDPSession GLRDPSession;

/// Callbacks run on the RDP worker thread. `user` is passed back unchanged.
typedef struct {
    void *user;
    /// The framebuffer (BGRX, 4 bytes per pixel) changed inside the given rectangle.
    void (*on_frame)(void *user, const uint8_t *buffer, uint32_t stride,
                     uint32_t width, uint32_t height,
                     int32_t x, int32_t y, int32_t w, int32_t h);
    /// The remote desktop size changed (also sent once after connecting).
    void (*on_resize)(void *user, uint32_t width, uint32_t height);
    /// Ask whether to trust the server's certificate. May block until the user answers.
    int (*on_verify_certificate)(void *user, const char *host, uint16_t port,
                                 const char *common_name, const char *subject,
                                 const char *issuer, const char *fingerprint,
                                 bool changed);
    /// Connection state changes, with a human-readable message.
    void (*on_state)(void *user, int state, const char *message);
} GLRDPCallbacks;

typedef struct {
    const char *host;
    uint16_t port;
    const char *username;   // may be NULL
    const char *password;   // may be NULL
    const char *domain;     // may be NULL
    const char *gateway;    // RD Gateway host, may be NULL
    uint32_t width;         // requested desktop size in pixels
    uint32_t height;
    bool admin_session;     // connect to the console / admin session
} GLRDPConfig;

/// True when the app was built with FreeRDP linked in.
bool gl_rdp_available(void);
/// FreeRDP version string, or "unavailable".
const char *gl_rdp_version(void);

GLRDPSession *gl_rdp_create(const GLRDPConfig *config, GLRDPCallbacks callbacks);
/// Starts the connection on a background thread.
bool gl_rdp_start(GLRDPSession *session);
/// Aborts / disconnects and waits for the worker thread to finish.
void gl_rdp_stop(GLRDPSession *session);
void gl_rdp_free(GLRDPSession *session);

/// Input (safe to call from any thread while connected).
void gl_rdp_send_mouse(GLRDPSession *session, uint16_t flags, uint16_t x, uint16_t y);
/// Wheel: delta in RDP units (120 = one notch). Positive = up / right.
void gl_rdp_send_wheel(GLRDPSession *session, int16_t delta, bool horizontal, uint16_t x, uint16_t y);
/// One UTF-16 code unit, sent as key down + key up.
void gl_rdp_send_unicode(GLRDPSession *session, uint16_t code_unit);
/// A PC/AT set-1 scancode; add 0x100 for extended (E0) keys.
void gl_rdp_send_scancode(GLRDPSession *session, uint32_t scancode, bool down);

#ifdef __cplusplus
}
#endif

#endif /* GLRDPBridge_h */
