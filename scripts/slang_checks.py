# SPDX-License-Identifier: MIT OR Apache-2.0
"""Offline checks for game callbacks against a renderer's isolated Slang contract."""
from collections import defaultdict
from functools import lru_cache
from pathlib import Path
import re
import subprocess


def check_webgpu(wgsl):
    """Check Slang's emitted types and features against baseline WebGPU."""
    # Slang can emit both optional features and types WGSL does not define,
    # even when compilation succeeds. Examine emitted code so that aliases
    # are resolved and ordinary user identifiers retain their Slang suffixes.
    feature = re.search(r"^\s*(?:enable|requires)\s+([^;]+);", wgsl, re.M)
    if feature:
        raise ValueError(f"game shaders cannot enable the WebGPU feature {feature[1]}")
    scalar = re.search(r"\b[ifu](?:8|16|64)\b", wgsl)
    if scalar:
        raise ValueError(f"WebGPU does not support {scalar[0]} in game shaders, use a 32-bit type")
    for ty in re.findall(r"\b(?:vec\d+|mat\d+x\d+)<\w+>", wgsl):
        if not re.fullmatch(r"vec[2-4]<(?:bool|[ifu]32)>|mat[2-4]x[2-4]<f32>", ty):
            raise ValueError(f"unsupported WebGPU type {ty}, use 2–4 components and float matrices")


def check_uniform_layout(natural, uniform, path, *, metal=False):
    """Compare reflected offsets and strides, returning the natural size for nested fields."""
    # R3D callback libraries use a reflected storage-buffer layout. Full trace
    # stages use Metal reflection, before the bridge packs three-component
    # fields into 12 bytes while keeping 16-byte alignment and array stride.
    def aligned(size, ty):
        alignment = ty["sizes"][0]["alignment"]
        return (size + alignment - 1) // alignment * alignment

    kind = natural["kind"]
    if kind != uniform["kind"] or natural.get("elementCount") != uniform.get("elementCount"):
        raise ValueError(f"{path}: uniform types differ between targets")
    if kind == "struct":
        if not natural.get("fields"):
            raise ValueError(f"{path}: expected a nonempty parameter struct")
        if len(natural["fields"]) != len(uniform["fields"]):
            raise ValueError(f"{path}: uniform fields differ between targets")
        end = 0
        for a, b in zip(natural["fields"], uniform["fields"]):
            member = f"{path}.{a['name']}"
            size = check_uniform_layout(a["type"], b["type"], member, metal=metal)
            start = aligned(end, a["type"]) if metal else a["binding"]["offset"]
            if start != b["binding"]["offset"]:
                raise ValueError(f"{member}: nonportable uniform offset, pad the preceding field")
            end = start + size
        return aligned(end, natural)
    if kind == "array":
        element = natural["elementType"]
        size = check_uniform_layout(element, uniform["elementType"], path, metal=metal)
        stride = aligned(size, element) if metal else natural["uniformStride"]
        if not natural.get("elementCount") or stride != uniform["uniformStride"]:
            raise ValueError(f"{path}: uniform arrays require a fixed, 16-byte aligned stride")
        return stride * natural["elementCount"]
    scalar = natural["elementType"] if kind in ("matrix", "vector") else natural
    if scalar["kind"] != "scalar" or scalar["scalarType"] not in ("float32", "int32", "uint32"):
        raise ValueError(f"{path}: parameters require 32-bit float, int or uint data")
    if kind == "matrix":
        if not metal and scalar["scalarType"] != "float32":
            raise ValueError(f"{path}: callback matrices require float data")
        # A trace uniform can lower to a vector array in WGSL, hiding a
        # floating-point matrix that SPIR-V cannot represent.
        rows, columns = natural["rowCount"], natural["columnCount"]
        if scalar["scalarType"] == "float32" and not (2 <= rows <= 4 and 2 <= columns <= 4):
            raise ValueError(f"{path}: unsupported mat{rows}x{columns}, use 2–4 rows and columns")
        if natural["sizes"] != uniform["sizes"]:
            raise ValueError(f"{path}: expected a matrix with a 16-byte stride")
    if metal and kind == "vector" and natural["elementCount"] == 3:
        return 12
    return natural["sizes"][0]["value"]


def _check_tokens(source):
    # Directives could change either the isolated contract or the final program.
    # In particular, a user [MaxIters] would look like a compiler-proved bound.
    splice = re.search(r"\\[\r\n]", source)
    if splice:
        line = source.count("\n", 0, splice.start()) + 1
        raise ValueError(f"authored.slang:{line}: line continuations are unsupported")
    source = re.sub(r'//[^\r\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\\r\n])*"',
                    lambda m: " " + "\n" * m[0].count("\n"), source)
    tokens = re.finditer(
        r"[{}#$@\\]|"
        r"\b(?:import|include|implementing|module|extern|export|override|discard|"
        r"(?:RW|RasterizerOrdered)?(?:Texture(?:1D|2D|3D|Cube)(?:MS)?(?:Array)?|"
        r"(?:Structured|ByteAddress)?Buffer)|(?:Append|Consume)StructuredBuffer|"
        r"ConstantBuffer|ParameterBlock|Sampler(?:Comparison)?State|RaytracingAccelerationStructure|"
        r"__\w+|MaxIters|ForceUnroll|static)\b", source)
    depth = 0
    for token in tokens:
        word = token.group()
        if word in "{}":
            depth += 1 if word == "{" else -1
        elif word == "static" and (not depth or re.match(r"\s+const\b", source[token.end():])):
            continue
        else:
            line = source.count("\n", 0, token.start()) + 1
            raise ValueError(f"authored.slang:{line}: {word!r} is unsupported in game shaders")


def _declarations(ast):
    """Select authored declarations by Slang source location, excluding the prelude."""
    functions = defaultdict(list)
    for kind, line, node in re.findall(
            r"^(\w+Decl):\d+ \{\n    loc : SourceLoc\(\d+\) authored\.slang:(\d+)\n(.*?)^}",
            ast, re.M | re.S):
        where = f"authored.slang:{line}"
        if "UncheckedAttribute:" in node or "HLSLSimpleSemantic:" in node:
            raise ValueError(f"{where}: attributes and stage semantics belong to the renderer")
        if kind == "FuncDecl" and "parentDecl : ModuleDecl" in node:
            name = re.search(r'nameAndLoc : NameLoc\{"(\w+)"', node)
            if not name:
                raise ValueError(f"{where}: expected a named function")
            functions[name[1]].append(f"{where}: {name[1]}")
        elif kind == "VarDecl":
            if "parentDecl : StructDecl" in node and "HLSLStaticModifier:" not in node:
                continue
            if "HLSLStaticModifier:" not in node or "ConstModifier:" not in node:
                raise ValueError(f"{where}: globals must be static const, without bindings")
        elif kind not in ("ModuleDecl", "StructDecl", "TypeDefDecl", "TypeAliasDecl",
                          "ParamDecl", "EmptyDecl"):
            raise ValueError(f"{where}: unsupported game shader declaration {kind}")
    return functions


def ir_functions(ir):
    """Ordinary Slang functions with their source name, IR identity, signature and body."""
    return re.findall(
        r'^\[export\("[^\n]*\n\[nameHint\("(\w+)"\)\]\nfunc (%\w+)\s+: Func\(([^\n]*)\)\n\{\n(.*?)^}',
        ir, re.M | re.S)


def _check_ir(ir, declarations):
    # Keep the IR identities. Overloads have the same name hint but different
    # symbols, and calls to Slang's derivative intrinsics are specializations.
    functions = {}
    for name, symbol, _, body in ir_functions(ir):
        if name in declarations:
            if not declarations[name]:
                raise ValueError(f"{name}: cannot overload a renderer function")
            functions[symbol] = (declarations[name].pop(0), body)
    for missing in declarations.values():
        if missing:
            raise ValueError(f"{missing[0]}: expected a complete ordinary function definition")

    derivatives, clips = set(), set()
    for symbol, body in re.findall(r"^generic (%\w+)[^\n]*\n\{\n(.*?)^}", ir, re.M | re.S):
        if '[nameHint("clip")]' in body:
            clips.add(symbol)
        if re.search(r'\[nameHint\("(?:dd[xy](?:_fine|_coarse)?|fwidth|'
                     r'_Texture\.(?:Sample|SampleBias|SampleCmp|CalculateLevelOfDetail))"\)\]', body):
            derivatives.add(symbol)

    active = set()

    @lru_cache(None)
    def analyze(symbol):
        where, body = functions[symbol]
        if symbol in active:
            raise ValueError(f"{where}: recursive shader calls have no static work bound")
        active.add(symbol)
        blocks = dict(re.findall(r"^block (%\w+)(.*?)(?=^block |\Z)", body, re.M | re.S))

        # Slang's structured terminators give explicit merge, break and
        # continue labels. Stop each region at its edges, so a shared tail is
        # counted once and derivatives after reconvergence remain legal.
        def region(label, stops, nested):
            work = 0
            derives = returned = False
            while True:
                block = blocks[label]
                for callee in re.findall(r"\bcall (?:specialize\()?(%\w+)", block):
                    if callee in clips:
                        raise ValueError(f"{where}: clip can discard fragments")
                    derivative = callee in derivatives
                    if callee in functions:
                        cost, derivative = analyze(callee)
                        work += cost
                    if derivative and (nested or returned):
                        raise ValueError(f"{where}: derivative requires uniform control flow")
                    derives |= derivative

                term = block.rstrip().splitlines()[-1].strip()
                op, _, operands = term.partition("(")
                args = operands.rstrip(")").split(", ")
                if op in ("return_val", "unreachable"):
                    return work, derives, returned or op == "return_val"
                if op == "unconditionalBranch":
                    label = args[0]
                elif op == "loop":
                    bound = re.search(r"^\s*\[loopMaxIters\((\d+) : Int\)\]$", block, re.M)
                    if not bound:
                        raise ValueError(f"{where}: loop needs a statically proven bound")
                    head, label = args[:2]
                    inner, _, exits = region(head, stops | {head, label}, True)
                    work += int(bound[1]) * max(1, inner)
                    returned |= exits
                elif op in ("ifElse", "switch"):
                    if op == "ifElse":
                        label, arms = args[3], set(args[1:3])
                    else:
                        label, arms = args[1], set(args[2::2])
                    costs = []
                    for arm in arms - stops - {label}:
                        cost, _, exits = region(arm, stops | {label} | arms, True)
                        costs.append(cost)
                        returned |= exits
                    work += max(costs, default=0) if op == "ifElse" else sum(costs)
                else:
                    raise ValueError(f"{where}: unsupported Slang control flow {op}")
                if label in stops:
                    return work, derives, returned

        work, derives, _ = region(next(iter(blocks)), set(), False)
        if work > 256:
            raise ValueError(f"{where}: {work} loop iterations exceed the limit of 256")
        active.remove(symbol)
        return work, derives

    return {symbol for symbol in functions if analyze(symbol)[1]}


def check_shader(source: str, prelude: str, *, slangc: Path, directory: Path):
    """Type-check all authored helpers, including those unused by any entry point."""
    _check_tokens(source)
    compiler = slangc.resolve()

    def run(*args):
        process = subprocess.run([compiler, *args], cwd=directory, text=True,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if process.returncode:
            raise ValueError(process.stdout.strip() or f"slangc exited with {process.returncode}")
        return process.stdout

    (directory / "contract.slang").write_text(
        prelude + '\n#line 1 "authored.slang"\n' + source + "\n", encoding="utf-8")
    # The pinned Slang compiler normally removes even empty infinite loops
    # before serialization. Keep its early IR and inferred loop bounds.
    run("contract.slang", "-minimum-slang-optimization", "-dump-ast", "-o", "contract.slang-module")
    declarations = _declarations((directory / "contract.slang-ast").read_text(encoding="utf-8"))
    ir = run("-dump-module", "contract.slang-module")
    return ir, _check_ir(ir, declarations)
