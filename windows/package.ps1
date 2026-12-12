# Requires PowerShell 7 and the .NET 10 SDK. Does not run the account switcher.
$ErrorActionPreference = 'Stop'
$dist = Join-Path $PSScriptRoot '../dist'
$null = New-Item -ItemType Directory -Path $dist -Force

Push-Location $PSScriptRoot
try {
    dotnet --version
    dotnet run --project ./Tests/Agy.Tests.csproj -c Release
    if ($LASTEXITCODE -ne 0) { throw "Policy tests failed ($LASTEXITCODE)" }
    foreach ($rid in 'win-x64', 'win-arm64') {
        $out = Join-Path $dist $rid
        dotnet publish ./App/AgySwitcher.csproj -c Release -r $rid --self-contained true `
            -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true `
            -p:DebugType=None -p:DebugSymbols=false -o $out
        if ($LASTEXITCODE -ne 0) { throw "Publish $rid failed ($LASTEXITCODE)" }
        $exe = Join-Path $out 'AgySwitcher.exe'
        $zip = Join-Path $dist "AGY-Account-Switcher-$rid.zip"
        Compress-Archive -Path $exe, "$PSScriptRoot/README.md", "$PSScriptRoot/Interop.UIAutomationClient.LICENSE.txt" -DestinationPath $zip -Force
        $hash = (Get-FileHash -Algorithm SHA256 -Path $zip).Hash.ToLowerInvariant()
        "$hash  $(Split-Path -Leaf $zip)" | Set-Content -Path "$zip.sha256" -Encoding ascii
        Write-Host "$zip ($hash)"
    }
}
finally { Pop-Location }
