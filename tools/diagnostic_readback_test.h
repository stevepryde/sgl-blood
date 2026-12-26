// SPDX-License-Identifier: MIT OR Apache-2.0
// Exercise the native driver with the same padded rows used by sgl.r3d.
static void test_diagnostic_readback(uint64_t host, uint64_t device, uint64_t queue) {
    uint64_t depth = sgl_texture(device, 3, 2, 1, 6, 1, 21);
    uint64_t ids = sgl_texture(device, 3, 2, 1, 20, 1, 3);
    uint64_t dst = sgl_buffer(device, 1024, 9);
    assert(depth && ids && dst);
    uint64_t view = sgl_view(depth, 0, 1);
    const uint32_t words[] = {1, 42, 0, 0, 3, 77, 5, 88, 7, 99, 9, 0xabcdef12};
    sgl_write_texture(queue, ids, 0, 0, 0, 3, 2, 24, (const uint8_t *)words, sizeof(words));
    uint64_t enc = sgl_host_encoder_new(host);
    assert(view && enc);
    const uint32_t ops[] = {0, 1, 0};
    uint64_t pass = sgl_begin_render_3d(enc, NULL, 0, NULL, 0, NULL, 0, NULL, 0,
                                        view, ops, 3, 0.25f, 0, 0, UINT32_MAX, UINT32_MAX);
    assert(pass);
    sgl_end(pass);
    sgl_copy_texture_to_buffer(enc, depth, 0, 0, 0, 0, 3, 2, dst, 0, 256, 2);
    sgl_copy_texture_to_buffer(enc, ids, 0, 0, 0, 0, 3, 2, dst, 512, 256, 2);
    assert(sgl_host_encoder_submit(host, enc));
    uint8_t data[1024];
    assert(sgl_host_read_buffer(host, dst, sizeof(data), data, sizeof(data)));
    for (int y = 0; y < 2; ++y) {
        float row[3];
        memcpy(row, data + y * 256, sizeof(row));
        for (int x = 0; x < 3; ++x) assert(row[x] == 0.25f);
        assert(!memcmp(data + 512 + y * 256, words + y * 6, 24));
    }
    sgl_release(1, dst);
    sgl_release(3, view);
    sgl_release(4, depth);
    sgl_release(4, ids);
    puts("PASS Depth32Float and Rg32Uint diagnostic readback");
}
