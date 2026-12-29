#Requires -Version 7.4
# SPDX-License-Identifier: MIT OR Apache-2.0
# Prepare native Windows Blood builds in the current PowerShell session.
param([string] $BinDir)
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
$out = "$PWD\out\sgl-d3d12\msvc"
New-Item -ItemType Directory -Force $out | Out-Null
$slang = (Resolve-Path ($env:SGL_SLANG_ROOT ?? "$root\.local\slang")).Path
$cross = (Resolve-Path ($env:SGL_SPIRV_CROSS_ROOT ?? "$root\.local\spirv-cross")).Path

$pack = @('spirv', '--msvc', '--output', $out)
if ($PWD.Path -eq $root -and $env:SGL_SHADER_EXAMPLES -ne '0') { $pack += '--examples' }
$previous = $env:SGL_BUILD_ROOT, $env:BLOOD_DB, $env:BLOOD_CC
$env:SGL_BUILD_ROOT = $PWD.Path
$env:BLOOD_DB = $null
$env:BLOOD_CC = $null
Push-Location "$root\tools\shader_tool"
try {
    blood run shaders.main --release -- pack @pack
} finally {
    Pop-Location
    $env:SGL_BUILD_ROOT, $env:BLOOD_DB, $env:BLOOD_CC = $previous
}
cl.exe /nologo /std:c11 /MD /O2 "/I$out" /c "$root\tools\shaders\assets.c" "/Fo$out\shader_index.obj"

# Compile SPIRV-Cross and the backend with the same C++ ABI and runtime.
$sources = @(
    "$cross\spirv_glsl.cpp", "$cross\spirv_hlsl.cpp", "$cross\spirv_cross.cpp",
    "$cross\spirv_cfg.cpp", "$cross\spirv_parser.cpp", "$cross\spirv_cross_parsed_ir.cpp",
    "$root\tools\slang\spirv.cpp", "$PSScriptRoot\slang_bridge.cpp", "$PSScriptRoot\dxc_bridge.cpp",
    "$PSScriptRoot\d3d12_host.cpp", "$PSScriptRoot\d3d12_resources.cpp", "$PSScriptRoot\d3d12_pipelines.cpp",
    "$PSScriptRoot\d3d12_passes.cpp", "$PSScriptRoot\d3d12_accel.cpp"
)
cl.exe /nologo /std:c++17 /EHsc /MD /O2 /utf-8 /MP4 "/I$slang\include" "/I$cross" /c @sources "/Fo$out/"

# sgl.host already compiles window_win32.c and requests sgl_native.lib.
$objects = foreach ($source in $sources) {
    Join-Path $out ([IO.Path]::GetFileNameWithoutExtension($source) + '.obj')
}
lib.exe /nologo "/out:$out\sgl_native.lib" "$out\shader_index.obj" @objects
$env:LIB = "$out;$env:LIB"
# The backend loads slang-compiler.dll, dxcompiler.dll and dxil.dll at run time.
$sdk = Join-Path $env:WindowsSdkDir bin $env:WindowsSDKVersion x64
$env:PATH = "$slang\bin;$sdk;$env:PATH"
if ($BinDir) {
    New-Item -ItemType Directory -Force $BinDir | Out-Null
    Copy-Item "$slang\bin\slang-compiler.dll", "$sdk\dxcompiler.dll", "$sdk\dxil.dll" -Destination $BinDir
}
