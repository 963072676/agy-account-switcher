# Requires PowerShell 7 and the .NET 10 SDK. Does not run the account switcher.
$ErrorActionPreference = 'Stop'
$dist = Join-Path $PSScriptRoot '../dist'
$null = New-Item -ItemType Directory -Path $dist -Force

function Invoke-DotnetBuild {
    & dotnet @args
    if ($LASTEXITCODE -ne 0) { throw "dotnet failed ($LASTEXITCODE)" }
}

Invoke-DotnetBuild run --project "$PSScriptRoot/Tests/Agy.Tests.csproj" -c Release
foreach ($rid in 'win-x64', 'win-arm64') {
    $out = Join-Path $dist $rid
    Invoke-DotnetBuild publish "$PSScriptRoot/App/AgySwitcher.csproj" -c Release -r $rid --self-contained true `
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true `
        -p:DebugType=None -p:DebugSymbols=false -o $out
    $exe = Join-Path $out 'AgySwitcher.exe'
    $zip = Join-Path $dist "AGY-Account-Switcher-$rid.zip"
    Compress-Archive -Path $exe, "$PSScriptRoot/README.md", "$PSScriptRoot/Interop.UIAutomationClient.LICENSE.txt" -DestinationPath $zip -Force
    $hash = (Get-FileHash -Algorithm SHA256 -Path $zip).Hash.ToLowerInvariant()
    "$hash  $(Split-Path -Leaf $zip)" | Set-Content -Path "$zip.sha256" -Encoding ascii
    Write-Host "$zip ($hash)"
}
