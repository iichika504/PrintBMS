param([Parameter(Mandatory = $true)][string]$Version)   # three parts, e.g. 1.0.1

$ErrorActionPreference = "Stop"
$repo = "iichika504/BloomShop"
$proj = Join-Path $PSScriptRoot "PrintShop.Maui\PrintShop.Maui.csproj"
$ks   = Join-Path $PSScriptRoot "printshop.keystore"

if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version must have three parts, like 1.0.1" }
if (-not (Test-Path $ks)) { throw "Keystore not found: $ks  (see the publishing guide, step 1)" }
if (-not $env:PS_KS_PASS) { throw "Set the keystore password first:  `$env:PS_KS_PASS = 'your-password'" }

# bump version name and version code
$text = [System.IO.File]::ReadAllText($proj)
$code = [int]([regex]::Match($text, '<ApplicationVersion>(\d+)</ApplicationVersion>').Groups[1].Value) + 1
$text = [regex]::Replace($text, '<ApplicationDisplayVersion>[^<]*</ApplicationDisplayVersion>', "<ApplicationDisplayVersion>$Version</ApplicationDisplayVersion>")
$text = [regex]::Replace($text, '<ApplicationVersion>\d+</ApplicationVersion>', "<ApplicationVersion>$code</ApplicationVersion>")
[System.IO.File]::WriteAllText($proj, $text)

dotnet publish $proj -f net9.0-android -c Release `
  -p:AndroidKeyStore=true -p:AndroidSigningKeyStore=$ks -p:AndroidSigningKeyAlias=printshop `
  -p:AndroidSigningKeyPass=env:PS_KS_PASS -p:AndroidSigningStorePass=env:PS_KS_PASS
if ($LASTEXITCODE -ne 0) { throw "Publish failed" }

$apk = Get-ChildItem (Split-Path $proj) -Recurse -Filter *-Signed.apk | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $apk) { throw "No signed APK found" }
New-Item -ItemType Directory -Force (Join-Path $PSScriptRoot "releases") | Out-Null
$dest = Join-Path $PSScriptRoot "releases\bloomshop-$Version.apk"
Copy-Item $apk.FullName $dest -Force
Write-Host "APK ready: $dest" -ForegroundColor Green

if (Get-Command gh -ErrorAction SilentlyContinue) {
    $notes = Read-Host "What's new in this version? (one line)"
    gh release create "bloomshop-v$Version" $dest --repo $repo --title "BloomShop $Version" --notes $notes
    Write-Host "Published v$Version to github.com/$repo" -ForegroundColor Green
} else {
    Write-Host "Upload it: github.com/$repo/releases -> Draft a new release -> tag v$Version -> attach the APK -> Publish."
}