<#
  Wraps an HTML app in a native Android WebView shell and builds a signed APK,
  using only JDK + Android build-tools (aapt2, javac, d8, zipalign, apksigner). No Gradle.

  Example:
    powershell -ExecutionPolicy Bypass -File build-apk.ps1 -Source C:\work\app.html `
      -AppName "My App" -PackageId com.example.myapp -ThemeColor "#f4c20d" -IconShape bolt -OutDir C:\work
#>
param(
  [Parameter(Mandatory)][string]$Source,          # an .html file, or a folder containing index.html
  [Parameter(Mandatory)][string]$AppName,
  [string]$PackageId,                             # e.g. com.example.myapp (letters, digits, dots)
  [string]$VersionName = '1.0',
  [int]$VersionCode = 0,                          # 0 = minutes since 2024-01-01, always increasing
  [string]$ThemeColor = '#ffffff',                # status/navigation bar area and icon background
  [string]$IconPng,                               # optional square PNG for the launcher icon
  [string]$IconText,                              # optional 1-2 characters drawn on the icon
  [ValidateSet('text','bolt')][string]$IconShape = 'text',
  [string]$IconInk = '',                          # icon foreground colour (auto if empty)
  [switch]$NoInternet,                            # drop the INTERNET permission (page must be fully offline)
  [string]$OutDir = (Get-Location).Path,
  [string]$Root = "$env:LOCALAPPDATA\apk-toolchain",
  [string]$BuildTools = '35.0.0',
  [int]$Api = 35,
  [int]$MinSdk = 24
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression.FileSystem

# ---------- tools ----------
$jdk = "$Root\jdk\bin"; $bt = "$Root\sdk\build-tools\$BuildTools"; $jar = "$Root\sdk\platforms\android-$Api\android.jar"
foreach ($p in "$jdk\javac.exe", "$bt\aapt2.exe", "$bt\d8.bat", "$bt\zipalign.exe", "$bt\apksigner.bat", $jar) {
  if (-not (Test-Path $p)) { throw "Toolchain missing ($p). Run setup-toolchain.ps1 first." }
}
$env:JAVA_HOME = "$Root\jdk"; $env:Path = "$jdk;$env:Path"
function Run($exe, [string[]]$a) { & $exe @a; if ($LASTEXITCODE -ne 0) { throw "$([IO.Path]::GetFileName($exe)) failed ($LASTEXITCODE)" } }

# ---------- inputs ----------
$Source = (Resolve-Path $Source).Path
if (-not $PackageId) {
  $slug = ($AppName.ToLower() -replace '[^a-z0-9]', '')
  if (-not $slug) { $slug = 'app' + ([Math]::Abs($AppName.GetHashCode()) % 100000) }
  if ($slug -match '^[0-9]') { $slug = 'a' + $slug }
  $PackageId = "com.htmlapk.$slug"
}
if ($PackageId -notmatch '^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$') { throw "Invalid PackageId '$PackageId'" }
if ($VersionCode -le 0) { $VersionCode = [int](((Get-Date) - [datetime]'2024-01-01').TotalMinutes) }
$theme = [Drawing.ColorTranslator]::FromHtml($ThemeColor)
$lum = (0.299 * $theme.R + 0.587 * $theme.G + 0.114 * $theme.B) / 255
$lightBars = if ($lum -gt 0.6) { 'true' } else { 'false' }
if (-not $IconInk) { $IconInk = if ($lum -gt 0.6) { '#1f1d17' } else { '#ffffff' } }
$ink = [Drawing.ColorTranslator]::FromHtml($IconInk)

$work = Join-Path $env:TEMP ("htmlapk-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force "$work\res\values", "$work\assets\www", "$work\src", "$work\classes", "$work\dex" | Out-Null

# ---------- web assets ----------
if ((Get-Item $Source).PSIsContainer) {
  if (-not (Test-Path "$Source\index.html")) { throw "Folder has no index.html" }
  Copy-Item "$Source\*" "$work\assets\www" -Recurse
} else { Copy-Item $Source "$work\assets\www\index.html" }

# ---------- resources ----------
$esc = [Security.SecurityElement]::Escape($AppName) -replace "'", "\'"
[IO.File]::WriteAllText("$work\res\values\strings.xml", "<?xml version=`"1.0`" encoding=`"utf-8`"?><resources><string name=`"app_name`">$esc</string></resources>", (New-Object Text.UTF8Encoding $false))

function New-Icon([int]$s, [string]$path) {
  $bmp = New-Object Drawing.Bitmap $s, $s
  $g = [Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'; $g.InterpolationMode = 'HighQualityBicubic'
  $g.Clear([Drawing.Color]::Transparent)
  if ($IconPng) {
    $src = [Drawing.Image]::FromFile((Resolve-Path $IconPng).Path); $g.DrawImage($src, 0, 0, $s, $s); $src.Dispose()
  } else {
    $r = [int]($s * 0.22); $gp = New-Object Drawing.Drawing2D.GraphicsPath
    $gp.AddArc(0, 0, 2 * $r, 2 * $r, 180, 90); $gp.AddArc($s - 2 * $r - 1, 0, 2 * $r, 2 * $r, 270, 90)
    $gp.AddArc($s - 2 * $r - 1, $s - 2 * $r - 1, 2 * $r, 2 * $r, 0, 90); $gp.AddArc(0, $s - 2 * $r - 1, 2 * $r, 2 * $r, 90, 90); $gp.CloseFigure()
    $g.FillPath((New-Object Drawing.SolidBrush $theme), $gp)
    $brush = New-Object Drawing.SolidBrush $ink
    if ($IconShape -eq 'bolt') {
      $pts = @(@(0.58, 0.12), @(0.26, 0.56), @(0.47, 0.56), @(0.40, 0.88), @(0.74, 0.42), @(0.53, 0.42), @(0.62, 0.12)) |
        ForEach-Object { New-Object Drawing.PointF ([float]($_[0] * $s)), ([float]($_[1] * $s)) }
      $g.FillPolygon($brush, [Drawing.PointF[]]$pts)
    } else {
      $t = if ($IconText) { $IconText } else { $AppName.Substring(0, 1) }
      $font = New-Object Drawing.Font 'Segoe UI', ([float]($s * 0.46)), ([Drawing.FontStyle]::Bold), ([Drawing.GraphicsUnit]::Pixel)
      $fmt = New-Object Drawing.StringFormat; $fmt.Alignment = 'Center'; $fmt.LineAlignment = 'Center'
      $g.DrawString($t, $font, $brush, (New-Object Drawing.RectangleF 0, 0, $s, $s), $fmt)
    }
  }
  $g.Dispose(); $bmp.Save($path, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}
foreach ($d in @{ mdpi = 48; hdpi = 72; xhdpi = 96; xxhdpi = 144; xxxhdpi = 192 }.GetEnumerator()) {
  New-Item -ItemType Directory -Force "$work\res\mipmap-$($d.Key)" | Out-Null
  New-Icon $d.Value "$work\res\mipmap-$($d.Key)\ic_launcher.png"
}

# ---------- manifest ----------
$perm = if ($NoInternet) { '' } else { '<uses-permission android:name="android.permission.INTERNET"/>' }
@"
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$PackageId">
  $perm
  <application android:label="@string/app_name" android:icon="@mipmap/ic_launcher" android:allowBackup="true"
      android:supportsRtl="true" android:hardwareAccelerated="true" android:theme="@android:style/Theme.Material.Light.NoActionBar">
    <activity android:name=".MainActivity" android:exported="true"
        android:configChanges="orientation|screenSize|screenLayout|keyboardHidden|keyboard|smallestScreenSize|uiMode|density"
        android:windowSoftInputMode="adjustResize">
      <intent-filter><action android:name="android.intent.action.MAIN"/><category android:name="android.intent.category.LAUNCHER"/></intent-filter>
    </activity>
  </application>
</manifest>
"@ | ForEach-Object { [IO.File]::WriteAllText("$work\AndroidManifest.xml", $_, (New-Object Text.UTF8Encoding $false)) }

# ---------- java ----------
$pkgDir = "$work\src\" + ($PackageId -replace '\.', '\'); New-Item -ItemType Directory -Force $pkgDir | Out-Null
$argb = ('0x{0:X2}{1:X2}{2:X2}{3:X2}' -f 255, $theme.R, $theme.G, $theme.B)
@"
package $PackageId;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import android.widget.Toast;

public class MainActivity extends Activity {
  private WebView web;
  private static final int THEME = (int) ${argb}L;
  private static final boolean LIGHT_BARS = $lightBars;

  @Override protected void onCreate(Bundle b) {
    super.onCreate(b);
    getWindow().setStatusBarColor(THEME);
    getWindow().setNavigationBarColor(THEME);
    FrameLayout root = new FrameLayout(this);
    root.setBackgroundColor(THEME);
    web = new WebView(this);
    root.addView(web, new FrameLayout.LayoutParams(-1, -1));
    setContentView(root);
    if (Build.VERSION.SDK_INT >= 30) {
      root.setOnApplyWindowInsetsListener(new View.OnApplyWindowInsetsListener() {
        @Override public WindowInsets onApplyWindowInsets(View v, WindowInsets in) {
          Insets i = in.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.ime() | WindowInsets.Type.displayCutout());
          v.setPadding(i.left, i.top, i.right, i.bottom);
          return WindowInsets.CONSUMED;
        }
      });
      WindowInsetsController c = getWindow().getInsetsController();
      if (c != null && LIGHT_BARS) {
        int m = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
        c.setSystemBarsAppearance(m, m);
      }
    } else if (Build.VERSION.SDK_INT >= 23 && LIGHT_BARS) {
      root.setSystemUiVisibility(View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR);
    }
    WebSettings s = web.getSettings();
    s.setJavaScriptEnabled(true);
    s.setDomStorageEnabled(true);
    s.setDatabaseEnabled(true);
    s.setAllowFileAccess(true);
    s.setMediaPlaybackRequiresUserGesture(false);
    s.setTextZoom(100);
    web.addJavascriptInterface(new Bridge(), "AndroidApp");
    web.setWebChromeClient(new WebChromeClient());
    web.setWebViewClient(new WebViewClient() {
      @Override public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) { return external(r.getUrl()); }
      @SuppressWarnings("deprecation")
      @Override public boolean shouldOverrideUrlLoading(WebView v, String u) { return external(Uri.parse(u)); }
      @Override public void onPageFinished(WebView v, String u) {
        v.evaluateJavascript("(function(){var w=function(t){AndroidApp.copy(String(t));return Promise.resolve();};" +
          "try{if(navigator.clipboard){navigator.clipboard.writeText=w;}else{Object.defineProperty(navigator,'clipboard',{value:{writeText:w}});}}catch(e){}})();", null);
      }
    });
    if (b != null) web.restoreState(b); else web.loadUrl("file:///android_asset/www/index.html");
  }

  private boolean external(Uri u) {
    String sc = u.getScheme() == null ? "" : u.getScheme();
    if (sc.equals("file") || sc.equals("about") || sc.equals("data") || sc.equals("blob") || sc.equals("javascript")) return false;
    try { startActivity(new Intent(Intent.ACTION_VIEW, u)); } catch (Exception e) {
      Toast.makeText(this, "No app can open this link", Toast.LENGTH_SHORT).show();
    }
    return true;
  }

  public class Bridge {
    @JavascriptInterface public void copy(String t) {
      ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
      if (cm != null) cm.setPrimaryClip(ClipData.newPlainText("text", t));
    }
  }

  @Override protected void onSaveInstanceState(Bundle o) { super.onSaveInstanceState(o); web.saveState(o); }
  @Override public void onBackPressed() { if (web.canGoBack()) web.goBack(); else super.onBackPressed(); }
}
"@ | ForEach-Object { [IO.File]::WriteAllText("$pkgDir\MainActivity.java", $_, (New-Object Text.UTF8Encoding $false)) }

# ---------- build ----------
Push-Location $work
try {
  Run "$bt\aapt2.exe" @('compile', '--dir', 'res', '-o', 'res.zip')
  Run "$bt\aapt2.exe" @('link', '-o', 'unsigned.apk', '-I', $jar, '--manifest', 'AndroidManifest.xml', '-R', 'res.zip',
    '--min-sdk-version', "$MinSdk", '--target-sdk-version', "$Api", '--version-code', "$VersionCode", '--version-name', $VersionName, '--auto-add-overlay')
  $java = Get-ChildItem -Recurse src -Filter *.java | ForEach-Object FullName
  Run "$jdk\javac.exe" (@('-encoding', 'UTF-8', '-source', '1.8', '-target', '1.8', '-Xlint:-options', '-bootclasspath', $jar, '-d', 'classes') + $java)
  $cls = Get-ChildItem -Recurse classes -Filter *.class | ForEach-Object FullName
  Run "$bt\d8.bat" (@('--release', '--min-api', "$MinSdk", '--lib', $jar, '--output', 'dex') + $cls)
  $z = [IO.Compression.ZipFile]::Open("$work\unsigned.apk", 'Update')
  [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, "$work\dex\classes.dex", 'classes.dex')
  # add web assets ourselves: aapt2 -A on Windows writes backslashes into entry names, which Android can't open
  foreach ($a in Get-ChildItem -Recurse -File "$work\assets") {
    $name = 'assets/' + $a.FullName.Substring("$work\assets\".Length).Replace('\', '/')
    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $a.FullName, $name)
  }
  $z.Dispose()
  Run "$bt\zipalign.exe" @('-p', '-f', '4', 'unsigned.apk', 'aligned.apk')

  # one persistent signing key per machine: updates only install over an app signed with the same key
  $keys = "$Root\keys"; $ks = "$keys\release.jks"; $pf = "$keys\password.txt"
  if (-not (Test-Path $ks)) {
    New-Item -ItemType Directory -Force $keys | Out-Null
    $pw = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 24 | ForEach-Object { [char]$_ })
    Set-Content $pf $pw -NoNewline
    Run "$jdk\keytool.exe" @('-genkeypair', '-keystore', $ks, '-storepass', $pw, '-keypass', $pw, '-alias', 'app', '-keyalg', 'RSA',
      '-keysize', '2048', '-validity', '10000', '-dname', 'CN=HTML APK, O=Personal, C=PS')
  }
  $pw = (Get-Content $pf -Raw).Trim()
  New-Item -ItemType Directory -Force $OutDir | Out-Null
  $safe = ($AppName -replace '[\\/:*?"<>|]', '').Trim(); if (-not $safe) { $safe = 'app' }
  $out = Join-Path $OutDir "$safe-$VersionName.apk"
  # .bat tools mangle non-ASCII paths (e.g. Arabic app names): sign under an ASCII name, then move
  Run "$bt\apksigner.bat" @('sign', '--ks', $ks, '--ks-pass', "pass:$pw", '--ks-key-alias', 'app', '--out', "$work\signed.apk", 'aligned.apk')
  Run "$bt\apksigner.bat" @('verify', "$work\signed.apk")
  Move-Item -Force "$work\signed.apk" $out
} finally { Pop-Location }
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
$kb = [math]::Round((Get-Item $out).Length / 1KB)
Write-Host "APK: $out ($kb KB)  package=$PackageId  version=$VersionName ($VersionCode)"
