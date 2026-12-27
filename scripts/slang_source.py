# SPDX-License-Identifier: MIT OR Apache-2.0
"""Package built-in Slang for the native runtime compiler."""
import re
from pathlib import Path
from typing import Iterator


_INCLUDE = re.compile(r'^[ \t]*#include[ \t]+"([^"]+)"[ \t]*\n?', re.MULTILINE)
_ONCE = re.compile(r"^[ \t]*#pragma[ \t]+once\b", re.MULTILINE)
_CONSTANT = re.compile(
    r"^[ \t]*\[\[vk::constant_id\(\d+\)\]\]\s+const\s+(\w+)\s+(\w+)\s*=\s*([^;]+);",
    re.MULTILINE,
)


def _specialize(match):
    # The driver supplies numeric macros. Restore a typed Slang identifier
    # after capturing its value so subsequent member names remain intact.
    kind, name, default = match.groups()
    return f"""#if defined(SGL_NATIVE_SPIRV) && !defined({name})
extern static const {kind} {name} = {default};
#else
#ifndef {name}
#define {name} {default}
#endif
static const {kind} sgl_native_override_{name} = {kind}({name});
#undef {name}
static const {kind} {name} = sgl_native_override_{name};
#endif"""


def native_parts(path: Path, defines=(), *, column_major=False, includes=None) -> Iterator[str]:
    """Yield contiguous fragments for interning across shader variants.

    The package's include tree is relative to the shader root. Generator
    slots in includes are literal text, never read or expanded as files.
    """
    header = "//sgl:slang column-major\n" if column_major else "//sgl:slang\n"
    header += "//sgl:module\n#define SGL_NATIVE_SPIRV 1\n#define SV_VertexID SV_VulkanVertexID\n"
    for flag in defines:
        name, _, value = flag.partition("=")
        header += f"#define {name} {value or '1'}\n"
    yield header

    def expand(file):
        source = file.read_text(encoding="utf-8")
        if not source.endswith("\n"):
            source += "\n"
        # SPIRV-Cross emits an undeclared result for OpAtomicStore in HLSL.
        # Built-in .store calls are atomics. Exchange and ignore the old value.
        source = source.replace(".store(", ".exchange(")
        source = _CONSTANT.sub(_specialize, source)
        # The first occurrence can be in an inactive branch. Let the Slang
        # preprocessor decide which occurrence actually defines the guard.
        if _ONCE.search(source):
            guard = "SGL_ONCE_" + file.relative_to(path.parent).as_posix().encode().hex()
            source = _ONCE.sub(f"#ifndef {guard}\n#define {guard}", source) + "#endif\n"

        start = 0
        for include in _INCLUDE.finditer(source):
            if include.start() > start:
                yield source[start:include.start()]
            child = file.parent / include[1]
            if includes and child.name in includes:
                literal = includes[child.name]
                yield literal if literal.endswith("\n") else literal + "\n"
            else:
                yield from expand(child)
            start = include.end()
        if start < len(source):
            yield source[start:]

    yield from expand(path)


def native_source(path: Path, defines=(), *, column_major=False, includes=None) -> str:
    return "".join(native_parts(path, defines, column_major=column_major, includes=includes))
