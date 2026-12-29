param(
    [string]$Build = (Join-Path $PSScriptRoot "..\.build\portable"),
    [string]$Dist = (Join-Path $PSScriptRoot "..\Dist\Custos-0.5.0"),
    [switch]$SkipNative,
    [switch]$SkipUiTest
)
$ErrorActionPreference = "Stop"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Build = [System.IO.Path]::GetFullPath($Build)
$Runtime = Join-Path $Build "windows"
if (-not $SkipNative) {
    python (Join-Path $PSScriptRoot "portable.py") windows --build $Build
    if ($LASTEXITCODE -ne 0) { throw "Native build failed" }
}
# Pack the existing Custos artwork as a Windows icon, no external graphics tools.
Add-Type -AssemblyName System.Drawing
$Original = [System.Drawing.Image]::FromFile((Join-Path $Root "Assets\Custos.png"))
$Buffer = [System.IO.MemoryStream]::new()
$Resized = [System.Drawing.Bitmap]::new($Original, 256, 256)
try {
    $Resized.Save($Buffer, [System.Drawing.Imaging.ImageFormat]::Png)
    $Writer = [System.IO.BinaryWriter]::new([System.IO.File]::Create((Join-Path $Runtime "Assets\Custos.ico")))
    try {
        $Writer.Write([byte[]](0,0,1,0,1,0,0,0,0,0,1,0,32,0))
        $Writer.Write([int]$Buffer.Length)
        $Writer.Write([int]22)
        $Writer.Write($Buffer.ToArray())
    } finally { $Writer.Dispose() }
} finally {
    $Resized.Dispose()
    $Buffer.Dispose()
    $Original.Dispose()
}
$Publish = Join-Path $Build ("publish-" + [Guid]::NewGuid().ToString("N").Substring(0,8))
$Package = Join-Path $Publish "Custos"
dotnet publish (Join-Path $Root "windows\Custos.csproj") -c Release -r win-x64 -p:Platform=x64 "-p:CustosRuntime=$Runtime" --self-contained true -o $Package
if ($LASTEXITCODE -ne 0) { throw "WinUI publish failed" }
$Exe = Join-Path $Package "Custos.exe"
foreach ($Item in @("Custos.exe", "Custos.pri", "App.xbf", "MainWindow.xbf", "custos_core.dll", "Runtime\love.exe", "Runtime\custos_lovely.dll", "Assets\custos.love","Assets\Presets\Steamodded.zip")) {
    if (-not (Test-Path -LiteralPath (Join-Path $Package $Item))) { throw "Missing $Item" }
}
if (-not $SkipUiTest) {
    $Probe = Start-Process -FilePath $Exe -ArgumentList "--custos-self-test" -WorkingDirectory $Package -PassThru
    if (-not $Probe.WaitForExit(90000)) {
        Stop-Process -InputObject $Probe
        throw "WinUI self-test timed out"
    }
    $Result = Get-Content -LiteralPath (Join-Path ([System.IO.Path]::GetTempPath()) ("Custos-" + $Probe.Id + ".test")) -Raw
    Write-Output $Result
    if ($Result -notlike "PASS*" -or $Probe.ExitCode -ne 0) { throw "WinUI self-test failed" }
}
Get-ChildItem -LiteralPath $Package -Recurse -Filter "*.pdb" -File | Remove-Item
New-Item -Path $Dist -ItemType Directory -Force | Out-Null
$Zip = Join-Path $Dist "Custos-Windows-x64.zip"
if (Test-Path -LiteralPath $Zip) { Move-Item -LiteralPath $Zip -Destination ($Zip + "." + [Guid]::NewGuid().ToString("N") + ".previous") }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($Publish, $Zip)
Get-FileHash -LiteralPath $Zip -Algorithm SHA256
