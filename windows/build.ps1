param([string]$OutputDirectory = (Join-Path $PSScriptRoot 'build'))
$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw '需要 Windows .NET Framework 4.x 编译器。' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$sources = @('ContextHelper.cs','Localization.cs','MainFormV2.cs','ModelManager.cs','ConfigEngine.cs','EnvironmentChecks.cs','EnvironmentDialog.cs') | ForEach-Object { Join-Path $PSScriptRoot $_ }
$output = Join-Path $OutputDirectory 'CodexContextHelper-ui.exe'
& $compiler /nologo /target:winexe /main:Program /platform:anycpu /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll "/out:$output" $sources
if ($LASTEXITCODE -ne 0) { throw '编译失败。' }
Get-FileHash -LiteralPath $output -Algorithm SHA256
