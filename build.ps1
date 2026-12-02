# Builds bin\TidyTagPhone.wfx64, bin\tcplugintest.exe and the install zip bin\TidyTagPhone-<version>.zip.
param([string]$Version = '1.0.0', [string]$Fpc = 'C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe')
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
  New-Item -ItemType Directory -Force lib, bin | Out-Null
  & $Fpc -Mobjfpc -Sh -O2 -Fusrc -FUlib -FEbin '-oTidyTagPhone.wfx64' src\TidyTagPhone.lpr
  if ($LASTEXITCODE -ne 0) { throw 'plugin build failed' }
  & $Fpc -Mobjfpc -Sh -Fusrc -FUlib -FEbin tests\tcplugintest.lpr
  if ($LASTEXITCODE -ne 0) { throw 'test build failed' }
  # Total Commander installs a plugin when this zip is opened in it
  Compress-Archive -Force -Path bin\TidyTagPhone.wfx64, pluginst.inf -DestinationPath "bin\TidyTagPhone-$Version.zip"
} finally { Pop-Location }
