#Requires -Version 7.4
# SPDX-License-Identifier: MIT OR Apache-2.0
# Prepare native Windows Blood builds in the current PowerShell session.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

if ($env:VSCMD_ARG_TGT_ARCH -ne 'x64') {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    Import-Module "$vs\Common7\Tools\Microsoft.VisualStudio.DevShell.dll"
    Enter-VsDevShell -VsInstallPath $vs -Arch amd64 -HostArch amd64 -SkipAutomaticLocation | Out-Null
}

$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$out = "$root\out\sgl-d3d12\msvc"
$target = 'x86_64-pc-windows-msvc'
New-Item -ItemType Directory -Force $out | Out-Null
$wgsl = $env:SGL_WGSL_LIB
if (!$wgsl) {
    $cargo = "$root\out\cargo"
    cargo build --manifest-path "$root\tools\wgsl\Cargo.toml" --target-dir $cargo --target $target --release --locked
    $wgsl = "$cargo\$target\release\sgl_wgsl.lib"
}

# Blood can invoke lld-link directly. Embed the backend and Rust runtime's
# system library dependencies in the COFF objects consumed by that link.
$flags = @("--target=$target", '-fms-runtime-lib=dll', '-O2', '-std=c++17')
foreach ($lib in 'd3d12', 'dxgi', 'ole32', 'ntdll', 'userenv', 'ws2_32', 'dbghelp', 'bcrypt', 'synchronization') {
    $flags += '-Xclang', "--dependent-lib=$lib"
}
$slang = $env:SGL_SLANG_ROOT ?? "$root\.local\slang"
$sources = 'd3d12_host', 'd3d12_resources', 'd3d12_pipelines', 'd3d12_passes', 'd3d12_accel', 'dxc_bridge', 'slang_bridge'
$objects = foreach ($name in $sources) {
    $obj = "$out\$name.obj"
    clang++.exe @flags "-I$slang\include" -c "$PSScriptRoot\$name.cpp" -o $obj
    $obj
}

# sgl.host already compiles window_win32.c and requests sgl_wgpu.lib.
llvm-lib.exe "/out:$out\sgl_wgpu.lib" @objects $wgsl
$env:LIB = "$out;$env:LIB"
# dxc_bridge dynamically loads both dxcompiler.dll and dxil.dll.
$sdk = Join-Path $env:WindowsSdkDir bin $env:WindowsSDKVersion x64
$env:PATH = "$sdk;$env:PATH"
