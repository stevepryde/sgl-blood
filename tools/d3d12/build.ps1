#Requires -Version 7.4
# SPDX-License-Identifier: MIT OR Apache-2.0
# Prepare native Windows Blood builds in the current PowerShell session.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

if ($env:SGL_BACKEND -and $env:SGL_BACKEND -ne 'd3d12') {
    throw "Unsupported SGL_BACKEND=$env:SGL_BACKEND for MSVC. Use d3d12."
}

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

# Use the compiler paired with the active Visual Studio C++ headers.
$slang = $env:SGL_SLANG_ROOT ?? "$root\.local\slang"
$sources = 'd3d12_host', 'd3d12_resources', 'd3d12_pipelines', 'd3d12_passes', 'd3d12_accel', 'dxc_bridge', 'slang_bridge'
$objects = foreach ($name in $sources) {
    $obj = "$out\$name.obj"
    cl.exe /nologo /std:c++17 /EHsc /MD /O2 /utf-8 "/I$slang\include" /c "$PSScriptRoot\$name.cpp" "/Fo$obj" | Out-Host
    $obj
}

# sgl.host already compiles window_win32.c and requests sgl_native.lib.
lib.exe /nologo "/out:$out\sgl_native.lib" @objects $wgsl
$env:LIB = "$out;$env:LIB"
# dxc_bridge dynamically loads both dxcompiler.dll and dxil.dll.
$sdk = Join-Path $env:WindowsSdkDir bin $env:WindowsSDKVersion x64
$env:PATH = "$sdk;$env:PATH"
