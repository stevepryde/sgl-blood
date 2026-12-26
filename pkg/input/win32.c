// SPDX-License-Identifier: MIT OR Apache-2.0
// Windows native gamepad backend: XInput (xinput1_4.dll / xinput9_1_0.dll) + dual-motor rumble.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <xinput.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint64_t uid; uint32_t kind, control; float value; } Update;
enum { Connect = 0, Disconnect = 1, Down = 2, Up = 3, Axis = 4 };
enum { MAX_SLOTS = 4 };

typedef DWORD (WINAPI *XInputGetStateFn)(DWORD, XINPUT_STATE *);
typedef DWORD (WINAPI *XInputSetStateFn)(DWORD, XINPUT_VIBRATION *);

static HMODULE g_xinput_dll;
static XInputGetStateFn g_xinput_get;
static XInputSetStateFn g_xinput_set;

static bool load_xinput(void) {
    if (g_xinput_get && g_xinput_set) return true;
    static const char *const dlls[] = {"xinput1_4.dll", "xinput1_3.dll", "xinput9_1_0.dll"};
    for (size_t i = 0; i < 3; ++i) {
        HMODULE m = LoadLibraryA(dlls[i]);
        if (!m) continue;
        XInputGetStateFn get_fn = (XInputGetStateFn)(void *)GetProcAddress(m, "XInputGetState");
        XInputSetStateFn set_fn = (XInputSetStateFn)(void *)GetProcAddress(m, "XInputSetState");
        if (get_fn && set_fn) {
            g_xinput_dll = m;
            g_xinput_get = get_fn;
            g_xinput_set = set_fn;
            return true;
        }
        FreeLibrary(m);
    }
    return false;
}

typedef struct {
    bool connected;
    uint64_t uid;
    bool held[17];
    float axes[6];
    bool rumbling;
    ULONGLONG rumble_end_ms;
} WinPad;

typedef struct SglWinInput {
    uint64_t handle;
    struct SglWinInput *next;
    uint64_t serial;
    WinPad pads[MAX_SLOTS];
    Update *queue;
    size_t q_head, q_count, q_cap;
} SglWinInput;

static SglWinInput *g_owners;
static uint64_t g_next_handle = 2;

static void push_update(SglWinInput *s, Update u) {
    if (s->q_count == s->q_cap) {
        size_t ncap = s->q_cap ? s->q_cap * 2 : 64;
        Update *nq = malloc(ncap * sizeof(Update));
        if (!nq) return;
        for (size_t i = 0; i < s->q_count; ++i)
            nq[i] = s->queue[(s->q_head + i) % s->q_cap];
        free(s->queue);
        s->queue = nq;
        s->q_head = 0;
        s->q_cap = ncap;
    }
    s->queue[(s->q_head + s->q_count) % s->q_cap] = u;
    s->q_count++;
}

static float norm_stick(SHORT v) {
    if (v == -32768) return -1.0f;
    return (float)v / 32767.0f;
}

static void poll_xinput(SglWinInput *s) {
    if (!g_xinput_get) return;
    ULONGLONG now = GetTickCount64();
    for (DWORD slot = 0; slot < MAX_SLOTS; ++slot) {
        WinPad *p = &s->pads[slot];
        XINPUT_STATE st;
        memset(&st, 0, sizeof(st));
        DWORD res = g_xinput_get(slot, &st);
        if (res != ERROR_SUCCESS) {
            if (p->connected) {
                push_update(s, (Update){p->uid, Disconnect, 0, 0.0f});
                memset(p, 0, sizeof(*p));
            }
            continue;
        }
        if (!p->connected) {
            memset(p, 0, sizeof(*p));
            p->connected = true;
            p->uid = ++s->serial;
            push_update(s, (Update){p->uid, Connect, 0, 0.0f});
        }
        if (p->rumbling && now >= p->rumble_end_ms) {
            XINPUT_VIBRATION stop = {0, 0};
            g_xinput_set(slot, &stop);
            p->rumbling = false;
        }
        WORD b = st.Gamepad.wButtons;
        float lt = (float)st.Gamepad.bLeftTrigger / 255.0f;
        float rt = (float)st.Gamepad.bRightTrigger / 255.0f;
        bool next_held[17] = {
            (b & XINPUT_GAMEPAD_A) != 0,
            (b & XINPUT_GAMEPAD_B) != 0,
            (b & XINPUT_GAMEPAD_X) != 0,
            (b & XINPUT_GAMEPAD_Y) != 0,
            (b & XINPUT_GAMEPAD_LEFT_SHOULDER) != 0,
            (b & XINPUT_GAMEPAD_RIGHT_SHOULDER) != 0,
            lt >= 0.5f,
            rt >= 0.5f,
            (b & XINPUT_GAMEPAD_BACK) != 0,
            (b & XINPUT_GAMEPAD_START) != 0,
            (b & XINPUT_GAMEPAD_LEFT_THUMB) != 0,
            (b & XINPUT_GAMEPAD_RIGHT_THUMB) != 0,
            (b & XINPUT_GAMEPAD_DPAD_UP) != 0,
            (b & XINPUT_GAMEPAD_DPAD_DOWN) != 0,
            (b & XINPUT_GAMEPAD_DPAD_LEFT) != 0,
            (b & XINPUT_GAMEPAD_DPAD_RIGHT) != 0,
            false,
        };
        for (uint32_t i = 0; i < 17; ++i) {
            if (next_held[i] != p->held[i]) {
                p->held[i] = next_held[i];
                push_update(s, (Update){p->uid, next_held[i] ? Down : Up, i, 0.0f});
            }
        }
        float next_axes[6] = {
            norm_stick(st.Gamepad.sThumbLX),
            norm_stick(st.Gamepad.sThumbLY),
            norm_stick(st.Gamepad.sThumbRX),
            norm_stick(st.Gamepad.sThumbRY),
            lt,
            rt,
        };
        for (uint32_t i = 0; i < 6; ++i) {
            if (next_axes[i] != p->axes[i]) {
                p->axes[i] = next_axes[i];
                push_update(s, (Update){p->uid, Axis, i, next_axes[i]});
            }
        }
    }
}

static SglWinInput *find_owner(uint64_t h) {
    for (SglWinInput *s = g_owners; s; s = s->next)
        if (s->handle == h) return s;
    return NULL;
}

uint64_t sgl_input_open(void) {
    if (!load_xinput()) return 1;
    SglWinInput *s = calloc(1, sizeof(*s));
    if (!s) return 1;
    uint64_t h = g_next_handle++;
    if (h < 2) h = g_next_handle = 2, g_next_handle++;
    s->handle = h;
    s->next = g_owners;
    g_owners = s;
    return h;
}

uint64_t sgl_input_next(uint64_t handle, Update *out, uint8_t *name, size_t capacity) {
    SglWinInput *s = find_owner(handle);
    if (!s || !out) return 0;
    if (s->q_count == 0) poll_xinput(s);
    if (s->q_count == 0) return 0;
    *out = s->queue[s->q_head];
    s->q_head = (s->q_head + 1) % s->q_cap;
    s->q_count--;
    if (out->kind == Connect && name && capacity) {
        static const char label[] = "XInput Controller";
        size_t len = sizeof(label) - 1;
        if (len >= capacity) len = capacity - 1;
        memcpy(name, label, len);
        name[len] = '\0';
        return 1 + len;
    }
    return 1;
}

bool sgl_input_rumble(uint64_t handle, uint64_t uid, float strong, float weak, int64_t ns) {
    SglWinInput *s = find_owner(handle);
    if (!s || !g_xinput_set) return false;
    for (DWORD slot = 0; slot < MAX_SLOTS; ++slot) {
        WinPad *p = &s->pads[slot];
        if (!p->connected || p->uid != uid) continue;
        XINPUT_VIBRATION vib = {0, 0};
        if (ns > 0 && (strong > 0.0f || weak > 0.0f)) {
            vib.wLeftMotorSpeed = (WORD)(strong * 65535.0f);
            vib.wRightMotorSpeed = (WORD)(weak * 65535.0f);
            p->rumbling = true;
            p->rumble_end_ms = GetTickCount64() + (ULONGLONG)(ns / 1000000);
        } else {
            p->rumbling = false;
        }
        return g_xinput_set(slot, &vib) == ERROR_SUCCESS;
    }
    return false;
}

void sgl_input_close(uint64_t handle) {
    SglWinInput **pp = &g_owners;
    while (*pp && (*pp)->handle != handle) pp = &(*pp)->next;
    SglWinInput *s = *pp;
    if (!s) return;
    *pp = s->next;
    if (g_xinput_set) {
        XINPUT_VIBRATION stop = {0, 0};
        for (DWORD slot = 0; slot < MAX_SLOTS; ++slot)
            if (s->pads[slot].connected && s->pads[slot].rumbling) g_xinput_set(slot, &stop);
    }
    free(s->queue);
    free(s);
}
