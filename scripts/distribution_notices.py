#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Generate a game's notices from its locked Blood packages and release inputs."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
if not __package__:
    sys.path.insert(0, str(ROOT))
from scripts import runtime_notices, source_notices


def library_paths():
    # Blood 0.0.26's pkg info takes a name, not a directory or a workspace glob.
    libraries = {}
    for path in sorted(ROOT.glob("pkg/*/package.blood")):
        match = re.search(r'^\s*name:\s*"([^"]+)"', path.read_text(encoding="utf-8"), re.M)
        if not match:
            raise ValueError(f"Cannot find package name in {path}")
        libraries[match[1]] = path.parent.relative_to(ROOT).as_posix()
    return libraries


def resolve(names):
    """Follow normal dependencies only. Blood resolves workspace and locked Git edges."""
    packages = {}
    pending = list(names)
    while pending:
        name = pending.pop()
        if name in packages:
            continue
        result = subprocess.run(["blood", "pkg", "info", name, "--frozen", "--json"],
                                capture_output=True)
        if result.returncode:
            # Blood diagnostics can include private Git URLs.
            raise ValueError(f"Cannot resolve {name} from this directory. Run blood pkg info "
                             f"{name} --frozen and check the game lockfile.")
        package = json.loads(result.stdout)
        if package["test_only"]:
            raise ValueError(f"{name} is a test-only package")
        packages[name] = package
        pending.extend(package["deps"])
    return packages


def sgl_packages(packages, libraries):
    """Only apply this checkout's source notices to packages from this revision."""
    selected = set()
    head = None
    pinned = False
    for name, package in packages.items():
        source = package["source"]
        if source["kind"] == "workspace":
            # Include local examples, but not game-owned packages with the same names.
            if Path(source["path"]).resolve().parent in (ROOT / "pkg", ROOT / "examples"):
                selected.add(name)
        elif source["kind"] == "git" and name in libraries and source.get("path") == libraries[name]:
            # A mirror of the same commit has identical contents. An unrelated
            # dependency can share a package path such as pkg/font.
            if head is None:
                head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
            if source["commit"] != head:
                repo = source["url"].rstrip("/").removesuffix(".git")
                if not repo.endswith(("/stevepryde/sgl-blood", ":stevepryde/sgl-blood")):
                    continue
                raise ValueError(f"Use an sgl-blood checkout at {name}'s locked revision "
                                 f"({source['commit']}). Pin all SGL packages together.")
            pinned = True
            selected.add(name)
    if pinned:
        dirty = subprocess.check_output([
            "git", "status", "--porcelain", "--", "licenses", "LICENSE*",
            "pkg/*/LICENSE*", "scripts/*notices.py",
        ], cwd=ROOT)
        if dirty:
            raise ValueError("Use unmodified notice files from the game's pinned SGL revision.")
    if not selected:
        raise ValueError("No SGL libraries found. Select the game package using SGL.")
    return selected


def package_notice(value):
    name, sep, path = value.partition("=")
    if not sep or not name or not path:
        raise argparse.ArgumentTypeError("expected NAME=FILE")
    return name, Path(path)


def generate(args):
    libraries = library_paths()
    if args.workspace and Path.cwd() != ROOT:
        raise ValueError("Run --workspace from the SGL root. For a game, use --package NAME.")
    roots = sorted(libraries.keys() - {"sgl.gpu_mock"}) if args.workspace else args.package
    packages = resolve(roots)
    selected = sgl_packages(packages, libraries)
    if args.target == "native" and "sgl.host" in selected:
        raise ValueError("sgl.host links a native graphics backend. Select metal, vulkan or d3d12.")

    texts = {}

    def add(label, text):
        text = source_notices.normalize(text).strip()
        if not text:
            raise ValueError(f"Empty notice for {label}")
        texts.setdefault(text, {})[label] = None

    supplied = set()
    for name, path in args.package_notice:
        if name not in packages:
            raise ValueError(f"{name} is outside the selected dependency graph")
        add(f"{name} ({path.name})", runtime_notices.read(path))
        supplied.add(name)

    rows = []
    for name, package in sorted(packages.items()):
        source = package["source"]
        row = f"{name}@{package['version']}"
        if source["kind"] == "git":
            row += f" ({source['commit']})"
        if name in selected:
            row += " — SGL, Stephen Pryde"
        elif runtime_notices.is_blood(package):
            row += " — Blood, Anomaly"
        elif source["kind"] != "workspace" and name not in supplied:
            raise ValueError(f"Missing upstream notices for {row}. Supply "
                             f"--package-notice {name}=FILE for its licence and attribution.")
        rows.append(row)

    add("SGL (LICENSE-MIT)", runtime_notices.read(ROOT / "LICENSE-MIT"))
    # Share the same terms as the ports. The appendix is an application template.
    apache = runtime_notices.read(ROOT / "LICENSE-APACHE").partition("   APPENDIX:")[0]
    add("SGL (LICENSE-APACHE)", apache)
    # Native hosts link a single archive containing all renderers. Web games
    # serve only the shader groups used by their selected renderer packages.
    if "sgl.gpu" in selected and args.target in ("metal", "vulkan", "d3d12"):
        selected.add("@shaders")
    for label, text in source_notices.sections(ROOT, selected):
        add(label, text)
    for label, text in runtime_notices.sections(ROOT, packages, args.target, args.slang_root,
                                               args.dxc_notice):
        add(label, text)
    for path in args.notice:
        add(path.name, runtime_notices.read(path))

    sections = [
        f"DISTRIBUTION NOTICES ({'SGL workspace, ' if args.workspace else ''}{args.target})",
        "SGL first-party code is available under either MIT or Apache-2.0.\n"
        "Third-party components retain their original terms.",
        "\n".join(rows),
    ]
    for text, labels in texts.items():
        sections.append("--- " + "\n\n".join(labels) + "\n\n" + text)
    return "\n\n".join(sections) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    scope = parser.add_mutually_exclusive_group(required=True)
    scope.add_argument("--workspace", action="store_true", help="all SGL libraries from the SGL root")
    scope.add_argument("--package", action="append", metavar="NAME", help="game package, repeatable")
    parser.add_argument("--target", required=True, choices=("native", "web", "metal", "vulkan", "d3d12"),
                        help="select native for a CPU-only build")
    parser.add_argument("--slang-root", type=Path, help="Slang SDK shipped with the game")
    parser.add_argument("--dxc-notice", type=Path, action="append", default=[], metavar="FILE_OR_DIR",
                        help="DXC redistribution notices or complete DXC distribution, repeatable")
    parser.add_argument("--package-notice", type=package_notice, action="append", default=[],
                        metavar="NAME=FILE", help="original notices for other dependencies, repeatable")
    parser.add_argument("--notice", type=Path, action="append", default=[], metavar="FILE",
                        help="additional notices such as game assets, repeatable")
    args = parser.parse_args()
    output = generate(args)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(output.encode("utf-8"))
    print(f"Wrote {args.output}. Include it in the game distribution.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"distribution_notices: {error}")
