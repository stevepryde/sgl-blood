// SPDX-License-Identifier: MIT OR Apache-2.0
// Pull-based Windows Win32 HWND window host for Blood games (shared by D3D12 and Vulkan).
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <windowsx.h>
#include "gpu_host.h"
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum {
    EVENT_QUEUE_CAP = 512,
    FLAG_FULLSCREEN = 1,
    FLAG_SRGB_SURFACE = 2,
    FLAG_FIXED_SIZE = 4,
};

typedef struct {
    HINSTANCE hinstance;
    HWND hwnd;
    uint64_t gpu;
    uint32_t width;
    uint32_t height;
    uint32_t min_w;
    uint32_t min_h;
    float scale;
    uint32_t format_code;
    bool configured;
    bool focused;
    bool cursor_locked;
    int32_t cursor_hide_count;
    bool occluded;
    bool fullscreen;
    bool has_pointer;
    float last_x;
    float last_y;
    uint32_t buttons;
    uint16_t high_surrogate;
    bool altgr;
    WINDOWPLACEMENT saved_placement;
    DWORD saved_style;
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

static bool center_cursor(SglWindowHost *w) {
    RECT rect;
    if (!GetClientRect(w->hwnd, &rect) || rect.right <= 0 || rect.bottom <= 0) return false;
    POINT origin = {0, 0};
    if (!ClientToScreen(w->hwnd, &origin)) return false;
    w->last_x = (float)(rect.right / 2);
    w->last_y = (float)(rect.bottom / 2);
    OffsetRect(&rect, origin.x, origin.y);
    if (!ClipCursor(&rect)) return false;
    if (SetCursorPos(origin.x + (int)w->last_x, origin.y + (int)w->last_y)) return true;
    ClipCursor(NULL);
    return false;
}

static void unlock_cursor(SglWindowHost *w) {
    if (!w->cursor_locked) return;
    ClipCursor(NULL);
    while (w->cursor_hide_count > 0) {
        ShowCursor(TRUE);
        w->cursor_hide_count--;
    }
    w->has_pointer = false;
    w->cursor_locked = false;
}

void sgl_host_window_set_cursor_locked(uint64_t handle, int32_t locked) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (!w || w->cursor_locked == (locked != 0)) return;
    if (locked) {
        if (!w->focused) return;
        if (!center_cursor(w)) return;
        // Decrement until the display counter is strictly negative and record the exact count.
        w->cursor_hide_count = 0;
        bool hidden = false;
        for (int32_t i = 0; i < 1024; i++) {
            w->cursor_hide_count++;
            if (ShowCursor(FALSE) < 0) {
                hidden = true;
                break;
            }
        }
        if (!hidden) {
            while (w->cursor_hide_count > 0) {
                ShowCursor(TRUE);
                w->cursor_hide_count--;
            }
            ClipCursor(NULL);
            return;
        }
        w->has_pointer = true;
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

// Windows sends a synthetic left Ctrl immediately before each AltGr edge.
// Require the same time, window and transition so ordinary Ctrl still works.
static bool altgr_control(const SglWindowHost *w, const MSG *msg) {
    if (msg->wParam != VK_CONTROL || (msg->lParam & (1LL << 24))) return false;
    bool down = msg->message == WM_KEYDOWN || msg->message == WM_SYSKEYDOWN;
    if (!down && (!w->altgr || (msg->message != WM_KEYUP && msg->message != WM_SYSKEYUP))) return false;
    MSG next;
    if (!PeekMessageW(&next, NULL, WM_KEYFIRST, WM_KEYLAST, PM_NOREMOVE) ||
        next.hwnd != msg->hwnd || next.time != msg->time ||
        next.wParam != VK_MENU || !(next.lParam & (1LL << 24))) return false;
    return down ? (next.message == WM_KEYDOWN || next.message == WM_SYSKEYDOWN)
                : (next.message == WM_KEYUP || next.message == WM_SYSKEYUP);
}

static uint32_t current_modifiers(const SglWindowHost *w) {
    uint32_t m = 0;
    if (GetKeyState(VK_SHIFT) & 0x8000) m |= 0x20000u;
    if (GetKeyState(w->altgr ? VK_RCONTROL : VK_CONTROL) & 0x8000) m |= 0x40000u;
    if (GetKeyState(VK_MENU) & 0x8000) m |= 0x80000u;
    if ((GetKeyState(VK_LWIN) & 0x8000) || (GetKeyState(VK_RWIN) & 0x8000)) m |= 0x100000u;
    return m;
}

// Map Win32 virtual keys to SGL's canonical key codes (matching sgl.host.KEY_*).
static uint32_t map_vk(WPARAM vk, LPARAM lp) {
    bool extended = (lp & (1LL << 24)) != 0;
    switch (vk) {
        case 'A': return 0;
        case 'S': return 1;
        case 'D': return 2;
        case 'F': return 3;
        case 'H': return 4;
        case 'G': return 5;
        case 'Z': return 6;
        case 'X': return 7;
        case 'C': return 8;
        case 'V': return 9;
        case VK_OEM_102: return 10;
        case 'B': return 11;
        case 'Q': return 12;
        case 'W': return 13;
        case 'E': return 14;
        case 'R': return 15;
        case 'Y': return 16;
        case 'T': return 17;
        case '1': return 18;
        case '2': return 19;
        case '3': return 20;
        case '4': return 21;
        case '6': return 22;
        case '5': return 23;
        case VK_OEM_PLUS: return 24;
        case '9': return 25;
        case '7': return 26;
        case VK_OEM_MINUS: return 27;
        case '8': return 28;
        case '0': return 29;
        case VK_OEM_6: return 30; // ]
        case 'O': return 31;
        case 'U': return 32;
        case VK_OEM_4: return 33; // [
        case 'I': return 34;
        case 'P': return 35;
        case VK_RETURN: return extended ? 76 : 36;
        case 'L': return 37;
        case 'J': return 38;
        case VK_OEM_7: return 39; // quote
        case 'K': return 40;
        case VK_OEM_1: return 41; // semicolon
        case VK_OEM_5: return 42; // backslash
        case VK_OEM_COMMA: return 43;
        case VK_OEM_2: return 44; // slash
        case 'N': return 45;
        case 'M': return 46;
        case VK_OEM_PERIOD: return 47;
        case VK_TAB: return 48;
        case VK_SPACE: return 49;
        case VK_OEM_3: return 50; // backquote
        case VK_BACK: return 51;
        case VK_ESCAPE: return 53;
        case VK_RWIN: return 54;
        case VK_LWIN: return 55;
        case VK_SHIFT: return MapVirtualKeyW((UINT)((lp >> 16) & 0xff), MAPVK_VSC_TO_VK_EX) == VK_RSHIFT ? 60 : 56;
        case VK_MENU: return extended ? 61 : 58;
        case VK_CONTROL: return extended ? 62 : 59;
        case VK_LSHIFT: return 56;
        case VK_CAPITAL: return 57;
        case VK_LMENU: return 58;
        case VK_LCONTROL: return 59;
        case VK_RSHIFT: return 60;
        case VK_RMENU: return 61;
        case VK_RCONTROL: return 62;
        case VK_DECIMAL: return 65;
        case VK_MULTIPLY: return 67;
        case VK_ADD: return 69;
        case VK_NUMLOCK: return 71;
        case VK_DIVIDE: return 75;
        case VK_SUBTRACT: return 78;
        case VK_OEM_NEC_EQUAL: return 81;
        case VK_NUMPAD0: return 82;
        case VK_NUMPAD1: return 83;
        case VK_NUMPAD2: return 84;
        case VK_NUMPAD3: return 85;
        case VK_NUMPAD4: return 86;
        case VK_NUMPAD5: return 87;
        case VK_NUMPAD6: return 88;
        case VK_NUMPAD7: return 89;
        case VK_NUMPAD8: return 91;
        case VK_NUMPAD9: return 92;
        case VK_F1: return 122;
        case VK_F2: return 120;
        case VK_F3: return 99;
        case VK_F4: return 118;
        case VK_F5: return 96;
        case VK_F6: return 97;
        case VK_F7: return 98;
        case VK_F8: return 100;
        case VK_F9: return 101;
        case VK_F10: return 109;
        case VK_F11: return 103;
        case VK_F12: return 111;
        case VK_F13: return 105;
        case VK_F14: return 107;
        case VK_F15: return 113;
        case VK_F16: return 106;
        case VK_F17: return 64;
        case VK_F18: return 79;
        case VK_F19: return 80;
        case VK_F20: return 90;
        case VK_HELP: return 114;
        // With Num Lock off, only the dedicated navigation keys are extended.
        case VK_INSERT: return extended ? 114 : 82;
        case VK_END: return extended ? 119 : 83;
        case VK_DOWN: return extended ? 125 : 84;
        case VK_NEXT: return extended ? 121 : 85;
        case VK_LEFT: return extended ? 123 : 86;
        case VK_CLEAR: return 87;
        case VK_RIGHT: return extended ? 124 : 88;
        case VK_HOME: return extended ? 115 : 89;
        case VK_UP: return extended ? 126 : 91;
        case VK_PRIOR: return extended ? 116 : 92;
        case VK_DELETE: return extended ? 117 : 65;
        default: return UINT32_MAX;
    }
}

static float window_dpi_scale(HWND hwnd) {
    typedef UINT (WINAPI *GetDpiForWindowFn)(HWND);
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32) {
        GetDpiForWindowFn fn = (GetDpiForWindowFn)(void *)GetProcAddress(user32, "GetDpiForWindow");
        if (fn) {
            UINT dpi = fn(hwnd);
            if (dpi >= 96) return (float)dpi / 96.0f;
        }
    }
    return 1.0f;
}

static void enable_dpi_awareness(void) {
    typedef BOOL (WINAPI *SetCtxFn)(HANDLE);
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32) {
        SetCtxFn fn = (SetCtxFn)(void *)GetProcAddress(user32, "SetProcessDpiAwarenessContext");
        if (fn && fn((HANDLE)(intptr_t)-4)) return; // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
    }
    SetProcessDPIAware();
}

static bool configure_surface(SglWindowHost *w, uint32_t width, uint32_t height, float scale) {
    if (!w || !w->gpu || !width || !height) return false;
    w->width = width;
    w->height = height;
    w->scale = scale > 0.0f ? scale : 1.0f;
    w->configured = sgl_host_surface_configure(w->gpu, width, height, w->format_code) != 0;
    return w->configured;
}

static void set_fullscreen(SglWindowHost *w, bool enable) {
    if (!w || !w->hwnd || w->fullscreen == enable) return;
    if (enable) {
        w->saved_style = (DWORD)GetWindowLongPtrW(w->hwnd, GWL_STYLE);
        w->saved_placement.length = sizeof(w->saved_placement);
        GetWindowPlacement(w->hwnd, &w->saved_placement);
        MONITORINFO mi = {.cbSize = sizeof(mi)};
        if (GetMonitorInfoW(MonitorFromWindow(w->hwnd, MONITOR_DEFAULTTONEAREST), &mi)) {
            SetWindowLongPtrW(w->hwnd, GWL_STYLE, (LONG_PTR)(w->saved_style & ~WS_OVERLAPPEDWINDOW));
            SetWindowPos(w->hwnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
                         mi.rcMonitor.right - mi.rcMonitor.left,
                         mi.rcMonitor.bottom - mi.rcMonitor.top,
                         SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
            w->fullscreen = true;
        }
    } else {
        SetWindowLongPtrW(w->hwnd, GWL_STYLE, (LONG_PTR)w->saved_style);
        SetWindowPlacement(w->hwnd, &w->saved_placement);
        SetWindowPos(w->hwnd, NULL, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
        w->fullscreen = false;
    }
}

static LRESULT CALLBACK sgl_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (!w) return DefWindowProcW(hwnd, msg, wp, lp);

    switch (msg) {
        case WM_CLOSE:
            push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_CLOSE});
            return 0;
        case WM_KEYDOWN:
        case WM_SYSKEYDOWN:
        case WM_KEYUP:
        case WM_SYSKEYUP: {
            uint32_t code = map_vk(wp, lp);
            if (code == UINT32_MAX) return DefWindowProcW(hwnd, msg, wp, lp);
            bool down = (msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN);
            if (!down && wp == VK_MENU && (lp & (1LL << 24))) w->altgr = false;
            bool repeat = down && ((lp & (1LL << 30)) != 0);
            push_event(w, (SglHostEvent){
                .kind = SGL_HOST_EVENT_KEY,
                .a = code,
                .b = (down ? 1u : 0u) | (repeat ? 2u : 0u),
                .c = current_modifiers(w),
            });
            return 0;
        }
        case WM_CHAR: {
            uint16_t ch = (uint16_t)wp;
            if (ch >= 0xD800 && ch <= 0xDBFF) {
                w->high_surrogate = ch;
                return 0;
            }
            uint32_t cp = ch;
            if (ch >= 0xDC00 && ch <= 0xDFFF && w->high_surrogate) {
                cp = 0x10000u + (((uint32_t)(w->high_surrogate - 0xD800u) << 10) | (uint32_t)(ch - 0xDC00u));
                w->high_surrogate = 0;
            } else {
                w->high_surrogate = 0;
            }
            if (cp >= 32 && cp != 127) {
                push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_TEXT, .a = cp});
            }
            return 0;
        }
        case WM_MOUSEMOVE: {
            float x = (float)GET_X_LPARAM(lp);
            float y = (float)GET_Y_LPARAM(lp);
            float dx = w->has_pointer ? x - w->last_x : 0.0f;
            float dy = w->has_pointer ? y - w->last_y : 0.0f;
            if (w->cursor_locked) {
                // Ignore the synthetic move generated by the center warp.
                if (dx == 0 && dy == 0) return 0;
                POINT center = {(LONG)w->last_x, (LONG)w->last_y};
                if (!ClientToScreen(hwnd, &center) || !SetCursorPos(center.x, center.y)) {
                    sgl_host_window_set_cursor_locked((uint64_t)(uintptr_t)w, 0);
                    return 0;
                }
            } else {
                w->last_x = x;
                w->last_y = y;
                w->has_pointer = true;
            }
            push_event(w, (SglHostEvent){
                .kind = SGL_HOST_EVENT_POINTER_MOVE,
                .c = w->buttons,
                .x = x, .y = y, .dx = dx, .dy = dy,
            });
            return 0;
        }
        case WM_LBUTTONDOWN: case WM_LBUTTONUP:
        case WM_RBUTTONDOWN: case WM_RBUTTONUP:
        case WM_MBUTTONDOWN: case WM_MBUTTONUP:
        case WM_XBUTTONDOWN: case WM_XBUTTONUP: {
            bool down = (msg == WM_LBUTTONDOWN || msg == WM_RBUTTONDOWN ||
                         msg == WM_MBUTTONDOWN || msg == WM_XBUTTONDOWN);
            uint32_t btn = 0;
            if (msg == WM_RBUTTONDOWN || msg == WM_RBUTTONUP) btn = 1;
            else if (msg == WM_MBUTTONDOWN || msg == WM_MBUTTONUP) btn = 2;
            else if (msg == WM_XBUTTONDOWN || msg == WM_XBUTTONUP)
                btn = (HIWORD(wp) == XBUTTON1) ? 3u : 4u;
            if (down) {
                w->buttons |= (1u << btn);
                SetCapture(hwnd);
            } else {
                w->buttons &= ~(1u << btn);
                if (!w->buttons) ReleaseCapture();
            }
            push_event(w, (SglHostEvent){
                .kind = SGL_HOST_EVENT_MOUSE_BUTTON,
                .a = btn,
                .b = down ? 1u : 0u,
                .c = w->buttons,
                .x = (float)GET_X_LPARAM(lp),
                .y = (float)GET_Y_LPARAM(lp),
            });
            return (msg == WM_XBUTTONDOWN || msg == WM_XBUTTONUP) ? TRUE : 0;
        }
        case WM_MOUSEWHEEL: {
            float dy = (float)GET_WHEEL_DELTA_WPARAM(wp) / (float)WHEEL_DELTA;
            push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_SCROLL, .dy = dy});
            return 0;
        }
        case WM_MOUSEHWHEEL: {
            float dx = (float)GET_WHEEL_DELTA_WPARAM(wp) / (float)WHEEL_DELTA;
            push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_SCROLL, .dx = dx});
            return 0;
        }
        case WM_SETFOCUS:
            w->focused = true;
            push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_FOCUS, .a = 1});
            return 0;
        case WM_KILLFOCUS:
            w->focused = false;
            w->altgr = false;
            sgl_host_window_set_cursor_locked((uint64_t)(uintptr_t)w, 0);
            w->buttons = 0;
            push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_FOCUS, .a = 0});
            return 0;
        case WM_MOVE:
            if (w->cursor_locked && !center_cursor(w)) sgl_host_window_set_cursor_locked((uint64_t)(uintptr_t)w, 0);
            return 0;
        case WM_SIZE: {
            if (w->cursor_locked && (wp == SIZE_MINIMIZED || !center_cursor(w)))
                sgl_host_window_set_cursor_locked((uint64_t)(uintptr_t)w, 0);
            bool min = (wp == SIZE_MINIMIZED);
            if (min != w->occluded) {
                w->occluded = min;
                push_event(w, (SglHostEvent){.kind = SGL_HOST_EVENT_OCCLUDED, .a = min ? 1u : 0u});
            }
            uint32_t nw = LOWORD(lp);
            uint32_t nh = HIWORD(lp);
            if (!min && nw && nh && (nw != w->width || nh != w->height)) {
                w->configured = false;
                w->width = nw;
                w->height = nh;
                w->scale = window_dpi_scale(hwnd);
                push_event(w, (SglHostEvent){
                    .kind = SGL_HOST_EVENT_RESIZE, .a = nw, .b = nh, .x = w->scale,
                });
            }
            return 0;
        }
        case WM_GETMINMAXINFO: {
            MINMAXINFO *mmi = (MINMAXINFO *)lp;
            mmi->ptMinTrackSize.x = (LONG)(w->min_w ? w->min_w : 320u);
            mmi->ptMinTrackSize.y = (LONG)(w->min_h ? w->min_h : 200u);
            return 0;
        }
        default:
            return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

static wchar_t *utf8_to_wide(const uint8_t *s, size_t len) {
    if (!s || !len) {
        wchar_t *d = calloc(4, sizeof(wchar_t));
        if (d) { d[0] = L'S'; d[1] = L'G'; d[2] = L'L'; }
        return d;
    }
    int need = MultiByteToWideChar(CP_UTF8, 0, (const char *)s, (int)len, NULL, 0);
    if (need <= 0) return NULL;
    wchar_t *buf = calloc((size_t)need + 1, sizeof(wchar_t));
    if (!buf) return NULL;
    MultiByteToWideChar(CP_UTF8, 0, (const char *)s, (int)len, buf, need);
    return buf;
}

uint64_t sgl_host_window_open(const uint8_t *title, size_t title_len, uint32_t width, uint32_t height,
                              uint32_t min_w, uint32_t min_h, uint32_t flags) {
    enable_dpi_awareness();
    HINSTANCE hinst = GetModuleHandleW(NULL);
    static const wchar_t CLASS_NAME[] = L"SglHostWindowClass";
    WNDCLASSEXW wc = {0};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW | CS_OWNDC;
    wc.lpfnWndProc = sgl_wndproc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
    wc.lpszClassName = CLASS_NAME;
    RegisterClassExW(&wc);

    SglWindowHost *w = calloc(1, sizeof(*w));
    if (!w) return 0;
    w->hinstance = hinst;
    w->min_w = min_w ? min_w : 320u;
    w->min_h = min_h ? min_h : 200u;
    w->format_code = (flags & FLAG_SRGB_SURFACE) ? 4u : 3u;

    DWORD style = WS_OVERLAPPEDWINDOW;
    if (flags & FLAG_FIXED_SIZE) style &= ~(DWORD)(WS_THICKFRAME | WS_MAXIMIZEBOX);

    uint32_t ww = width ? width : 1024u;
    uint32_t hh = height ? height : 640u;
    RECT rc = {0, 0, (LONG)ww, (LONG)hh};
    AdjustWindowRectEx(&rc, style, FALSE, 0);

    wchar_t *wtitle = utf8_to_wide(title, title_len);
    HWND hwnd = CreateWindowExW(0, CLASS_NAME, wtitle ? wtitle : L"SGL", style,
                                CW_USEDEFAULT, CW_USEDEFAULT,
                                rc.right - rc.left, rc.bottom - rc.top,
                                NULL, NULL, hinst, NULL);
    free(wtitle);
    if (!hwnd) {
        free(w);
        return 0;
    }
    w->hwnd = hwnd;
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, (LONG_PTR)(uintptr_t)w);
    ShowWindow(hwnd, SW_SHOW);
    UpdateWindow(hwnd);

    w->gpu = sgl_host_gpu_open_win32(hinst, hwnd);
    if (!w->gpu) {
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
        DestroyWindow(hwnd);
        free(w);
        return 0;
    }
    if (flags & FLAG_FULLSCREEN) set_fullscreen(w, true);

    RECT cr = {0};
    GetClientRect(hwnd, &cr);
    uint32_t cw = (cr.right > cr.left) ? (uint32_t)(cr.right - cr.left) : 1u;
    uint32_t ch = (cr.bottom > cr.top) ? (uint32_t)(cr.bottom - cr.top) : 1u;
    if (!configure_surface(w, cw, ch, window_dpi_scale(hwnd))) {
        sgl_host_window_close((uint64_t)(uintptr_t)w);
        return 0;
    }
    w->focused = GetForegroundWindow() == hwnd;
    w->occluded = IsIconic(hwnd) != 0;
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
    if (w->hwnd) {
        SetWindowLongPtrW(w->hwnd, GWLP_USERDATA, 0);
        DestroyWindow(w->hwnd);
        w->hwnd = NULL;
    }
    free(w);
}

uint64_t sgl_host_window_gpu(uint64_t handle) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    return w ? w->gpu : 0;
}

uint32_t sgl_host_window_poll(uint64_t handle, SglHostEvent *out, size_t max_events, double wait_secs) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (!w) return 0;
    MSG msg;
    if (!w->ev_count && wait_secs > 0.0 && !PeekMessageW(&msg, NULL, 0, 0, PM_NOREMOVE)) {
        DWORD ms = (DWORD)(wait_secs * 1000.0);
        if (ms < 1) ms = 1;
        MsgWaitForMultipleObjects(0, NULL, FALSE, ms, QS_ALLINPUT);
    }
    while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
        if (msg.hwnd == w->hwnd && altgr_control(w, &msg)) {
            w->altgr = msg.message == WM_KEYDOWN || msg.message == WM_SYSKEYDOWN;
            continue;
        }
        // Don't turn shortcuts into WM_CHAR.
        bool shortcut = msg.hwnd == w->hwnd && msg.message == WM_KEYDOWN &&
                        (current_modifiers(w) & (0x40000u | 0x100000u));
        if (!shortcut) TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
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
    if (!w || !w->gpu || !w->hwnd || !out) return -1;
    if (sgl_host_gpu_error(w->gpu)) return -1;
    if (w->occluded || IsIconic(w->hwnd)) return 0;

    RECT cr = {0};
    GetClientRect(w->hwnd, &cr);
    if (cr.right <= cr.left || cr.bottom <= cr.top) return 0;
    uint32_t cw = (uint32_t)(cr.right - cr.left);
    uint32_t ch = (uint32_t)(cr.bottom - cr.top);
    float scale = window_dpi_scale(w->hwnd);
    if (!w->configured || cw != w->width || ch != w->height || scale != w->scale) {
        if (!configure_surface(w, cw, ch, scale)) return -1;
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
        return sgl_host_surface_recreate_win32(w->gpu, w->hinstance, w->hwnd) ? 0 : -1;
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
    if (w) set_fullscreen(w, !w->fullscreen);
}

void sgl_host_window_set_title(uint64_t handle, const uint8_t *title, size_t title_len) {
    SglWindowHost *w = (SglWindowHost *)(uintptr_t)handle;
    if (!w || !w->hwnd || !title) return;
    wchar_t *wt = utf8_to_wide(title, title_len);
    if (wt) {
        SetWindowTextW(w->hwnd, wt);
        free(wt);
    }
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
