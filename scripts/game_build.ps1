#Requires -Version 7.4
# SPDX-License-Identifier: MIT OR Apache-2.0
param([string] $Engine, [string] $BinDir)

# Keep the MSVC environment for the link, and the runtime DLLs for later launches.
. "$Engine\tools\d3d12\build.ps1" | ForEach-Object { [Console]::Error.WriteLine($_) }
blood build @args
Copy-Item "$slang\bin\slang-compiler.dll", "$sdk\dxcompiler.dll", "$sdk\dxil.dll" -Destination $BinDir
