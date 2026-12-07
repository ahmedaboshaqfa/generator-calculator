<#
  Installs a private Android build toolchain (no admin, no Android Studio, no Gradle):
    <Root>\jdk                          Microsoft OpenJDK 17 (zip)
    <Root>\sdk\cmdline-tools\latest     Google Android command-line tools
    <Root>\sdk\build-tools\<BT>         aapt2, d8, zipalign, apksigner
    <Root>\sdk\platforms\android-<API>  android.jar
  Installing build-tools/platform requires accepting the Android SDK License
  (https://developer.android.com/studio/terms). Only pass -AcceptLicenses after the
  user has explicitly agreed to it.
#>
param(
  [string]$Root = "$env:LOCALAPPDATA\apk-toolchain",
  [string]$BuildTools = '35.0.0',
  [int]$Api = 35,
  [switch]$AcceptLicenses
)
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
New-Item -ItemType Directory -Force $Root, "$Root\dl" | Out-Null

if (-not (Test-Path "$Root\jdk\bin\java.exe")) {
  Write-Host 'Downloading Microsoft OpenJDK 17...'
  Invoke-WebRequest 'https://aka.ms/download-jdk/microsoft-jdk-17-windows-x64.zip' -OutFile "$Root\dl\jdk.zip"
  Expand-Archive "$Root\dl\jdk.zip" "$Root\jdk-tmp" -Force
  $j = Get-ChildItem "$Root\jdk-tmp" -Directory | Select-Object -First 1
  Move-Item $j.FullName "$Root\jdk"; Remove-Item -Recurse -Force "$Root\jdk-tmp"
}

$sdkm = "$Root\sdk\cmdline-tools\latest\bin\sdkmanager.bat"
if (-not (Test-Path $sdkm)) {
  Write-Host 'Downloading Android command-line tools...'
  Invoke-WebRequest 'https://dl.google.com/android/repository/commandlinetools-win-13114758_latest.zip' -OutFile "$Root\dl\cmdline.zip"
  Expand-Archive "$Root\dl\cmdline.zip" "$Root\sdk\cmdline-tmp" -Force
  New-Item -ItemType Directory -Force "$Root\sdk\cmdline-tools" | Out-Null
  Move-Item "$Root\sdk\cmdline-tmp\cmdline-tools" "$Root\sdk\cmdline-tools\latest"; Remove-Item -Recurse -Force "$Root\sdk\cmdline-tmp"
}

$need = @()
if (-not (Test-Path "$Root\sdk\build-tools\$BuildTools\aapt2.exe")) { $need += "build-tools;$BuildTools" }
if (-not (Test-Path "$Root\sdk\platforms\android-$Api\android.jar")) { $need += "platforms;android-$Api" }
if ($need) {
  if (-not $AcceptLicenses) { throw "Missing $($need -join ', '). Re-run with -AcceptLicenses once the user has agreed to the Android SDK License." }
  $env:JAVA_HOME = "$Root\jdk"; $env:Path = "$Root\jdk\bin;$env:Path"
  Write-Host "Installing $($need -join ', ')..."
  if (-not (Test-Path "$Root\sdk\licenses\android-sdk-license")) {
    # sdkmanager ignores answers piped from PowerShell/cmd on Windows; Git Bash's `yes` works.
    $bash = (Get-Command bash -ErrorAction SilentlyContinue).Source
    if (-not $bash -and (Test-Path "$env:ProgramFiles\Git\bin\bash.exe")) { $bash = "$env:ProgramFiles\Git\bin\bash.exe" }
    if (-not $bash) { throw "Accept the licenses once by running in a terminal: `"$sdkm`" --sdk_root=`"$Root\sdk`" --licenses" }
    $u = { param($p) ($p -replace '\\', '/') }
    & $bash -c "export JAVA_HOME='$(& $u "$Root\jdk")'; yes | '$(& $u $sdkm)' --sdk_root='$(& $u "$Root\sdk")' --licenses" | Out-Null
  }
  & $sdkm "--sdk_root=$Root\sdk" @need
  if ($LASTEXITCODE -ne 0) { throw 'sdkmanager failed' }
}
Remove-Item -Recurse -Force "$Root\dl" -ErrorAction SilentlyContinue
foreach ($p in "$Root\sdk\build-tools\$BuildTools\aapt2.exe", "$Root\sdk\platforms\android-$Api\android.jar", "$Root\jdk\bin\javac.exe") { if (-not (Test-Path $p)) { throw "Setup incomplete: $p is missing" } }
Write-Host "Toolchain ready at $Root"
