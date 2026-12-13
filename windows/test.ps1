param([string]$OutputDirectory=(Join-Path $PSScriptRoot 'build'))
$ErrorActionPreference='Stop'
$csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$src=@('ContextHelper.cs','Localization.cs','MainFormV2.cs','ModelManager.cs','ConfigEngine.cs','EnvironmentChecks.cs','EnvironmentDialog.cs') | ForEach-Object {Join-Path $PSScriptRoot $_}
$root=Join-Path $OutputDirectory ('test-fixtures-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $root | Out-Null
$cases=@(
 @{file='ConfigEngineTests.cs';main='EngineTests';args=@()},
 @{file='ModelManagerTests.cs';main='ModelManagerTests';args=@($root,(Join-Path $PSScriptRoot 'tests\fixtures\synthetic-models.json'))},
 @{file='UiTests.cs';main='UiTests';args=@($root)},
 @{file='BilingualTests.cs';main='BilingualTests';args=@((Join-Path $root 'bilingual'))},
 @{file='EnvironmentChecksTests.cs';main='EnvironmentChecksTests';args=@((Join-Path $root 'environment'))}
)
foreach($case in $cases){
 $out=Join-Path $OutputDirectory ($case.main+'.exe')
 & $csc /nologo /target:exe ("/main:"+$case.main) /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll ("/out:"+$out) $src (Join-Path $PSScriptRoot ('tests\'+$case.file))
 if($LASTEXITCODE -ne 0){throw "Compilation failed: $($case.main)"}
 $arguments=$case.args
 & $out @arguments
 if($LASTEXITCODE -ne 0){throw "Test failed: $($case.main)"}
}
