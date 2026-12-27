param([switch]$TestUi, [switch]$LargeTest)
$ErrorActionPreference = "Stop"
$root = (Resolve-Path "$PSScriptRoot\..").Path
$dest = Join-Path $root 'dist\Windows'
# The local SDK is optional. A clean checkout builds with dotnet 10 from PATH.
if (Test-Path -LiteralPath "$root\.tooling\dotnet\dotnet.exe") {
    $env:DOTNET_ROOT = "$root\.tooling\dotnet"
    $env:DOTNET_CLI_HOME = "$root\.tooling"
    $env:NUGET_PACKAGES = "$root\.tooling\packages"
    $env:PATH = "$env:DOTNET_ROOT;$env:PATH"
    $env:DOTNET_CLI_TELEMETRY_OPTOUT = 1
    $env:DOTNET_GENERATE_ASPNET_CERTIFICATE = "false"
}
function Invoke-DotnetBuild([string[]]$Parameters) {
    dotnet @Parameters
    if ($LASTEXITCODE -ne 0) { throw "dotnet exited with $LASTEXITCODE" }
}
Push-Location $root
try {
    $tests=@('run','--project','Windows/ReelCopy.Tests','-c','Release')
    if ($LargeTest) {$tests+=@('--','--large')}
    Invoke-DotnetBuild $tests
    if ($TestUi) { Invoke-DotnetBuild @('run','--project','Windows/ReelCopy.UITests','-c','Release') }
    Invoke-DotnetBuild @('publish','Windows/ReelCopy.Desktop','-c','Release','-r','win-x64','--self-contained','true',
        '-p:PublishSingleFile=true','-p:IncludeNativeLibrariesForSelfExtract=true',
        '-p:EnableCompressionInSingleFile=true','-p:DebugType=None','-p:DebugSymbols=false','-o',$dest)
    Get-FileHash "$dest\ReelCopy.exe" -Algorithm SHA256
} finally { Pop-Location }
