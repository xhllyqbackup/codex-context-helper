param(
    [string]$OutputDirectory = (Join-Path $PSScriptRoot 'build'),
    [string]$ManagedExePath,
    [string]$WindowsSdkDirectory
)
$ErrorActionPreference = 'Stop'

# Build tools are developer-only dependencies. The delivered EXE uses /MT,
# Win32 and an embedded managed UI; PowerShell is not a launch dependency.
if ([string]::IsNullOrWhiteSpace($ManagedExePath)) {
    $ManagedExePath = Join-Path $OutputDirectory 'CodexContextHelper-ui.exe'
}
if (!(Test-Path -LiteralPath $ManagedExePath -PathType Leaf)) {
    throw "托管主界面不存在，请先构建主界面并通过 ManagedExePath 指定：$ManagedExePath"
}
$ManagedExePath = (Resolve-Path -LiteralPath $ManagedExePath).Path
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$installation = if (Test-Path $vswhere) { & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1 }
if (!$installation) { throw 'Install Visual Studio Build Tools with Desktop development with C++.' }
$msvcParent = Join-Path $installation 'VC\Tools\MSVC'
$msvc = Get-ChildItem -LiteralPath $msvcParent -Directory |
    Where-Object { $_.Name -match '^\d+(\.\d+)+$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\Hostx64\x64\cl.exe') -PathType Leaf) } |
    Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (!$msvc) { throw '未找到 Visual Studio x64 C++ 编译器。' }
$compiler = Join-Path $msvc.FullName 'bin\Hostx64\x64\cl.exe'
if (!(Test-Path -LiteralPath $compiler -PathType Leaf)) { throw '未找到 Visual Studio x64 C++ 编译器。' }
$msvcRoot = Split-Path (Split-Path (Split-Path (Split-Path $compiler -Parent) -Parent) -Parent) -Parent

if ([string]::IsNullOrWhiteSpace($WindowsSdkDirectory)) {
    $sdkRoots = @('C:\Program Files (x86)\Windows Kits\10', 'C:\Program Files\Windows Kits\10')
    $sdkCandidates = foreach ($sdkRoot in $sdkRoots) {
        if (Test-Path -LiteralPath (Join-Path $sdkRoot 'Include') -PathType Container) {
            foreach ($candidate in (Get-ChildItem -LiteralPath (Join-Path $sdkRoot 'Include') -Directory)) {
                if ($candidate.Name -match '^\d+\.\d+\.\d+\.\d+$') {
                    [pscustomobject]@{ Root = $sdkRoot; Version = [version]$candidate.Name }
                }
            }
        }
    }
    $newestSdk = $sdkCandidates | Sort-Object Version -Descending | Select-Object -First 1
    if ($newestSdk) { $WindowsSdkDirectory = $newestSdk.Root }
}
if ([string]::IsNullOrWhiteSpace($WindowsSdkDirectory)) {
    throw '未找到完整 Windows SDK。请安装 Microsoft 官方 Windows SDK，或用 WindowsSdkDirectory 指定官方 SDK 解包目录。此依赖仅用于构建，使用便携版不需要 SDK。'
}
$sdkInclude = Join-Path $WindowsSdkDirectory 'Include'
$sdkVersion = Get-ChildItem -LiteralPath $sdkInclude -Directory | Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
    Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (!$sdkVersion) { throw '指定目录不是完整 Windows SDK（缺少版本 Include 目录）。' }
$sdkTag = $sdkVersion.Name
$resourceCompiler = Join-Path $WindowsSdkDirectory "bin\$sdkTag\x64\rc.exe"
if (!(Test-Path -LiteralPath $resourceCompiler -PathType Leaf)) {
    $resourceCompiler = Join-Path $WindowsSdkDirectory 'bin\x64\rc.exe'
}
if (!(Test-Path -LiteralPath $resourceCompiler -PathType Leaf)) { throw 'Windows SDK 缺少 x64 rc.exe。' }

New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$OutputDirectory = (Resolve-Path -LiteralPath $OutputDirectory).Path
$output = Join-Path $OutputDirectory 'Codex上下文调整助手便携版.exe'
if ([string]::Equals($ManagedExePath, $output, [StringComparison]::OrdinalIgnoreCase)) {
    throw '托管输入与原生输出不能是同一个文件。请将托管主界面命名为 CodexContextHelper-ui.exe。'
}
$rcPath = Join-Path $OutputDirectory 'CodexContextHelper-native.rc'
$resPath = Join-Path $OutputDirectory 'CodexContextHelper-native.res'
$objectPath = Join-Path $OutputDirectory 'CodexContextHelper-native.obj'
$payloadResourcePath = $ManagedExePath.Replace('\', '\\').Replace('"', '\"')
$resourceText = @"
#include <windows.h>
101 RCDATA "$payloadResourcePath"
1 VERSIONINFO
FILEVERSION 2,3,0,0
PRODUCTVERSION 2,3,0,0
FILEOS 0x40004L
FILETYPE 0x1L
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "040904B0"
    BEGIN
      VALUE "FileDescription", "Codex 上下文调整助手便携版\0"
      VALUE "ProductName", "Codex 模型与上下文配置助手\0"
      VALUE "FileVersion", "2.3.0.0\0"
      VALUE "ProductVersion", "2.3.0.0\0"
      VALUE "OriginalFilename", "Codex上下文调整助手便携版.exe\0"
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x0409, 1200
  END
END
"@
[IO.File]::WriteAllText($rcPath, $resourceText, [Text.UTF8Encoding]::new($true))
$includeDirectories = @((Join-Path $msvcRoot 'include')) + @('ucrt', 'shared', 'um') | ForEach-Object {
    if ($_ -in @('ucrt', 'shared', 'um')) { Join-Path $sdkVersion.FullName $_ } else { $_ }
}
$libraryDirectories = @((Join-Path $msvcRoot 'lib\x64'), (Join-Path $WindowsSdkDirectory "Lib\$sdkTag\ucrt\x64"), (Join-Path $WindowsSdkDirectory "Lib\$sdkTag\um\x64"))
foreach ($path in $includeDirectories + $libraryDirectories) {
    if (!(Test-Path -LiteralPath $path -PathType Container)) { throw "构建依赖目录不存在：$path" }
}
$oldInclude = $env:INCLUDE
$oldLib = $env:LIB
$oldPath = $env:PATH
try {
    $env:INCLUDE = $includeDirectories -join ';'
    $env:LIB = $libraryDirectories -join ';'
    $env:PATH = (Split-Path $resourceCompiler -Parent) + ';' + (Split-Path $compiler -Parent) + ';' + $oldPath
    & $resourceCompiler /nologo /c65001 "/fo$resPath" $rcPath
    if ($LASTEXITCODE -ne 0) { throw '原生资源编译失败。' }
    $compileArgs = @('/nologo', '/O2', '/MT', '/W4', '/EHsc', '/std:c++17', '/utf-8', '/DUNICODE', '/D_UNICODE', '/DWIN32_LEAN_AND_MEAN', '/D_WIN32_WINNT=0x0601', "/Fo$objectPath", (Join-Path $PSScriptRoot 'NativeBootstrap.cpp'), $resPath,
        '/link', '/SUBSYSTEM:WINDOWS', '/MACHINE:X64', '/DYNAMICBASE', '/NXCOMPAT', '/MANIFEST:EMBED', '/MANIFESTUAC:level=''asInvoker'' uiAccess=''false''', "/OUT:$output")
    & $compiler @compileArgs
    if ($LASTEXITCODE -ne 0) { throw '原生启动入口编译失败。' }
} finally {
    $env:INCLUDE = $oldInclude
    $env:LIB = $oldLib
    $env:PATH = $oldPath
}
Get-FileHash -LiteralPath $output -Algorithm SHA256
