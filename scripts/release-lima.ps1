<#
LiMa Android release: bump version, analyze + test, build APK, publish a GitHub Release (modelled on release.ps1).
Usage: scripts\release-lima.ps1 <minor|patch|X.Y.Z> [-Notes "text" | -NotesFile path] [-DryRun]
LiMa shares the GitHub repo with MoMa: tag lima-vX.Y.Z+N, asset LiMa-X.Y.Z-N.apk, and the release is created with
--latest=false so MoMa's /releases/latest stays MoMa. LiMa's updater lists /releases and picks the newest lima-v tag.
Only apps/lima/pubspec.yaml carries LiMa's version; +BUILD always increments by 1 and never resets.
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Bump,
    [string]$Notes,
    [string]$NotesFile,
    [switch]$DryRun
)
# Native tools (git, gh, flutter) write progress to stderr; under 'Stop' Windows PowerShell 5.1 would abort on it.
# Every native call below is checked through $LASTEXITCODE instead.
$ErrorActionPreference = 'Continue'

function Invoke-Probe([scriptblock]$Block) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Block *> $null } catch { }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    return $code
}

function Fail([string]$msg) { Write-Host "Loi: $msg" -ForegroundColor Red; exit 1 }
function Run([string]$what, [scriptblock]$cmd) {
    & $cmd
    if ($LASTEXITCODE -ne 0) { throw "$what that bai (exit $LASTEXITCODE)" }
}

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$App = Join-Path $Root 'apps\lima'
$PubspecRel = 'apps/lima/pubspec.yaml'
$Pubspec = Join-Path $Root $PubspecRel
$Utf8 = New-Object System.Text.UTF8Encoding($false)
Set-Location $Root

if ($NotesFile -and -not (Test-Path $NotesFile)) { Fail "khong thay file ghi chu: $NotesFile" }
foreach ($tool in 'git', 'gh', 'flutter') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Fail "khong tim thay $tool trong PATH" }
}
if ((Invoke-Probe { gh auth status }) -ne 0) { Fail 'gh chua dang nhap (gh auth login)' }

# 1. Clean LiMa tree (the APK is built from apps/lima only; other folders may be in progress elsewhere)
if (git status --porcelain -- apps/lima) { Fail 'apps/lima chua sach; commit hoac stash truoc khi phat hanh' }

# 2. Next version
$text = [IO.File]::ReadAllText($Pubspec)
$m = [regex]::Match($text, '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$')
if (-not $m.Success) { Fail "khong doc duoc 'version: X.Y.Z+N' trong $PubspecRel" }
$ma = [int]$m.Groups[1].Value; $mi = [int]$m.Groups[2].Value; $pa = [int]$m.Groups[3].Value; $build = [int]$m.Groups[4].Value
$cur = [version]"$ma.$mi.$pa"
switch ($Bump) {
    'minor' { $new = "$ma.$($mi + 1).0" }
    'patch' { $new = "$ma.$mi.$($pa + 1)" }
    default {
        if ($Bump -notmatch '^\d+\.\d+\.\d+$') { Fail "phien ban khong hop le: $Bump" }
        if ([version]$Bump -le $cur) { Fail "$Bump phai lon hon phien ban hien tai $cur" }
        $new = $Bump
    }
}
$newBuild = $build + 1
$full = "$new+$newBuild"
$tag = "lima-v$full"
Write-Host "Phat hanh LiMa: $cur+$build -> $full (tag $tag)"

# 3. Version / tag must not exist yet
git fetch --tags --quiet origin
if ($LASTEXITCODE -ne 0) { Fail 'khong fetch duoc tag tu origin' }
if (git tag --list $tag) { Fail "tag $tag da ton tai" }
$sameVersion = git tag --list "lima-v$new+*"
if ($sameVersion) { Fail "phien ban LiMa $new da duoc phat hanh ($($sameVersion -join ', '))" }
if ((Invoke-Probe { gh release view $tag }) -eq 0) { Fail "GitHub Release $tag da ton tai" }

# Fallback API address (build-time only, never committed): a JSON file with MOMA_API_FALLBACK / LIMA_API_FALLBACK.
# Present -> passed to flutter build with --dart-define-from-file; absent -> the app has no fallback (docs/RELEASE.md).
$Endpoints = Join-Path $env:USERPROFILE 'MoMa-keys\api-endpoints.json'
$DefineArgs = @()
if (Test-Path -LiteralPath $Endpoints) {
    try { $ep = Get-Content -LiteralPath $Endpoints -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Fail "api-endpoints.json khong phai JSON hop le: $Endpoints" }
    $v = $ep.LIMA_API_FALLBACK
    if (-not $v) { Write-Host "Canh bao: api-endpoints.json khong co LIMA_API_FALLBACK: build khong co dia chi du phong" -ForegroundColor Yellow }
    elseif ($v -notmatch '^https://') { Fail "LIMA_API_FALLBACK phai bat dau bang https://" }
    else { Write-Host 'Dia chi API du phong: co (tu api-endpoints.json)' }
    $DefineArgs = @("--dart-define-from-file=$Endpoints")
} else {
    Write-Host "Khong thay $Endpoints - build khong co dia chi API du phong" -ForegroundColor Yellow
}

# 4. Analyze + tests
Push-Location $App
try {
    flutter analyze --fatal-infos
    if ($LASTEXITCODE -ne 0) { Fail 'flutter analyze that bai' }
    flutter test
    if ($LASTEXITCODE -ne 0) { Fail 'flutter test that bai' }
} finally { Pop-Location }

# 5. Bump the version (LiMa's only versioned file)
function Restore-VersionFiles { git checkout -- $PubspecRel 2>$null | Out-Null }

$apk = Join-Path $Root "dist\LiMa-$new-$newBuild.apk"
try {
    $r = [regex]::new('^version:.*$', 'Multiline')
    [IO.File]::WriteAllText($Pubspec, $r.Replace($text, "version: $full", 1), $Utf8)

    # 6. Build
    Push-Location $App
    try { Run 'flutter build apk' { flutter build apk --release @DefineArgs } } finally { Pop-Location }
    New-Item -ItemType Directory -Force (Join-Path $Root 'dist') | Out-Null
    Copy-Item (Join-Path $App 'build\app\outputs\flutter-apk\app-release.apk') $apk -Force
    $sha = (Get-FileHash $apk -Algorithm SHA256).Hash.ToLower()
    Write-Host "APK: $apk ($sha)"
} catch {
    Write-Host "That bai: $_ - khoi phuc file phien ban" -ForegroundColor Red
    Restore-VersionFiles
    exit 1
}

if ($DryRun) {
    Restore-VersionFiles
    Write-Host "Dry run: da build, khong commit/push/phat hanh; da khoi phuc $PubspecRel."
    Write-Host "Se chay: git commit -m `"release: LiMa $full`"; git push; gh release create $tag $apk --latest=false --title `"LiMa $new (build $newBuild)`""
    exit 0
}

# 7. Release notes
$notesTmp = [IO.Path]::GetTempFileName()
if ($NotesFile) {
    Copy-Item $NotesFile $notesTmp -Force
} elseif ($Notes) {
    [IO.File]::WriteAllText($notesTmp, "$Notes`n", $Utf8)
} else {
    $lastTag = git describe --tags --abbrev=0 --match 'lima-v*' 2>$null
    if ($LASTEXITCODE -eq 0 -and $lastTag) {
        $log = git log --no-merges --pretty='- %s' "$lastTag..HEAD" -- apps/lima
    } else {
        $log = git log --no-merges --pretty='- %s' -n 30 -- apps/lima
    }
    [IO.File]::WriteAllText($notesTmp, "## Thay doi`n" + ($log -join "`n") + "`n", $Utf8)
}

# 8. Commit, push, publish (never marked latest: /releases/latest stays MoMa's)
Run 'git add' { git add -- $PubspecRel }
Run 'git commit' { git commit -m "release: LiMa $full" }
$branch = git rev-parse --abbrev-ref HEAD
Run 'git push' { git push origin $branch }
$sha = git rev-parse HEAD
Run 'gh release create' { gh release create $tag $apk --target $sha --latest=false --title "LiMa $new (build $newBuild)" --notes-file $notesTmp }
Remove-Item $notesTmp -ErrorAction SilentlyContinue
Write-Host "Da phat hanh $tag"
