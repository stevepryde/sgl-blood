// SPDX-License-Identifier: MIT OR Apache-2.0
// Keep the payload out of both the Blood and C front ends.
#ifdef __APPLE__
.section __TEXT,__const
#define DATA _sgl_shader_data
#else
#ifdef _WIN32
.section .rdata,"dr"
#else
.section .note.GNU-stack,"",@progbits
.section .rodata
#endif
#define DATA sgl_shader_data
#endif

.balign 16
.globl DATA
DATA:
.incbin "shaders.bin"
