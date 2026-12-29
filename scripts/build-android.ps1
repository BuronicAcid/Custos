param(
    [string]$Build = (Join-Path $PSScriptRoot "..\.build\portable"),
    [string]$Dist = (Join-Path $PSScriptRoot "..\Dist\Custos-0.5.0"),
    [string]$KeyDirectory = (Join-Path $env:LOCALAPPDATA "Custos\Signing"),
    [string]$BuildTools = "36.0.0",
    [switch]$SkipNative,
    [switch]$UnsignedOnly,
    [switch]$InitializeSigning
)
$ErrorActionPreference = "Stop"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Build = [System.IO.Path]::GetFullPath($Build)
$Dist = [System.IO.Path]::GetFullPath($Dist)
$Runtime = Join-Path $Build "android"
$Project = Join-Path $Root "android"
$Sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { $env:ANDROID_SDK_ROOT }
$Tools = Join-Path $Sdk "build-tools\$BuildTools"
$Signer = Join-Path $Tools "apksigner.bat"
$Align = Join-Path $Tools "zipalign.exe"
$KeyTool = Join-Path $env:JAVA_HOME "bin\keytool.exe"

if (-not $SkipNative) {
    python (Join-Path $PSScriptRoot "portable.py") android --build $Build --source-love
    if ($LASTEXITCODE -ne 0) { throw "Native build failed" }
}
gradle -p $Project "-PcustosRuntime=$Runtime" assembleRelease
if ($LASTEXITCODE -ne 0) { throw "Android build failed" }
$Unsigned = @(Get-ChildItem -Path (Join-Path $Project "build\outputs\apk\release") -File -Filter "*-unsigned.apk")
if ($Unsigned.Count -ne 1) { throw "Expected one unsigned release APK" }
$Aligned = Join-Path $Build "Custos-aligned.apk"
& $Align -P 16 -f 4 $Unsigned[0].FullName $Aligned
if ($LASTEXITCODE -ne 0) { throw "APK alignment failed" }
if ($UnsignedOnly) { Write-Output $Aligned; return }

# The key and DPAPI-protected passphrase stay on this Windows user profile.
# Never generate a replacement silently if either file is missing.
$KeyDirectory = [System.IO.Path]::GetFullPath($KeyDirectory)
foreach ($Path in @($Root, $Dist, $Build)) {
    $Prefix = $Path.TrimEnd("\") + "\"
    if (($KeyDirectory + "\").StartsWith($Prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Choose a key directory outside the repository, builds and distributions."
    }
}
$Store = Join-Path $KeyDirectory "custos-release.p12"
$Secret = Join-Path $KeyDirectory "custos-release.dpapi"
$New = -not (Test-Path -LiteralPath $Store) -and -not (Test-Path -LiteralPath $Secret)
if ($New -and -not $InitializeSigning) {
    throw "Missing Custos key. Restore it or pass -InitializeSigning for the first release."
}
if ($New) {
    if (Test-Path -LiteralPath $KeyDirectory) {
        if (Get-ChildItem -LiteralPath $KeyDirectory -Force) { throw "Initial signing directory must be empty" }
    } else { New-Item -ItemType Directory -Path $KeyDirectory | Out-Null }
    $Acl = Get-Acl -LiteralPath $KeyDirectory
    $Acl.SetAccessRuleProtection($true, $false)
    $UserId = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $Rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $UserId, "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow")
    $Acl.AddAccessRule($Rule)
    Set-Acl -LiteralPath $KeyDirectory -AclObject $Acl
    $Random = [byte[]]::new(36)
    $Generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $Generator.GetBytes($Random) } finally { $Generator.Dispose() }
    $Password = ConvertTo-SecureString -String ([Convert]::ToBase64String($Random)) -AsPlainText -Force
    [Array]::Clear($Random, 0, $Random.Length)
    ConvertFrom-SecureString -SecureString $Password | Set-Content -LiteralPath $Secret -Encoding ASCII -NoNewline
} else {
    if (-not ((Test-Path -LiteralPath $Store) -and (Test-Path -LiteralPath $Secret))) {
        throw "Incomplete signing directory. Restore both original files."
    }
    $Password = ConvertTo-SecureString -String (Get-Content -LiteralPath $Secret -Raw)
}
$Signed = Join-Path $Build "Custos-signed.apk"
try {
    $env:CUSTOS_APK_PASSWORD = [System.Net.NetworkCredential]::new("", $Password).Password
    if ($New) {
        & $KeyTool -genkeypair -keystore $Store -storetype PKCS12 -alias custos-release -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=Custos Android" -storepass:env CUSTOS_APK_PASSWORD -keypass:env CUSTOS_APK_PASSWORD
        if ($LASTEXITCODE -ne 0) { throw "Signing key generation failed" }
    }
    & $Signer sign --ks $Store --ks-key-alias custos-release --ks-pass env:CUSTOS_APK_PASSWORD --key-pass env:CUSTOS_APK_PASSWORD --out $Signed $Aligned
    if ($LASTEXITCODE -ne 0) { throw "APK signing failed" }
} finally {
    Remove-Item Env:CUSTOS_APK_PASSWORD -ErrorAction SilentlyContinue
    $Password.Dispose()
}
& $Signer verify --verbose --print-certs $Signed
if ($LASTEXITCODE -ne 0) { throw "Invalid APK signature" }
& $Align -c -P 16 4 $Signed
if ($LASTEXITCODE -ne 0) { throw "Signed APK alignment check failed" }
New-Item -ItemType Directory -Force -Path $Dist | Out-Null
$Apk = Join-Path $Dist "Custos-Android-arm64.apk"
Copy-Item -LiteralPath $Signed -Destination $Apk
Get-FileHash -LiteralPath $Apk -Algorithm SHA256
