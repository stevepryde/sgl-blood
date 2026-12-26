// SPDX-License-Identifier: MIT OR Apache-2.0
// Linux native gamepad backend: evdev (/dev/input/event*) + FF_RUMBLE force feedback.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { uint64_t uid; uint32_t kind, control; float value; } Update;
enum { Connect = 0, Disconnect = 1, Down = 2, Up = 3, Axis = 4 };
enum { MAX_PADS = 16 };

typedef struct {
    bool active;
    uint64_t uid;
    int fd;
    dev_t rdev;
    char path[128];
    char name[256];
    bool has_rumble;
    int ff_id;
    struct input_absinfo abs_info[6];
    bool has_abs[6];
    bool trig_btn[2];
    int hat_x, hat_y;
} LinuxPad;

typedef struct SglLinuxInput {
    uint64_t handle;
    struct SglLinuxInput *next;
    int inotify_fd;
    bool rescan;
    uint64_t serial;
    LinuxPad pads[MAX_PADS];
    Update *queue;
    size_t q_head, q_count, q_cap;
    char pending_names[MAX_PADS][256];
    uint64_t pending_uids[MAX_PADS];
} SglLinuxInput;

static SglLinuxInput *g_owners;
static uint64_t g_next_handle = 2;

static bool test_bit(const unsigned long *bits, int bit) {
    return (bits[bit / (int)(8 * sizeof(unsigned long))] >> (bit % (int)(8 * sizeof(unsigned long)))) & 1UL;
}

static void push_update(SglLinuxInput *s, Update u) {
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

static int map_button(uint16_t code) {
    switch (code) {
        case BTN_SOUTH: return 0;
        case BTN_EAST: return 1;
        case BTN_WEST: return 2;
        case BTN_NORTH: return 3;
        case BTN_TL: return 4;
        case BTN_TR: return 5;
        case BTN_TL2: return 6;
        case BTN_TR2: return 7;
        case BTN_SELECT: return 8;
        case BTN_START: return 9;
        case BTN_THUMBL: return 10;
        case BTN_THUMBR: return 11;
        case BTN_DPAD_UP: return 12;
        case BTN_DPAD_DOWN: return 13;
        case BTN_DPAD_LEFT: return 14;
        case BTN_DPAD_RIGHT: return 15;
        case BTN_MODE: return 16;
        default: return -1;
    }
}

static int map_axis_code(uint16_t code) {
    switch (code) {
        case ABS_X: return 0;
        case ABS_Y: return 1;
        case ABS_RX: return 2;
        case ABS_RY: return 3;
        case ABS_Z: return 4;
        case ABS_RZ: return 5;
        default: return -1;
    }
}

static float normalize_axis(const struct input_absinfo *info, int value, int axis) {
    if (!info || info->maximum <= info->minimum) return 0.0f;
    if (axis >= 4) {
        float t = (float)(value - info->minimum) / (float)(info->maximum - info->minimum);
        return t < 0.0f ? 0.0f : (t > 1.0f ? 1.0f : t);
    }
    float mid = 0.5f * (float)(info->minimum + info->maximum);
    float half = 0.5f * (float)(info->maximum - info->minimum);
    float v = half > 0.0f ? ((float)value - mid) / half : 0.0f;
    // Standard SGL convention: Y up = +1.0 (Linux evdev Y down = +1.0).
    if (axis == 1 || axis == 3) v = -v;
    return v < -1.0f ? -1.0f : (v > 1.0f ? 1.0f : v);
}

static void disconnect_pad(SglLinuxInput *s, LinuxPad *p) {
    if (!p->active) return;
    if (p->ff_id >= 0 && p->fd >= 0) (void)ioctl(p->fd, EVIOCRMFF, p->ff_id);
    if (p->fd >= 0) close(p->fd);
    push_update(s, (Update){p->uid, Disconnect, 0, 0.0f});
    memset(p, 0, sizeof(*p));
    p->fd = -1;
    p->ff_id = -1;
}

static void try_open_device(SglLinuxInput *s, const char *path) {
    struct stat st;
    if (stat(path, &st) != 0) return;
    for (int i = 0; i < MAX_PADS; ++i)
        if (s->pads[i].active && s->pads[i].rdev == st.st_rdev) return;

    int fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
    bool writable = true;
    if (fd < 0) {
        fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        writable = false;
    }
    if (fd < 0) return;

    unsigned long ev_bits[(EV_MAX + 63) / 64] = {0};
    unsigned long key_bits[(KEY_MAX + 63) / 64] = {0};
    unsigned long abs_bits[(ABS_MAX + 63) / 64] = {0};
    if (ioctl(fd, EVIOCGBIT(0, sizeof(ev_bits)), ev_bits) < 0 ||
        !test_bit(ev_bits, EV_KEY) || !test_bit(ev_bits, EV_ABS) ||
        ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(key_bits)), key_bits) < 0 ||
        ioctl(fd, EVIOCGBIT(EV_ABS, sizeof(abs_bits)), abs_bits) < 0 ||
        !(test_bit(key_bits, BTN_GAMEPAD) || test_bit(key_bits, BTN_SOUTH))) {
        close(fd);
        return;
    }

    int slot = -1;
    for (int i = 0; i < MAX_PADS; ++i)
        if (!s->pads[i].active) { slot = i; break; }
    if (slot < 0) { close(fd); return; }

    LinuxPad *p = &s->pads[slot];
    memset(p, 0, sizeof(*p));
    p->active = true;
    p->fd = fd;
    p->rdev = st.st_rdev;
    p->ff_id = -1;
    p->uid = ++s->serial;
    snprintf(p->path, sizeof(p->path), "%s", path);
    if (ioctl(fd, EVIOCGNAME(sizeof(p->name) - 1), p->name) < 0 || !p->name[0])
        snprintf(p->name, sizeof(p->name), "Controller");

    if (writable && test_bit(ev_bits, EV_FF)) {
        unsigned long ff_bits[(FF_MAX + 63) / 64] = {0};
        if (ioctl(fd, EVIOCGBIT(EV_FF, sizeof(ff_bits)), ff_bits) >= 0 && test_bit(ff_bits, FF_RUMBLE))
            p->has_rumble = true;
    }

    static const uint16_t abs_codes[6] = {ABS_X, ABS_Y, ABS_RX, ABS_RY, ABS_Z, ABS_RZ};
    for (int i = 0; i < 6; ++i) {
        if (test_bit(abs_bits, abs_codes[i]) && ioctl(fd, EVIOCGABS(abs_codes[i]), &p->abs_info[i]) >= 0)
            p->has_abs[i] = true;
    }

    snprintf(s->pending_names[slot], sizeof(s->pending_names[slot]), "%s", p->name);
    s->pending_uids[slot] = p->uid;
    push_update(s, (Update){p->uid, Connect, 0, 0.0f});
    for (int i = 0; i < 6; ++i) {
        if (p->has_abs[i]) {
            float v = normalize_axis(&p->abs_info[i], p->abs_info[i].value, i);
            push_update(s, (Update){p->uid, Axis, (uint32_t)i, v});
        }
    }
}

static void scan_devices(SglLinuxInput *s) {
    DIR *dir = opendir("/dev/input");
    if (!dir) return;
    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (strncmp(ent->d_name, "event", 5) != 0) continue;
        char path[128];
        snprintf(path, sizeof(path), "/dev/input/%.100s", ent->d_name);
        try_open_device(s, path);
    }
    closedir(dir);
}

static void poll_pads(SglLinuxInput *s) {
    if (s->inotify_fd >= 0) {
        char buf[1024];
        while (read(s->inotify_fd, buf, sizeof(buf)) > 0) s->rescan = true;
    }
    if (s->rescan) {
        s->rescan = false;
        scan_devices(s);
    }
    for (int i = 0; i < MAX_PADS; ++i) {
        LinuxPad *p = &s->pads[i];
        if (!p->active) continue;
        struct input_event ev;
        for (;;) {
            ssize_t r = read(p->fd, &ev, sizeof(ev));
            if (r < 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                disconnect_pad(s, p);
                break;
            }
            if ((size_t)r < sizeof(ev)) break;
            if (ev.type == EV_KEY) {
                int b = map_button(ev.code);
                if (b >= 0 && (ev.value == 0 || ev.value == 1))
                    push_update(s, (Update){p->uid, ev.value ? Down : Up, (uint32_t)b, 0.0f});
            } else if (ev.type == EV_ABS) {
                if (ev.code == ABS_HAT0X) {
                    if (p->hat_x == -1 && ev.value != -1) push_update(s, (Update){p->uid, Up, 14, 0});
                    if (p->hat_x == 1 && ev.value != 1) push_update(s, (Update){p->uid, Up, 15, 0});
                    if (ev.value == -1 && p->hat_x != -1) push_update(s, (Update){p->uid, Down, 14, 0});
                    if (ev.value == 1 && p->hat_x != 1) push_update(s, (Update){p->uid, Down, 15, 0});
                    p->hat_x = ev.value;
                } else if (ev.code == ABS_HAT0Y) {
                    if (p->hat_y == -1 && ev.value != -1) push_update(s, (Update){p->uid, Up, 12, 0});
                    if (p->hat_y == 1 && ev.value != 1) push_update(s, (Update){p->uid, Up, 13, 0});
                    if (ev.value == -1 && p->hat_y != -1) push_update(s, (Update){p->uid, Down, 12, 0});
                    if (ev.value == 1 && p->hat_y != 1) push_update(s, (Update){p->uid, Down, 13, 0});
                    p->hat_y = ev.value;
                } else {
                    int a = map_axis_code(ev.code);
                    if (a >= 0 && p->has_abs[a]) {
                        float v = normalize_axis(&p->abs_info[a], ev.value, a);
                        push_update(s, (Update){p->uid, Axis, (uint32_t)a, v});
                        if (a >= 4) {
                            bool pressed = v >= 0.5f;
                            int idx = a - 4;
                            if (pressed != p->trig_btn[idx]) {
                                p->trig_btn[idx] = pressed;
                                push_update(s, (Update){p->uid, pressed ? Down : Up, (uint32_t)(6 + idx), 0.0f});
                            }
                        }
                    }
                }
            }
        }
    }
}

static SglLinuxInput *find_owner(uint64_t h) {
    for (SglLinuxInput *s = g_owners; s; s = s->next)
        if (s->handle == h) return s;
    return NULL;
}

uint64_t sgl_input_open(void) {
    SglLinuxInput *s = calloc(1, sizeof(*s));
    if (!s) return 1;
    for (int i = 0; i < MAX_PADS; ++i) { s->pads[i].fd = -1; s->pads[i].ff_id = -1; }
    s->inotify_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (s->inotify_fd >= 0)
        (void)inotify_add_watch(s->inotify_fd, "/dev/input", IN_CREATE | IN_ATTRIB);
    s->rescan = true;
    uint64_t h = g_next_handle++;
    if (h < 2) h = g_next_handle = 2, g_next_handle++;
    s->handle = h;
    s->next = g_owners;
    g_owners = s;
    return h;
}

uint64_t sgl_input_next(uint64_t handle, Update *out, uint8_t *name, size_t capacity) {
    SglLinuxInput *s = find_owner(handle);
    if (!s || !out) return 0;
    if (s->q_count == 0) poll_pads(s);
    if (s->q_count == 0) return 0;
    *out = s->queue[s->q_head];
    s->q_head = (s->q_head + 1) % s->q_cap;
    s->q_count--;
    if (out->kind == Connect && name && capacity) {
        const char *label = "Controller";
        for (int i = 0; i < MAX_PADS; ++i) {
            if (s->pending_uids[i] == out->uid) {
                label = s->pending_names[i];
                s->pending_uids[i] = 0;
                break;
            }
        }
        size_t len = strlen(label);
        if (len >= capacity) len = capacity - 1;
        memcpy(name, label, len);
        name[len] = '\0';
        return 1 + len;
    }
    return 1;
}

bool sgl_input_rumble(uint64_t handle, uint64_t uid, float strong, float weak, int64_t ns) {
    SglLinuxInput *s = find_owner(handle);
    if (!s) return false;
    for (int i = 0; i < MAX_PADS; ++i) {
        LinuxPad *p = &s->pads[i];
        if (!p->active || p->uid != uid) continue;
        if (!p->has_rumble || p->fd < 0) return false;
        if (ns <= 0 || (strong <= 0.0f && weak <= 0.0f)) {
            if (p->ff_id >= 0) {
                struct input_event stop = {.type = EV_FF, .code = (uint16_t)p->ff_id, .value = 0};
                (void)write(p->fd, &stop, sizeof(stop));
            }
            return true;
        }
        struct ff_effect fx;
        memset(&fx, 0, sizeof(fx));
        fx.type = FF_RUMBLE;
        fx.id = (int16_t)p->ff_id;
        int64_t ms = ns / 1000000;
        if (ms < 1) ms = 1;
        if (ms > 32767) ms = 32767;
        fx.replay.length = (uint16_t)ms;
        fx.u.rumble.strong_magnitude = (uint16_t)(strong * 65535.0f);
        fx.u.rumble.weak_magnitude = (uint16_t)(weak * 65535.0f);
        if (ioctl(p->fd, EVIOCSFF, &fx) < 0) return false;
        p->ff_id = fx.id;
        struct input_event play = {.type = EV_FF, .code = (uint16_t)fx.id, .value = 1};
        return write(p->fd, &play, sizeof(play)) == (ssize_t)sizeof(play);
    }
    return false;
}

void sgl_input_close(uint64_t handle) {
    SglLinuxInput **pp = &g_owners;
    while (*pp && (*pp)->handle != handle) pp = &(*pp)->next;
    SglLinuxInput *s = *pp;
    if (!s) return;
    *pp = s->next;
    for (int i = 0; i < MAX_PADS; ++i)
        if (s->pads[i].active) disconnect_pad(s, &s->pads[i]);
    if (s->inotify_fd >= 0) close(s->inotify_fd);
    free(s->queue);
    free(s);
}
