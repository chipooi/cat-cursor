# Builds dist\CatCursor-windows-x64.zip. Needs Swift and the Visual Studio C++ tools.
param([string]$Out = "dist")
$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot)
function Run { & $args[0] $args[1..($args.Count - 1)]; if ($LASTEXITCODE -ne 0) { throw "$($args[0]) failed with $LASTEXITCODE" } }

$build = Join-Path (Get-Location) "build\windows"
New-Item -ItemType Directory -Force $build, $Out | Out-Null

# icon, version and manifest
$sdk = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.*\x64\rc.exe" | Sort-Object FullName | Select-Object -Last 1
$root = (Get-Location).Path.Replace("\", "\\")
@"
#pragma code_page(65001)
1 ICON "$root\\design\\icon.ico"
1 24 "$root\\Sources\\WinHost\\App.manifest"
1 VERSIONINFO
FILEVERSION 0,1,0,0
PRODUCTVERSION 0,1,0,0
BEGIN
  BLOCK "StringFileInfo" BEGIN BLOCK "080404b0" BEGIN
    VALUE "FileDescription", "猫咪光标"
    VALUE "ProductName", "CatCursor"
    VALUE "FileVersion", "0.1.0"
    VALUE "ProductVersion", "0.1.0"
    VALUE "OriginalFilename", "CatCursor.exe"
  END END
  BLOCK "VarFileInfo" BEGIN VALUE "Translation", 0x804, 1200 END
END
"@ | Set-Content -Encoding utf8 "$build\app.rc"
Run $sdk.FullName /nologo /fo "$build\app.res" "$build\app.rc"

Run swift build -c release --static-swift-stdlib -Xlinker "$build\app.res" -Xlinker /MANIFEST:NO -Xlinker /SUBSYSTEM:WINDOWS -Xlinker /ENTRY:mainCRTStartup -Xlinker "/MAP:$build\app.map"
$bin = (swift build -c release --static-swift-stdlib --show-bin-path).Trim()

$app = "$build\CatCursor"
if (Test-Path $app) { Remove-Item -Recurse $app }
New-Item -ItemType Directory $app | Out-Null
Copy-Item "$bin\CatCursor.exe" $app
# compiled once here, so that the program starts at once
$env:CATCURSOR_LOG = "$build\shaders.log"
$p = Start-Process "$app\CatCursor.exe" -ArgumentList "--shaders", "`"$app\shaders.bin`"" -Wait -PassThru
Get-Content $env:CATCURSOR_LOG -ErrorAction SilentlyContinue
Remove-Item Env:\CATCURSOR_LOG
if ($p.ExitCode -ne 0) { throw "shaders failed" }

# whatever of the Swift and Visual C++ runtimes is still needed goes next to the program
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath
$dumpbin = Get-ChildItem "$vs\VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe" | Select-Object -Last 1
$crt = Get-ChildItem "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory | Select-Object -Last 1
$places = @($crt.FullName) + ($env:Path -split ";" | Where-Object { $_ -like "*Swift*" })
$todo = [System.Collections.Queue]@("$app\CatCursor.exe"); $seen = @{}
while ($todo.Count) {
    foreach ($line in & $dumpbin.FullName /nologo /dependents $todo.Dequeue()) {
        $name = $line.Trim()
        if ($name -notmatch "^\S+\.dll$" -or $seen[$name]) { continue }
        $seen[$name] = $true
        $from = $places | ForEach-Object { Join-Path $_ $name } | Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($from) { Copy-Item $from $app; $todo.Enqueue($from); "with $name" }
    }
}
"needs of Windows: " + (($seen.Keys | Where-Object { -not (Test-Path "$app\$_") } | Sort-Object) -join " ")
Copy-Item "scripts\windows-readme.txt" "$app\使用说明.txt"
$zip = Join-Path $Out "CatCursor-windows-x64.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $app -DestinationPath $zip
Get-ChildItem $app, $zip | Format-Table Name, Length
