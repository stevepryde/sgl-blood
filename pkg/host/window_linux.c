// SPDX-License-Identifier: MIT OR Apache-2.0
// Pull-based Linux X11/Xlib window host for Blood games (zero X11 dev-header dependency).
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "gpu_host.h"

#include <dlfcn.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum {
    EVENT_QUEUE_CAP = 512,
    FLAG_FULLSCREEN = 1,
    FLAG_SRGB_SURFACE = 2,
    FLAG_FIXED_SIZE = 4,

    // X11 event types and masks (stable X11 protocol constants).
    X_KeyPress = 2,
    X_KeyRelease = 3,
    X_ButtonPress = 4,
    X_ButtonRelease = 5,
    X_MotionNotify = 6,
    X_FocusIn = 9,
    X_FocusOut = 10,
    X_VisibilityNotify = 15,
    X_UnmapNotify = 18,
    X_MapNotify = 19,
    X_ConfigureNotify = 22,
    X_ClientMessage = 33,

    X_ShiftMask = 1 << 0,
    X_ControlMask = 1 << 2,
    X_Mod1Mask = 1 << 3,
    X_Mod4Mask = 1 << 6,

    X_KeyPressMask = 1L << 0,
    X_KeyReleaseMask = 1L << 1,
    X_ButtonPressMask = 1L << 2,
    X_ButtonReleaseMask = 1L << 3,
    X_PointerMotionMask = 1L << 6,
    X_VisibilityChangeMask = 1L << 16,
    X_StructureNotifyMask = 1L << 17,
    X_FocusChangeMask = 1L << 21,

    X_VisibilityFullyObscured = 2,
    X_SubstructureRedirectMask = 1L << 20,
    X_SubstructureNotifyMask = 1L << 19,
    X_PropModeReplace = 0,
    X_PMinSize = 1L << 4,
    X_PMaxSize = 1L << 5,
};

typedef unsigned long XID;
typedef XID Window;
typedef struct { unsigned long pixel; unsigned short red, green, blue; char flags, pad; } XColor;
typedef unsigned long Atom;
typedef unsigned long KeySym;
typedef struct _XDisplay Display;
typedef struct _XIC *XIC;
typedef struct _XIM *XIM;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
    Window root;
    Window subwindow;
    unsigned long time;
    int x, y;
    int x_root, y_root;
    unsigned int state;
    unsigned int keycode;
    int same_screen;
} XKeyEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
    Window root;
    Window subwindow;
    unsigned long time;
    int x, y;
    int x_root, y_root;
    unsigned int state;
    unsigned int button;
    int same_screen;
} XButtonEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
    Window root;
    Window subwindow;
    unsigned long time;
    int x, y;
    int x_root, y_root;
    unsigned int state;
    char is_hint;
    int same_screen;
} XMotionEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window event;
    Window window;
    int x, y;
    int width, height;
    int border_width;
    Window above;
    int override_redirect;
} XConfigureEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
    int state;
} XVisibilityEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
    Atom message_type;
    int format;
    union {
        char b[20];
        short s[10];
        long l[5];
    } data;
} XClientMessageEvent;

typedef union {
    int type;
    XKeyEvent xkey;
    XButtonEvent xbutton;
    XMotionEvent xmotion;
    XConfigureEvent xconfigure;
    XVisibilityEvent xvisibility;
    XClientMessageEvent xclient;
    long pad[24];
} XEvent;

typedef struct {
    long flags;
    int x, y;
    int width, height;
    int min_width, min_height;
    int max_width, max_height;
    int width_inc, height_inc;
    struct { int x, y; } min_aspect, max_aspect;
    int base_width, base_height;
    int win_gravity;
} XSizeHints;

typedef struct {
    int x, y, width, height, border_width, depth;
    void *visual;
    Window root;
    int c_class, bit_gravity, win_gravity, backing_store;
    unsigned long backing_planes, backing_pixel;
    int save_under;
    XID colormap;
    int map_installed, map_state;
    long all_event_masks, your_event_mask, do_not_propagate_mask;
    int override_redirect;
    void *screen;
} XWindowAttributes;

typedef struct {
    void *lib;
    Display *(*OpenDisplay)(const char *);
    int (*CloseDisplay)(Display *);
    int (*DefaultScreen)(Display *);
    Window (*RootWindow)(Display *, int);
    Window (*CreateSimpleWindow)(Display *, Window, int, int, unsigned int, unsigned int,
                                 unsigned int, unsigned long, unsigned long);
    int (*DestroyWindow)(Display *, Window);
    int (*SelectInput)(Display *, Window, long);
    int (*MapWindow)(Display *, Window);
    int (*Flush)(Display *);
    int (*Pending)(Display *);
    int (*NextEvent)(Display *, XEvent *);
    int (*PeekEvent)(Display *, XEvent *);
    int (*ConnectionNumber)(Display *);
    Atom (*InternAtom)(Display *, const char *, int);
    int (*SetWMProtocols)(Display *, Window, Atom *, int);
    int (*StoreName)(Display *, Window, const char *);
    int (*ChangeProperty)(Display *, Window, Atom, Atom, int, int, const unsigned char *, int);
    int (*SendEvent)(Display *, Window, int, long, XEvent *);
    XSizeHints *(*AllocSizeHints)(void);
    void (*SetWMNormalHints)(Display *, Window, XSizeHints *);
    int (*Free)(void *);
    int (*GetWindowAttributes)(Display *, Window, XWindowAttributes *);
    int (*LookupString)(XKeyEvent *, char *, int, KeySym *, void *);
    KeySym (*LookupKeysym)(XKeyEvent *, int);
    char *(*ResourceManagerString)(Display *);
    int (*DisplayWidth)(Display *, int);
    int (*DisplayHeight)(Display *, int);
    int (*MoveWindow)(Display *, Window, int, int);
    int (*GrabPointer)(Display *, Window, int, unsigned int, int, int, Window, XID, unsigned long);
    int (*UngrabPointer)(Display *, unsigned long);
    int (*WarpPointer)(Display *, Window, Window, int, int, unsigned int, unsigned int, int, int);
    XID (*CreateBitmapFromData)(Display *, XID, const char *, unsigned int, unsigned int);
    XID (*CreatePixmapCursor)(Display *, XID, XID, XColor *, XColor *, unsigned int, unsigned int);
    int (*FreePixmap)(Display *, XID);
    int (*FreeCursor)(Display *, XID);
    unsigned long (*NextRequest)(Display *);
    int (*GetInputFocus)(Display *, Window *, int *);
} X11Api;

static X11Api g_x11;

static bool load_x11(void) {
    if (g_x11.lib) return true;
    void *lib = dlopen("libX11.so.6", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) lib = dlopen("libX11.so", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) return false;
#define XLOAD(name) do { *(void **)(&g_x11.name) = dlsym(lib, "X" #name); if (!g_x11.name) { dlclose(lib); memset(&g_x11, 0, sizeof(g_x11)); return false; } } while (0)
    XLOAD(OpenDisplay);
    XLOAD(CloseDisplay);
    XLOAD(DefaultScreen);
    XLOAD(RootWindow);
    XLOAD(CreateSimpleWindow);
    XLOAD(DestroyWindow);
    XLOAD(SelectInput);
    XLOAD(MapWindow);
    XLOAD(Flush);
    XLOAD(Pending);
    XLOAD(NextEvent);
    XLOAD(PeekEvent);
    XLOAD(ConnectionNumber);
    XLOAD(InternAtom);
    XLOAD(SetWMProtocols);
    XLOAD(StoreName);
    XLOAD(ChangeProperty);
    XLOAD(SendEvent);
    XLOAD(AllocSizeHints);
    XLOAD(SetWMNormalHints);
    XLOAD(Free);
    XLOAD(GetWindowAttributes);
    XLOAD(LookupString);
    XLOAD(LookupKeysym);
    XLOAD(ResourceManagerString);
    XLOAD(DisplayWidth);
    XLOAD(DisplayHeight);
    XLOAD(MoveWindow);
#undef XLOAD
    // Older or partial Xlib installations can still run an unlocked window.
#define XOPTIONAL(name) (*(void **)(&g_x11.name) = dlsym(lib, "X" #name))
    XOPTIONAL(GrabPointer);
    XOPTIONAL(UngrabPointer);
    XOPTIONAL(WarpPointer);
    XOPTIONAL(CreateBitmapFromData);
    XOPTIONAL(CreatePixmapCursor);
    XOPTIONAL(FreePixmap);
    XOPTIONAL(FreeCursor);
    XOPTIONAL(NextRequest);
    XOPTIONAL(GetInputFocus);
#undef XOPTIONAL
    g_x11.lib = lib;
    return true;
}

typedef struct {
    Display *display;
    Window window;
    Atom wm_delete;
    Atom net_wm_name;
    Atom utf8_string;
    Atom net_wm_state;
    Atom net_wm_state_fullscreen;
    uint64_t gpu;
    uint32_t width;
    uint32_t height;
    float scale;
    uint32_t format_code;
    bool configured;
    bool focused;
    bool cursor_locked;
    bool occluded;
    bool fullscreen;
    unsigned long warp_serial;
    int warp_x, warp_y;
    bool has_pointer;
    float last_x;
    float last_y;
    uint32_t buttons;
    SglHostEvent events[EVENT_QUEUE_CAP];
    uint32_t ev_head;
    uint32_t ev_count;
} SglWindowHost;

static void push_event(SglWindowHost *w, SglHostEvent ev) {
    if (!w) return;
    if (w->ev_count == EVENT_QUEUE_CAP) {
        w->ev_head = (w->ev_head + 1) % EVENT_QUEUE_CAP;
        w->ev_count--;
    }
    uint32_t tail = (w->ev_head + w->ev_count) % EVENT_QUEUE_CAP;
    w->events[tail] = ev;
    w->ev_count++;
}

static void center_cursor(SglWindowHost *w) {
    w->warp_serial = g_x11.NextRequest(w->display);
    w->warp_x = (int)(w->width / 2);
    w->warp_y = (int)(w->height / 2);
    g_x11.WarpPointer(w->display, 0, w->window, 0, 0, 0, 0, w->warp_x, w->warp_y);
    g_x11.Flush(w->display);
}

static void unlock_cursor(SglWindowHost *w) {
    if (!w->cursor_locked) return;
    g_x11.UngrabPointer(w->display, 0);
    g_x11.Flush(w->display);
    w->has_pointer = false;
    w->cursor_locked = false;
}

void sgl_host_window_set_cursor_locked(uint64_t handle, int32_t locked) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (!w || w->cursor_locked == (locked != 0)) return;
    if (locked) {
        if (!w->focused) return;
        if (!g_x11.GetInputFocus || !g_x11.GrabPointer || !g_x11.UngrabPointer || !g_x11.WarpPointer ||
            !g_x11.CreateBitmapFromData || !g_x11.CreatePixmapCursor || !g_x11.FreePixmap ||
            !g_x11.FreeCursor || !g_x11.NextRequest) return;
        Window focus = 0;
        int revert = 0;
        g_x11.GetInputFocus(w->display, &focus, &revert);
        if (focus != w->window) {
            w->focused = false;
            return;
        }
        Display *d = w->display;
        XID mask = g_x11.CreateBitmapFromData(d, w->window, "", 1, 1);
        if (!mask) return;
        XColor black = {0};
        XID cursor = g_x11.CreatePixmapCursor(d, mask, mask, &black, &black, 0, 0);
        g_x11.FreePixmap(d, mask);
        if (!cursor) return;
        // GrabModeAsync on both devices. The server holds the cursor until ungrab.
        int status = g_x11.GrabPointer(d, w->window, 0, X_PointerMotionMask | X_ButtonPressMask |
                                       X_ButtonReleaseMask, 1, 1, w->window, cursor, 0);
        g_x11.FreeCursor(d, cursor);
        if (status != 0) return;
        center_cursor(w);
        w->has_pointer = false;
        w->cursor_locked = true;
    } else {
        unlock_cursor(w);
    }
    push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_POINTER_LOCK, .a = w->cursor_locked});
}

int32_t sgl_host_window_cursor_locked(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    return w && w->cursor_locked;
}

static uint32_t map_modifiers(unsigned int state) {
    uint32_t m = 0;
    if (state & X_ShiftMask) m |= 0x20000u;
    if (state & X_ControlMask) m |= 0x40000u;
    if (state & X_Mod1Mask) m |= 0x80000u;
    if (state & X_Mod4Mask) m |= 0x100000u;
    return m;
}

// Map X11 KeySym to SGL's canonical key codes (matching sgl.host.KEY_*).
static uint32_t map_keysym(KeySym ks) {
    if (ks >= 'A' && ks <= 'Z') ks = ks - 'A' + 'a';
    switch (ks) {
        case 'a': return 0;
        case 's': return 1;
        case 'd': return 2;
        case 'f': return 3;
        case 'h': return 4;
        case 'g': return 5;
        case 'z': return 6;
        case 'x': return 7;
        case 'c': return 8;
        case 'v': return 9;
        case 0x00a7: /* section */ return 10;
        case 'b': return 11;
        case 'q': return 12;
        case 'w': return 13;
        case 'e': return 14;
        case 'r': return 15;
        case 'y': return 16;
        case 't': return 17;
        case '1': return 18;
        case '2': return 19;
        case '3': return 20;
        case '4': return 21;
        case '6': return 22;
        case '5': return 23;
        case '=': return 24;
        case '9': return 25;
        case '7': return 26;
        case '-': return 27;
        case '8': return 28;
        case '0': return 29;
        case ']': return 30;
        case 'o': return 31;
        case 'u': return 32;
        case '[': return 33;
        case 'i': return 34;
        case 'p': return 35;
        case 0xff0d: /* Return */ return 36;
        case 'l': return 37;
        case 'j': return 38;
        case '\'': return 39;
        case 'k': return 40;
        case ';': return 41;
        case '\\': return 42;
        case ',': return 43;
        case '/': return 44;
        case 'n': return 45;
        case 'm': return 46;
        case '.': return 47;
        case 0xff09: /* Tab */ return 48;
        case ' ': return 49;
        case '`': return 50;
        case 0xff08: /* BackSpace */ return 51;
        case 0xff1b: /* Escape */ return 53;
        case 0xffec: /* Super_R */ return 54;
        case 0xffeb: /* Super_L */ return 55;
        case 0xffe1: /* Shift_L */ return 56;
        case 0xffe5: /* Caps_Lock */ return 57;
        case 0xffe9: /* Alt_L */ return 58;
        case 0xffe3: /* Control_L */ return 59;
        case 0xffe2: /* Shift_R */ return 60;
        case 0xffea: /* Alt_R */ return 61;
        case 0xffe4: /* Control_R */ return 62;
        // LookupKeysym at level zero often returns keypad navigation symbols
        // even with Num Lock on. Keep the keypad distinct from navigation.
        case 0xff9f: /* KP_Delete */
        case 0xffae: /* KP_Decimal */ return 65;
        case 0xffaa: /* KP_Multiply */ return 67;
        case 0xffab: /* KP_Add */ return 69;
        case 0xff7f: /* Num_Lock */
        case 0xff0b: /* Clear */ return 71;
        case 0xffaf: /* KP_Divide */ return 75;
        case 0xff8d: /* KP_Enter */ return 76;
        case 0xffad: /* KP_Subtract */ return 78;
        case 0xffbd: /* KP_Equal */ return 81;
        case 0xff9e: /* KP_Insert */
        case 0xffb0: /* KP_0 */ return 82;
        case 0xff9c: /* KP_End */
        case 0xffb1: /* KP_1 */ return 83;
        case 0xff99: /* KP_Down */
        case 0xffb2: /* KP_2 */ return 84;
        case 0xff9b: /* KP_Page_Down */
        case 0xffb3: /* KP_3 */ return 85;
        case 0xff96: /* KP_Left */
        case 0xffb4: /* KP_4 */ return 86;
        case 0xff9d: /* KP_Begin */
        case 0xffb5: /* KP_5 */ return 87;
        case 0xff98: /* KP_Right */
        case 0xffb6: /* KP_6 */ return 88;
        case 0xff95: /* KP_Home */
        case 0xffb7: /* KP_7 */ return 89;
        case 0xff97: /* KP_Up */
        case 0xffb8: /* KP_8 */ return 91;
        case 0xff9a: /* KP_Page_Up */
        case 0xffb9: /* KP_9 */ return 92;
        case 0xffbe: /* F1 */ return 122;
        case 0xffbf: /* F2 */ return 120;
        case 0xffc0: /* F3 */ return 99;
        case 0xffc1: /* F4 */ return 118;
        case 0xffc2: /* F5 */ return 96;
        case 0xffc3: /* F6 */ return 97;
        case 0xffc4: /* F7 */ return 98;
        case 0xffc5: /* F8 */ return 100;
        case 0xffc6: /* F9 */ return 101;
        case 0xffc7: /* F10 */ return 109;
        case 0xffc8: /* F11 */ return 103;
        case 0xffc9: /* F12 */ return 111;
        case 0xffca: /* F13 */ return 105;
        case 0xffcb: /* F14 */ return 107;
        case 0xffcc: /* F15 */ return 113;
        case 0xffcd: /* F16 */ return 106;
        case 0xffce: /* F17 */ return 64;
        case 0xffcf: /* F18 */ return 79;
        case 0xffd0: /* F19 */ return 80;
        case 0xffd1: /* F20 */ return 90;
        case 0xff63: /* Insert */
        case 0xff6a: /* Help */ return 114;
        case 0xff50: /* Home */ return 115;
        case 0xff55: /* Page_Up */ return 116;
        case 0xffff: /* Delete */ return 117;
        case 0xff57: /* End */ return 119;
        case 0xff56: /* Page_Down */ return 121;
        case 0xff51: /* Left */ return 123;
        case 0xff53: /* Right */ return 124;
        case 0xff54: /* Down */ return 125;
        case 0xff52: /* Up */ return 126;
        default: return UINT32_MAX;
    }
}

static float detect_scale(Display *dpy) {
    const char *env = getenv("SGL_SCALE");
    if (env && *env) {
        float v = strtof(env, NULL);
        if (v >= 1.0f && v <= 8.0f) return v;
    }
    char *rms = g_x11.ResourceManagerString(dpy);
    if (rms) {
        const char *p = strstr(rms, "Xft.dpi:");
        if (p) {
            float dpi = strtof(p + 8, NULL);
            if (dpi >= 72.0f && dpi <= 768.0f) {
                float s = dpi / 96.0f;
                return s < 1.0f ? 1.0f : s;
            }
        }
    }
    return 1.0f;
}

static bool configure_surface(SglWindowHost *w, uint32_t width, uint32_t height, float scale) {
    if (!w || !w->gpu || !width || !height) return false;
    w->width = width;
    w->height = height;
    w->scale = scale > 0.0f ? scale : 1.0f;
    w->configured = sgl_host_surface_configure(w->gpu, width, height, w->format_code) != 0;
    return w->configured;
}

static void send_fullscreen_state(SglWindowHost *w, bool enable) {
    if (!w || !w->display || !w->net_wm_state || !w->net_wm_state_fullscreen) return;
    XEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.xclient.type = X_ClientMessage;
    ev.xclient.window = w->window;
    ev.xclient.message_type = w->net_wm_state;
    ev.xclient.format = 32;
    ev.xclient.data.l[0] = enable ? 1 : 0; // _NET_WM_STATE_ADD / REMOVE
    ev.xclient.data.l[1] = (long)w->net_wm_state_fullscreen;
    ev.xclient.data.l[3] = 1; // Normal app source
    int screen = g_x11.DefaultScreen(w->display);
    g_x11.SendEvent(w->display, g_x11.RootWindow(w->display, screen), 0,
                    X_SubstructureRedirectMask | X_SubstructureNotifyMask, &ev);
    g_x11.Flush(w->display);
    w->fullscreen = enable;
}

static void handle_xevent(SglWindowHost *w, XEvent *ev, bool repeat) {
    switch (ev->type) {
        case X_KeyPress:
        case X_KeyRelease: {
            bool down = ev->type == X_KeyPress;
            KeySym ks = g_x11.LookupKeysym(&ev->xkey, 0);
            uint32_t code = map_keysym(ks);
            uint32_t mods = map_modifiers(ev->xkey.state);
            // Unknown keysyms can still produce text, but are not SGL key codes.
            if (code != UINT32_MAX) {
                push_event(w, (SglHostEvent){
                    .kind = SGL_HOST_EVENT_KEY,
                    .a = code,
                    .b = (down ? 1u : 0u) | (repeat ? 2u : 0u),
                    .c = mods,
                });
            }
            if (down && !(mods & (0x40000u | 0x100000u))) {
                char buf[16];
                KeySym dummy = 0;
                int n = g_x11.LookupString(&ev->xkey, buf, (int)sizeof(buf) - 1, &dummy, NULL);
                for (int i = 0; i < n; ++i) {
                    unsigned char ch = (unsigned char)buf[i];
                    if (ch >= 32 && ch != 127) {
                        push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_TEXT, .a = ch});
                    }
                }
            }
            break;
        }
        case X_ButtonPress:
        case X_ButtonRelease: {
            bool down = ev->type == X_ButtonPress;
            unsigned int btn = ev->xbutton.button;
            if (down && (btn == 4 || btn == 5 || btn == 6 || btn == 7)) {
                float dx = btn == 6 ? 1.0f : (btn == 7 ? -1.0f : 0.0f);
                float dy = btn == 4 ? 1.0f : (btn == 5 ? -1.0f : 0.0f);
                push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_SCROLL, .dx = dx, .dy = dy});
                break;
            }
            int mapped = -1;
            if (btn == 1) mapped = 0;
            else if (btn == 3) mapped = 1;
            else if (btn == 2) mapped = 2;
            else if (btn >= 8 && btn < 32) mapped = (int)(btn - 5);
            if (mapped >= 0) {
                uint32_t bit = 1u << (uint32_t)mapped;
                if (down) w->buttons |= bit;
                else w->buttons &= ~bit;
                push_event(w, (SglHostEvent){
                    .kind = SGL_HOST_EVENT_MOUSE_BUTTON,
                    .a = (uint32_t)mapped,
                    .b = down ? 1u : 0u,
                    .c = w->buttons,
                    .x = (float)ev->xbutton.x,
                    .y = (float)ev->xbutton.y,
                });
            }
            break;
        }
        case X_MotionNotify: {
            float x = (float)ev->xmotion.x;
            float y = (float)ev->xmotion.y;
            // In-flight motion before a recenter still belongs to the old origin,
            // including a queued center warp arriving just after unlock.
            if (w->warp_serial && ev->xmotion.serial >= w->warp_serial) {
                w->warp_serial = 0;
                w->last_x = (float)w->warp_x;
                w->last_y = (float)w->warp_y;
                w->has_pointer = true;
                if (!w->cursor_locked && x == w->last_x && y == w->last_y) break;
            }
            float dx = w->has_pointer ? x - w->last_x : 0.0f;
            float dy = w->has_pointer ? y - w->last_y : 0.0f;
            if (w->cursor_locked && dx == 0 && dy == 0) break;
            w->last_x = x;
            w->last_y = y;
            w->has_pointer = true;
            push_event(w, (SglHostEvent){
                .kind = SGL_HOST_EVENT_POINTER_MOVE,
                .c = w->buttons,
                .x = x,
                .y = y,
                .dx = dx,
                .dy = dy,
            });
            break;
        }
        case X_ConfigureNotify: {
            uint32_t nw = ev->xconfigure.width > 0 ? (uint32_t)ev->xconfigure.width : 1u;
            uint32_t nh = ev->xconfigure.height > 0 ? (uint32_t)ev->xconfigure.height : 1u;
            if (nw != w->width || nh != w->height) {
                w->configured = false;
                w->width = nw;
                w->height = nh;
                push_event(w, (SglHostEvent){
                    .kind = SGL_HOST_EVENT_RESIZE,
                    .a = nw,
                    .b = nh,
                    .x = w->scale,
                });
            }
            break;
        }
        case X_FocusIn:
            w->focused = true;
            push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_FOCUS, .a = 1});
            break;
        case X_FocusOut:
            w->focused = false;
            sgl_host_window_set_cursor_locked((uint64_t)(uintptr_t)w, 0);
            w->buttons = 0;
            push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_FOCUS, .a = 0});
            break;
        case X_VisibilityNotify: {
            bool occ = ev->xvisibility.state == X_VisibilityFullyObscured;
            if (occ != w->occluded) {
                w->occluded = occ;
                push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_OCCLUDED, .a = occ ? 1u : 0u});
            }
            break;
        }
        case X_UnmapNotify:
            sgl_host_window_set_cursor_locked((uint64_t)(uintptr_t)w, 0);
            if (!w->occluded) {
                w->occluded = true;
                push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_OCCLUDED, .a = 1});
            }
            break;
        case X_MapNotify:
            if (w->occluded) {
                w->occluded = false;
                push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_OCCLUDED, .a = 0});
            }
            break;
        case X_ClientMessage:
            if ((Atom)ev->xclient.data.l[0] == w->wm_delete) {
                push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_CLOSE});
            }
            break;
        default:
            break;
    }
}

uint64_t sgl_host_window_open(const uint8_t *title, size_t title_len, uint32_t width, uint32_t height,
                              uint32_t min_w, uint32_t min_h, uint32_t flags) {
    if (!load_x11()) return 0;
    Display *dpy = g_x11.OpenDisplay(NULL);
    if (!dpy) return 0;

    SglWindowHost *w = calloc(1, sizeof(*w));
    if (!w) {
        g_x11.CloseDisplay(dpy);
        return 0;
    }
    int screen = g_x11.DefaultScreen(dpy);
    Window root = g_x11.RootWindow(dpy, screen);
    uint32_t ww = width ? width : 1024u;
    uint32_t hh = height ? height : 640u;

    Window win = g_x11.CreateSimpleWindow(dpy, root, 0, 0, ww, hh, 0, 0, 0);
    if (!win) {
        free(w);
        g_x11.CloseDisplay(dpy);
        return 0;
    }
    w->display = dpy;
    w->window = win;
    w->scale = detect_scale(dpy);
    w->format_code = (flags & FLAG_SRGB_SURFACE) ? 4u : 3u;
    w->wm_delete = g_x11.InternAtom(dpy, "WM_DELETE_WINDOW", 0);
    w->net_wm_name = g_x11.InternAtom(dpy, "_NET_WM_NAME", 0);
    w->utf8_string = g_x11.InternAtom(dpy, "UTF8_STRING", 0);
    w->net_wm_state = g_x11.InternAtom(dpy, "_NET_WM_STATE", 0);
    w->net_wm_state_fullscreen = g_x11.InternAtom(dpy, "_NET_WM_STATE_FULLSCREEN", 0);

    if (w->wm_delete) g_x11.SetWMProtocols(dpy, win, &w->wm_delete, 1);

    XSizeHints *hints = g_x11.AllocSizeHints();
    if (hints) {
        hints->flags = X_PMinSize;
        hints->min_width = (int)(min_w ? min_w : 320u);
        hints->min_height = (int)(min_h ? min_h : 200u);
        if (flags & FLAG_FIXED_SIZE) {
            hints->flags |= X_PMaxSize;
            hints->min_width = hints->max_width = (int)ww;
            hints->min_height = hints->max_height = (int)hh;
        }
        g_x11.SetWMNormalHints(dpy, win, hints);
        g_x11.Free(hints);
    }

    sgl_host_window_set_title((uint64_t)(uintptr_t)w, title && title_len ? title : (const uint8_t *)"SGL",
                              title && title_len ? title_len : 3);

    g_x11.SelectInput(dpy, win,
                      X_KeyPressMask | X_KeyReleaseMask | X_ButtonPressMask | X_ButtonReleaseMask |
                      X_PointerMotionMask | X_VisibilityChangeMask | X_StructureNotifyMask | X_FocusChangeMask);

    int dw = g_x11.DisplayWidth(dpy, screen);
    int dh = g_x11.DisplayHeight(dpy, screen);
    if (dw > (int)ww && dh > (int)hh) {
        g_x11.MoveWindow(dpy, win, (dw - (int)ww) / 2, (dh - (int)hh) / 2);
    }
    g_x11.MapWindow(dpy, win);
    g_x11.Flush(dpy);

    w->gpu = sgl_host_gpu_open_xlib(dpy, (uint64_t)win);
    if (!w->gpu) {
        g_x11.DestroyWindow(dpy, win);
        g_x11.CloseDisplay(dpy);
        free(w);
        return 0;
    }

    if (flags & FLAG_FULLSCREEN) send_fullscreen_state(w, true);
    if (!configure_surface(w, ww, hh, w->scale)) {
        sgl_host_window_close((uint64_t)(uintptr_t)w);
        return 0;
    }
    if (g_x11.GetInputFocus) {
        Window focus = 0;
        int revert = 0;
        g_x11.GetInputFocus(dpy, &focus, &revert);
        w->focused = focus == win;
    }
    w->occluded = false;
    return (uint64_t)(uintptr_t)w;
}

void sgl_host_window_close(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (!w) return;
    unlock_cursor(w);
    if (w->gpu) {
        sgl_host_gpu_close(w->gpu);
        w->gpu = 0;
    }
    if (w->display) {
        if (w->window) g_x11.DestroyWindow(w->display, w->window);
        g_x11.CloseDisplay(w->display);
    }
    free(w);
}

uint64_t sgl_host_window_gpu(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    return w ? w->gpu : 0;
}

uint32_t sgl_host_window_poll(uint64_t handle, SglHostEvent *out, size_t max_events, double wait_secs) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (!w || !w->display) return 0;
    if (!w->ev_count && wait_secs > 0.0 && g_x11.Pending(w->display) == 0) {
        struct pollfd pfd = {.fd = g_x11.ConnectionNumber(w->display), .events = POLLIN};
        int ms = (int)(wait_secs * 1000.0);
        if (ms < 1) ms = 1;
        (void)poll(&pfd, 1, ms);
    }
    while (g_x11.Pending(w->display) > 0) {
        XEvent ev;
        g_x11.NextEvent(w->display, &ev);
        // Core X11 repeats a held key with a synthetic release/press pair.
        bool repeat = false;
        if (ev.type == X_KeyRelease && g_x11.Pending(w->display) > 0) {
            XEvent next;
            g_x11.PeekEvent(w->display, &next);
            if (next.type == X_KeyPress && next.xkey.window == ev.xkey.window &&
                next.xkey.keycode == ev.xkey.keycode && next.xkey.time == ev.xkey.time) {
                g_x11.NextEvent(w->display, &ev);
                repeat = true;
            }
        }
        handle_xevent(w, &ev, repeat);
    }
    // Accumulate real motion in queue order before issuing a single warp.
    if (w->cursor_locked && !w->warp_serial && (w->last_x != (float)(w->width / 2) || w->last_y != (float)(w->height / 2)))
        center_cursor(w);
    uint32_t n = 0;
    while (n < max_events && w->ev_count > 0) {
        if (out) out[n] = w->events[w->ev_head];
        w->ev_head = (w->ev_head + 1) % EVENT_QUEUE_CAP;
        w->ev_count--;
        n++;
    }
    return n;
}

int32_t sgl_host_window_begin_frame(uint64_t handle, SglHostFrame *out) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (!w || !w->gpu || !w->display || !out) return -1;
    if (sgl_host_gpu_error(w->gpu)) return -1;
    if (w->occluded) return 0;

    XWindowAttributes attr;
    if (g_x11.GetWindowAttributes(w->display, w->window, &attr)) {
        if (attr.width < 1 || attr.height < 1) return 0;
        uint32_t bw = (uint32_t)attr.width;
        uint32_t bh = (uint32_t)attr.height;
        if (!w->configured || bw != w->width || bh != w->height) {
            if (!configure_surface(w, bw, bh, w->scale)) return -1;
        }
    }

    uint64_t encoder = 0, view = 0;
    int32_t st = sgl_host_surface_begin_frame(w->gpu, &encoder, &view);
    if (st == 0) return 0;
    if (st == 2) {
        w->configured = false;
        return 0;
    }
    if (st == 3) {
        w->configured = false;
        return sgl_host_surface_recreate_xlib(w->gpu, w->display, (uint64_t)w->window) ? 0 : -1;
    }
    if (st < 0) return -1;

    *out = (SglHostFrame){
        .encoder = encoder,
        .target_view = view,
        .width = w->width,
        .height = w->height,
        .scale = w->scale,
        .format = w->format_code,
    };
    return 1;
}

void sgl_host_window_end_frame(uint64_t handle, int32_t submit, SglHostFrameResult *out) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    SglHostFrameResult res = {0};
    if (w && w->gpu) {
        sgl_host_surface_end_frame(w->gpu, submit, &res.submitted, &res.presented, &res.ok);
    }
    if (out) *out = res;
}

void sgl_host_window_toggle_fullscreen(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (w) send_fullscreen_state(w, !w->fullscreen);
}

void sgl_host_window_set_title(uint64_t handle, const uint8_t *title, size_t title_len) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (!w || !w->display || !title) return;
    char *copy = malloc(title_len + 1);
    if (!copy) return;
    memcpy(copy, title, title_len);
    copy[title_len] = '\0';
    g_x11.StoreName(w->display, w->window, copy);
    if (w->net_wm_name && w->utf8_string) {
        g_x11.ChangeProperty(w->display, w->window, w->net_wm_name, w->utf8_string,
                             8, X_PropModeReplace, (const unsigned char *)copy, (int)title_len);
    }
    g_x11.Flush(w->display);
    free(copy);
}

void sgl_host_window_size(uint64_t handle, uint32_t *out_w, uint32_t *out_h) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (out_w) *out_w = w ? w->width : 0;
    if (out_h) *out_h = w ? w->height : 0;
}

float sgl_host_window_backing_scale(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    return w ? w->scale : 1.0f;
}

int32_t sgl_host_window_focused(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    return (w && w->focused) ? 1 : 0;
}

int32_t sgl_host_window_occluded(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    return (w && w->occluded) ? 1 : 0;
}

uint32_t sgl_host_window_surface_format(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    return w ? w->format_code : 3u;
}
