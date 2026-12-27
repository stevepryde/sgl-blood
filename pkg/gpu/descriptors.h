// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared C descriptor decoders for the sgl.gpu wire format. See driver.h.
#pragma once
#include "driver.h"
#include <math.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

enum { MAX_LAYOUT_ENTRIES = 64, MAX_ATTRIBUTES = 16, MAX_SLOTS = 8 };

static inline int storage_kind(uint32_t k) {
    return (k >= 13 && k <= 15) || (k >= 24 && k <= 27);
}
static inline int valid_layout(const uint32_t *w, size_t n) {
    if ((!w && n) || n % 4 || n > MAX_LAYOUT_ENTRIES * 4) return 0;
    for (size_t i = 0; i < n; i += 4) {
        uint32_t k = w[i+2], f = w[i+3];
        if (!w[i+1] || w[i+1] > 7 || !k || k > 30) return 0;
        if (storage_kind(k) ? (!f || f > 21 || f == 2 || f == 4 || f == 6) : f != 0) return 0;
        for (size_t j = 0; j < i; j += 4) if (w[i] == w[j]) return 0;
    }
    return 1;
}
static inline int valid_group(const uint64_t *w, size_t n) {
    if ((!w && n) || n % 5 || n > MAX_LAYOUT_ENTRIES * 5) return 0;
    for (size_t i = 0; i < n; i += 5) {
        if (w[i] > UINT32_MAX || !w[i+1] || w[i+1] > 4 || !w[i+2] ||
            (w[i+1] != 1 && (w[i+3] || w[i+4])) || w[i+3] > UINT64_MAX - w[i+4]) return 0;
        for (size_t j = 0; j < i; j += 5) if (w[i] == w[j]) return 0;
    }
    return 1;
}
static inline int valid_view(uint32_t dim, uint32_t base, uint32_t layers, uint32_t mips, uint32_t format, uint32_t aspect) {
    return dim && dim <= 5 && layers && mips && format <= 28 && aspect <= 2 &&
        (dim != 1 || layers == 1) && (dim != 3 || layers == 6) &&
        (dim != 4 || !(layers % 6)) && (dim != 5 || (!base && layers == 1));
}
static inline int valid_sampler(uint32_t linear, uint32_t mip, uint32_t compare, uint32_t u, uint32_t v, uint32_t w, uint32_t aniso) {
    return linear <= 1 && mip <= 1 && compare <= 6 && u <= 2 && v <= 2 && w <= 2 &&
        aniso && aniso <= 16 && (aniso == 1 || (linear && mip));
}
static inline int valid_upload(uint32_t format, uint32_t w, uint32_t h, uint32_t d, uint32_t pitch, uint32_t rows, size_t length) {
    static const uint8_t bytes[] = {0,4,4,4,4,8,4,1,2,2,4,4,8,16,4,2,2,1,4,4,8,16,1,8,16,16,16,16,16};
    if (!w || !h || !d || !format || format > 28) return 0;
    uint64_t block = format >= 24 ? 4 : 1;
    uint64_t row = ((w + block - 1) / block) * bytes[format];
    uint64_t height = (h + block - 1) / block;
    if (pitch < row || length < row || (d > 1 && rows < height)) return 0;
    return (uint64_t)(d - 1) * rows + height - 1 <= (length - row) / pitch;
}

static inline int valid_layouts(const uint64_t *l, size_t n) {
    if ((!l && n) || n > 4) return 0;
    for (size_t i = 0; i < n; ++i) if (!l[i]) return 0;
    return 1;
}
static inline int valid_targets(const uint32_t *t, size_t nt, bool is_3d) {
    if ((!t && nt) || (!is_3d && !nt) || nt % 3 || nt > (is_3d ? 24u : 12u)) return 0;
    for (size_t i = 0; i < nt; i += 3) {
        uint32_t format = t[i], blend = t[i+1], mask = t[i+2];
        if ((!format && (!is_3d || blend || mask)) || format == 6 || format > 21 || mask > 15) return 0;
        if (is_3d ? blend > 11 : (blend > 3 && blend != 12)) return 0;
    }
    return 1;
}
static inline int valid_pipeline(size_t vs, size_t fs, const uint32_t *t, size_t nt,
                                 const uint32_t *s, size_t ns, const uint32_t *a, size_t na, bool is_3d) {
    if (!s || (!a && na) || !vs || vs > 256 || fs > 256 || (nt && !fs) ||
        ns != 10 || na % 6 || na > MAX_ATTRIBUTES * 6) return 0;
    if ((s[0] != 1 && s[0] != 4) || s[1] > 1 || s[2] > 2 || s[3] > 3 ||
        (s[4] && s[4] != 6 && s[4] != 22 && s[4] != 23) || s[5] > 1 || s[6] > 6 ||
        (s[8] & 0x7f800000) == 0x7f800000 || s[9] > 3 || (s[9] && s[4] < 22) ||
        (!nt && !s[4]) || ((!s[4] || s[4] == 22) && (s[5] || s[6] || s[7] || s[8]))) return 0;
    if (!valid_targets(t, nt, is_3d)) return 0;
    static const uint32_t sizes[] = {0,8,12,16,8,4,4};
    for (size_t i = 0; i < na; i += 6) {
        uint32_t slot = a[i], stride = a[i+1], off = a[i+4], fmt = a[i+5];
        if (slot >= MAX_SLOTS || (!i && slot) || (i && (slot < a[i-6] || slot > a[i-6]+1)) ||
            (i && slot == a[i-6] && (stride != a[i-5] || a[i+2] != a[i-4])) ||
            !fmt || fmt > 6 || a[i+2] > 1 || stride % 4 || off % 4 || off > stride || sizes[fmt] > stride-off) return 0;
        for (size_t j = 0; j < i; j += 6) if (a[i+3] == a[j+3]) return 0;
    }
    return 1;
}
static inline int valid_pass(const uint64_t *v, size_t n, size_t nr, const uint32_t *o, size_t no, size_t nc,
                             uint64_t depth, const uint32_t *z, size_t nz, float clear) {
    if ((!v && n) || (!o && no) || (!z && nz) || n > 8 || (nr && nr != n) || no != 2*n || nc != 4*n ||
        (depth ? (nz != 3 && nz != 6) : nz != 0)) return 0;
    int attached = depth != 0;
    for (size_t i = 0; i < n; ++i) {
        if (o[i*2] > 1 || o[i*2+1] > 1) return 0;
        attached |= v[i] != 0;
    }
    if (!attached) return 0;
    for (size_t i = 0; i < nz; ++i) if (z[i] > 1) return 0;
    return !depth || z[2] || z[0] || (clear >= 0 && clear <= 1);
}

typedef struct { const char *key; size_t len; double value; } Override;
static inline int valid_decimal(const char *s, size_t len) {
    if (!s && len) return 0;
    size_t i = 0;
    if (i < len && (s[i] == '+' || s[i] == '-')) ++i;
    size_t int_digits = 0;
    while (i < len && s[i] >= '0' && s[i] <= '9') { ++i; ++int_digits; }
    size_t frac_digits = 0;
    if (i < len && s[i] == '.') {
        ++i;
        while (i < len && s[i] >= '0' && s[i] <= '9') { ++i; ++frac_digits; }
    }
    if (!int_digits && !frac_digits) return 0;
    if (i < len && (s[i] == 'e' || s[i] == 'E')) {
        ++i;
        if (i < len && (s[i] == '+' || s[i] == '-')) ++i;
        size_t exp_digits = 0;
        while (i < len && s[i] >= '0' && s[i] <= '9') { ++i; ++exp_digits; }
        if (!exp_digits) return 0;
    }
    return i == len;
}

static inline int overrides(const uint8_t *data, size_t length, Override *entries, size_t *count) {
    if (!count || ((!data || !entries) && length)) return 0;
    size_t n = 0;
    while (length) {
        const uint8_t *nl = (const uint8_t *)memchr(data, '\n', length);
        size_t line = nl ? (size_t)(nl - data) : length;
        const uint8_t *eq = (const uint8_t *)memchr(data, '=', line);
        if (!eq || eq == data || n == 32) return 0;
        size_t key = (size_t)(eq - data), digits = line - key - 1;
        char number[64], *end;
        if (!digits || digits >= sizeof number) return 0;
        memcpy(number, eq + 1, digits);
        number[digits] = 0;
        if (!valid_decimal(number, digits)) return 0;
        entries[n].key = (const char *)data;
        entries[n].len = key;
        entries[n].value = strtod(number, &end);
        if (end != number + digits || !isfinite(entries[n].value)) return 0;
        ++n;
        if (!nl) break;
        data = nl + 1;
        length -= line + 1;
    }
    *count = n;
    return 1;
}

static inline int strict_overrides(const uint8_t *data, size_t length, Override *entries, size_t *count) {
    if (length > 8192 || !overrides(data, length, entries, count)) return 0;
    for (size_t i = 0; i < *count; ++i) {
        Override e = entries[i];
        if (e.len > 128) return 0;
        for (size_t j = 0; j < e.len; ++j) {
            char c = e.key[j];
            if (!(c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                  (j && c >= '0' && c <= '9'))) return 0;
        }
        for (size_t j = 0; j < i; ++j)
            if (e.len == entries[j].len && !memcmp(e.key, entries[j].key, e.len)) return 0;
    }
    return 1;
}
