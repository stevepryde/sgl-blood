# SPDX-License-Identifier: MIT OR Apache-2.0
"""Verify GPU FFI ABI parity across Blood, C headers, gpu_mock, and web.mjs."""
from pathlib import Path
import re
import shutil
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[2]
GPU = ROOT / "pkg/gpu"
MOCK = ROOT / "pkg/gpu_mock"

SCALAR_MAP = {
    "u64": "uint64_t",
    "u32": "uint32_t",
    "i32": "int32_t",
    "f32": "float",
}

SLICE_MAP = {
    "[u8]": "uint8_t",
    "[u32]": "uint32_t",
    "[u64]": "uint64_t",
    "[f32]": "float",
    "[[f32; 4]]": "float (*)[4]",
}

WEBGPU_UNSUPPORTED_STUBS = {
    "sgl_layout_ray_maps",
    "sgl_group_ray_maps",
    "sgl_blas_create",
    "sgl_blas_prepare_compact",
    "sgl_blas_compact_status",
    "sgl_blas_compact",
    "sgl_tlas_create",
    "sgl_build_accel",
    "sgl_multi_draw_indexed_indirect",
    "sgl_multi_draw_indirect",
    "sgl_metalfx_create",
    "sgl_metalfx_encode",
}

_C_COMMENT_RE = re.compile(
    r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|//[^\n]*|/\*.*?\*/',
    re.S,
)
_JS_COMMENT_RE = re.compile(
    r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|`(?:\\.|[^`\\])*`|//[^\n]*|/\*.*?\*/',
    re.S,
)


def strip_comments(text: str, *, js: bool = False) -> str:
    pattern = _JS_COMMENT_RE if js else _C_COMMENT_RE

    def repl(match: re.Match[str]) -> str:
        tok = match.group(0)
        if tok.startswith("//") or tok.startswith("/*"):
            return "\n" * tok.count("\n")
        return tok

    return pattern.sub(repl, text)


def split_top_level(text: str) -> list[str]:
    parts, buf, depth = [], [], 0
    for ch in text:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif ch == "," and depth == 0:
            part = "".join(buf).strip()
            if part:
                parts.append(part)
            buf = []
            continue
        buf.append(ch)
    if depth != 0:
        raise AssertionError(f"Unbalanced delimiters in {text!r}")
    tail = "".join(buf).strip()
    if tail:
        parts.append(tail)
    return parts


def extract_brace_body(source: str, open_pos: int, *, js: bool = False) -> tuple[str, int]:
    """Return (body_inside_braces, index_after_closing_brace)."""
    assert source[open_pos] == "{"
    i = open_pos + 1
    n = len(source)
    depth = 1
    quotes = ('"', "'", "`") if js else ('"', "'")
    while i < n and depth > 0:
        ch = source[i]
        if ch in quotes:
            q = ch
            i += 1
            while i < n:
                if source[i] == "\\":
                    i += 2
                    continue
                if source[i] == q:
                    i += 1
                    break
                i += 1
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
        i += 1
    if depth != 0:
        raise AssertionError("Unclosed '{' block")
    return source[open_pos + 1 : i - 1], i


def lower_blood_param(param: str) -> list[str]:
    m = re.fullmatch(r"(mut\s+)?\w+\s*:\s*(.+)", param.strip())
    if not m:
        raise AssertionError(f"Unparsed Blood parameter: {param!r}")
    is_mut = bool(m.group(1))
    ty = re.sub(r"\s+", " ", m.group(2).strip())
    if ty in SCALAR_MAP:
        if is_mut:
            raise AssertionError(f"Unexpected mut scalar in Driver ABI: {param!r}")
        return [SCALAR_MAP[ty]]
    if ty in SLICE_MAP:
        qual = "" if is_mut else "const "
        elem = SLICE_MAP[ty]
        ptr = f"{qual}{elem}" if "(*)" in elem else f"{qual}{elem} *"
        return [ptr, "size_t"]
    raise AssertionError(f"Unsupported Blood Driver type: {ty!r}")


def parse_blood_driver(path: Path) -> dict[str, tuple[str, tuple[str, ...]]]:
    source = strip_comments(path.read_text(encoding="utf-8"))
    m_hdr = re.search(r"pub\s+extern\s+service\s+Driver\s*\{", source)
    if not m_hdr:
        raise AssertionError("Missing `pub extern service Driver` block")
    body, _ = extract_brace_body(source, m_hdr.end() - 1)
    sigs: dict[str, tuple[str, tuple[str, ...]]] = {}
    for raw in body.splitlines():
        line = raw.strip()
        if not line:
            continue
        m = re.fullmatch(
            r'fn\s+\w+\s*\(([^)]*)\)\s*(?:->\s*(\w+)\s*)?=\s*"(sgl_\w+)"',
            line,
        )
        if not m:
            raise AssertionError(f"Unparsed Driver declaration line: {line!r}")
        params_str, ret_blood, sym = m.groups()
        if sym in sigs:
            raise AssertionError(f"Duplicate C symbol in Driver: {sym}")
        ret_c = "void" if ret_blood is None else SCALAR_MAP[ret_blood]
        c_params: list[str] = []
        for p in split_top_level(params_str):
            c_params.extend(lower_blood_param(p))
        sigs[sym] = (ret_c, tuple(c_params))
    return sigs


def normalize_c_type(decl: str) -> str:
    s = re.sub(r"\s+", " ", decl.strip())
    s = re.sub(r"\bSglHandle\b", "uint64_t", s)
    m = re.fullmatch(r"(const\s+)?(\w+)\s*\(\s*\*\s*\w*\s*\)\s*(\[\d+\])", s)
    if m:
        qual = "const " if m.group(1) else ""
        return f"{qual}{m.group(2)} (*){m.group(3)}"
    m = re.fullmatch(r"(const\s+)?(\w+)\s*\*\s*\w*", s)
    if m:
        qual = "const " if m.group(1) else ""
        return f"{qual}{m.group(2)} *"
    m = re.fullmatch(r"(\w+)(?:\s+\w+)?", s)
    if m:
        return m.group(1)
    raise AssertionError(f"Unparsed C parameter declaration: {decl!r}")


def parse_c_header_signatures(path: Path) -> dict[str, tuple[str, tuple[str, ...]]]:
    source = strip_comments(path.read_text(encoding="utf-8"))
    source = re.sub(r"(?m)^\s*#[^\n]*", "", source)
    sigs: dict[str, tuple[str, tuple[str, ...]]] = {}
    for raw in source.split(";"):
        stmt = re.sub(r"\s+", " ", raw).strip()
        if not stmt or stmt == "typedef uint64_t SglHandle":
            continue
        m = re.fullmatch(
            r"(SglHandle|void|uint64_t|uint32_t|int32_t|float)\s+(sgl_\w+)\s*\((.*)\)",
            stmt,
        )
        if not m:
            raise AssertionError(f"Unparsed statement in {path.name}: {stmt!r}")
        ret_raw, name, params_raw = m.groups()
        if name in sigs:
            raise AssertionError(f"Duplicate declaration {name} in {path.name}")
        ret = re.sub(r"\bSglHandle\b", "uint64_t", ret_raw)
        params = () if not params_raw.strip() or params_raw.strip() == "void" else tuple(
            normalize_c_type(p) for p in split_top_level(params_raw)
        )
        sigs[name] = (ret, params)
    return sigs


def parse_c_mock_definitions(path: Path) -> dict[str, tuple[str, tuple[str, ...]]]:
    source = strip_comments(path.read_text(encoding="utf-8"))
    source = re.sub(r"(?m)^\s*#[^\n]*", "", source)
    sigs: dict[str, tuple[str, tuple[str, ...]]] = {}
    i = 0
    n = len(source)
    buf: list[str] = []
    while i < n:
        ch = source[i]
        if ch == ";":
            buf = []
            i += 1
            continue
        if ch == "{":
            header = re.sub(r"\s+", " ", "".join(buf)).strip()
            _, i = extract_brace_body(source, i)
            buf = []
            if re.search(r"\bsgl_\w+\s*\(", header):
                if re.match(r"^(?:static)\b", header):
                    continue
                m = re.fullmatch(
                    r"(SglHandle|void|uint64_t|uint32_t|int32_t|float)\s+(sgl_\w+)\s*\((.*)\)",
                    header,
                )
                if not m:
                    raise AssertionError(f"Unparsed sgl_* definition in {path.name}: {header!r}")
                ret_raw, name, params_raw = m.groups()
                if name in sigs:
                    raise AssertionError(f"Duplicate definition {name} in {path.name}")
                ret = re.sub(r"\bSglHandle\b", "uint64_t", ret_raw)
                params = () if not params_raw.strip() or params_raw.strip() == "void" else tuple(
                    normalize_c_type(p) for p in split_top_level(params_raw)
                )
                sigs[name] = (ret, params)
            continue
        buf.append(ch)
        i += 1
    return sigs


def checked_js_arity(params_str: str, context: str) -> int:
    params = split_top_level(params_str)
    for p in params:
        if not re.fullmatch(r"[A-Za-z_$][A-Za-z0-9_$]*", p):
            raise AssertionError(f"Unsupported JS parameter {p!r} in {context}")
    return len(params)


def parse_web_arities(path: Path) -> dict[str, int]:
    source = strip_comments(path.read_text(encoding="utf-8"), js=True)
    helper_params: dict[str, str] = {}
    for m in re.finditer(r"\bfunction\s+(\w+)\s*\(([^)]*)\)", source):
        name, params = m.groups()
        helper_params[name] = params

    env_m = re.search(r"\bconst\s+env\s*=\s*\{", source)
    if not env_m:
        raise AssertionError("Missing `const env = { ... };` in pkg/gpu/web.mjs")
    body, _ = extract_brace_body(source, env_m.end() - 1, js=True)

    arities: dict[str, int] = {}
    i = 0
    n = len(body)
    while i < n:
        while i < n and body[i] in " \t\r\n,":
            i += 1
        if i >= n:
            break
        m_method = re.match(r"(\w+)\s*\(([^)]*)\)\s*\{", body[i:])
        if m_method:
            name, params = m_method.groups()
            if not name.startswith("sgl_"):
                raise AssertionError(f"Non-sgl_* key in web.mjs env: {name!r}")
            if name in arities:
                raise AssertionError(f"Duplicate web.mjs env entry: {name}")
            arities[name] = checked_js_arity(params, f"web.mjs env.{name}")
            _, i = extract_brace_body(body, i + m_method.end() - 1, js=True)
            continue
        m_ref = re.match(r"(\w+)\s*:\s*(\w+)\s*(?:,|$)", body[i:])
        if m_ref:
            name, ref = m_ref.groups()
            if not name.startswith("sgl_"):
                raise AssertionError(f"Non-sgl_* key in web.mjs env: {name!r}")
            if name in arities:
                raise AssertionError(f"Duplicate web.mjs env entry: {name}")
            if ref not in helper_params:
                raise AssertionError(f"Unknown helper {ref!r} for env.{name} in web.mjs")
            arities[name] = checked_js_arity(helper_params[ref], f"helper {ref}")
            i += m_ref.end()
            continue
        snippet = body[i : i + 80].splitlines()[0]
        raise AssertionError(f"Unparsed entry in web.mjs env: {snippet!r}")
    return arities


class GpuAbiParity(unittest.TestCase):
    def test_mock_headers_self_contained_and_identical(self):
        for name in ("driver.h", "descriptors.h"):
            with self.subTest(header=name):
                mock_path = MOCK / name
                self.assertFalse(mock_path.is_symlink(), f"pkg/gpu_mock/{name} must be a regular file")
                self.assertEqual(
                    (GPU / name).read_bytes(),
                    mock_path.read_bytes(),
                    f"Copy pkg/gpu/{name} to pkg/gpu_mock/{name}",
                )
        record_src = (MOCK / "record.c").read_text(encoding="utf-8")
        self.assertIsNone(
            re.search(r'#\s*include\s*["<][^">]*\.\./', record_src),
            "pkg/gpu_mock/record.c must not use parent-directory relative #include",
        )

    def test_driver_signatures_and_web_arities(self):
        blood_sigs = parse_blood_driver(GPU / "driver.blood")
        header_sigs = parse_c_header_signatures(GPU / "driver.h")
        mock_sigs = parse_c_mock_definitions(MOCK / "record.c")
        web_arities = parse_web_arities(GPU / "web.mjs")

        self.assertGreaterEqual(len(blood_sigs), 70)
        self.assertEqual(blood_sigs, header_sigs, "driver.blood vs driver.h signature mismatch")
        self.assertEqual(blood_sigs, mock_sigs, "driver.blood vs record.c signature mismatch")
        self.assertEqual(set(blood_sigs), set(web_arities), "driver.blood vs web.mjs symbol set mismatch")

        for sym, (_, c_params) in blood_sigs.items():
            arity = web_arities[sym]
            if sym in WEBGPU_UNSUPPORTED_STUBS:
                self.assertIn(arity, (0, len(c_params)), f"web.mjs stub {sym} arity {arity}")
            else:
                self.assertEqual(arity, len(c_params), f"web.mjs {sym} arity mismatch")

    def test_optional_strict_c11_and_node_crosscheck(self):
        clang = shutil.which("clang")
        if clang:
            subprocess.run(
                [
                    clang,
                    "-std=c11",
                    "-Wall",
                    "-Wextra",
                    "-Werror",
                    "-fsyntax-only",
                    str(MOCK / "record.c"),
                ],
                check=True,
            )
        node = shutil.which("node")
        if node:
            out = subprocess.check_output(
                [
                    node,
                    "--input-type=module",
                    "-e",
                    """
                    import { webGPU } from "./web.mjs";
                    const { env } = webGPU(() => {});
                    for (const [name, value] of Object.entries(env)) {
                        if (!name.startsWith("sgl_") || typeof value !== "function") {
                            throw new Error(`Unexpected env entry: ${name} (${typeof value})`);
                        }
                        console.log(`${name} ${value.length}`);
                    }
                    """,
                ],
                cwd=GPU,
                text=True,
            )
            runtime_arities = {
                line.split()[0]: int(line.split()[1])
                for line in out.splitlines()
                if line.strip()
            }
            self.assertEqual(parse_web_arities(GPU / "web.mjs"), runtime_arities)
