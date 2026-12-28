param(
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$')][string]$Version,
    [Parameter(Mandatory)][string]$Notes,
    [string]$SigningThumbprint = $env:WINDECK_SIGNING_THUMBPRINT,
    [string]$SigningTemplate = $env:WINDECK_SIGNING_TEMPLATE,
    [switch]$RequireSigning
)
$ErrorActionPreference = 'Stop'
if ($SigningThumbprint -and $SigningTemplate) {
    throw 'Configure one Windows signing method.'
}

$signing = @()
if ($SigningThumbprint) {
    if ($SigningThumbprint -notmatch '^[0-9a-fA-F]{40}$') {
        throw 'Use the 40-digit thumbprint of a code signing certificate available to SignTool.'
    }
    $signing = @('--signParams', "/sha1 $SigningThumbprint /fd SHA256 /tr http://timestamp.digicert.com /td SHA256")
} elseif ($SigningTemplate) {
    if ($SigningTemplate -notmatch '\{\{file(\.\.\.)?\}\}') {
        throw 'The signing command must include the Velopack file placeholder.'
    }
    $signing = @('--signTemplate', $SigningTemplate)
} elseif ($RequireSigning) {
    throw 'Configure a trusted publisher certificate or signing tool for the Windows signing runner.'
}

function Assert-AuthenticodeSignature([string]$Executable) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Executable
    if ($signature.Status -ne 'Valid' -or -not $signature.TimeStamperCertificate -or
        $signature.SignerCertificate.Subject -eq $signature.SignerCertificate.Issuer) {
        throw "Expected a valid, timestamped Authenticode signature on $Executable"
    }
    Write-Host "Verified $Executable, signed by $($signature.SignerCertificate.Subject)"
}
$notesPath = (Resolve-Path $Notes).Path
$notesDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ([System.Guid]::NewGuid().ToString())
New-Item -ItemType Directory $notesDirectory | Out-Null
$bundledNotes = Join-Path $notesDirectory 'notes.txt'
Copy-Item $notesPath $bundledNotes
Push-Location "$PSScriptRoot/../windows"
try {
    python -m pip install -r requirements.txt pyinstaller
    if ($LASTEXITCODE) { throw 'Dependency installation failed' }
    python -B -m unittest discover -s tests -v
    if ($LASTEXITCODE) { throw 'WinDeck tests failed' }
    python -c "from winrt.windows.devices.lights import LampArray; from winrt.windows.devices.enumeration import DeviceInformation; from winrt.windows.ui import Color; print('Windows lighting API available')"
    if ($LASTEXITCODE) { throw 'Windows lighting dependencies missing' }
    python -m PyInstaller --noconfirm --onedir --windowed --collect-submodules winrt --collect-all pywinauto --collect-submodules pycaw --collect-all velopack --hidden-import websockets.asyncio.server --icon windeck.ico --add-data 'ui;ui' --add-data '../macDeckk/DeckCatalog.json;.' --add-data '../LICENSE;.' --add-data "$bundledNotes;release-notes" --name WinDeck windeck.py
    if ($LASTEXITCODE) { throw 'WinDeck build failed' }
    $output = '../release/out/windows'
    vpk pack --runtime win-x64 --channel win --packId WinDeck --packVersion $Version --packDir dist/WinDeck --mainExe WinDeck.exe --releaseNotes $notesPath --outputDir $output @signing
    if ($LASTEXITCODE) { throw 'Velopack packaging failed' }

    if ($signing.Count -gt 0) {
        $setup = Get-ChildItem -LiteralPath $output -File -Filter 'WinDeck-win-Setup.exe'
        $package = Get-ChildItem -LiteralPath $output -File -Filter "WinDeck-$Version-full.nupkg"
        if (-not $setup -or -not $package) { throw 'Expected the WinDeck installer and full update package.' }
        Assert-AuthenticodeSignature $setup.FullName

        $inspectionDir = Join-Path $notesDirectory 'verified-package'
        [System.IO.Compression.ZipFile]::ExtractToDirectory($package.FullName, $inspectionDir)
        $app = Get-ChildItem -LiteralPath $inspectionDir -Recurse -File -Filter 'WinDeck.exe'
        if (@($app).Count -ne 1) { throw 'Expected one WinDeck.exe in the full update package.' }
        Assert-AuthenticodeSignature $app.FullName
    }
} finally {
    Pop-Location
    Remove-Item $notesDirectory -Recurse
}
