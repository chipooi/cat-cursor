# Tries the packaged program on a real Windows desk. `tools` compares numbers and pictures, `desk` moves the
# pointer about, clicks, takes pictures of the screen and checks that the arrow always comes back.
param([ValidateSet("tools", "desk")][string]$Part = "desk")
$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot)
$exe = (Resolve-Path "build\windows\CatCursor\CatCursor.exe").Path
$out = New-Item -ItemType Directory -Force "test"
$env:CATCURSOR_LOG = "$($out.FullName)\$Part.log"
$problems = @()
function Check([string]$what, [bool]$fine) { if ($fine) { "ok       $what" } else { "PROBLEM  $what"; $script:problems += $what } }

if ($Part -eq "tools") {
    function Tool { $p = Start-Process $exe -ArgumentList $args -Wait -PassThru -RedirectStandardError "build\stderr.txt"; Get-Content "build\stderr.txt" | Select-Object -First 30; Check "$args" ($p.ExitCode -eq 0) }
    Copy-Item "build\windows\app.map" $out
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Tool --trace "$out\trace.txt"
    Tool --faces "$out"
    Tool --bench "$out\bench.txt"; Get-Content "$out\bench.txt" -ErrorAction SilentlyContinue
    foreach ($look in "tiantian", "black", "calico") { New-Item -ItemType Directory -Force "$out\$look" | Out-Null; Tool --actions "$out\$look" $look }
    "tools took $($watch.Elapsed.TotalSeconds) s"
} else {
    Add-Type -AssemblyName System.Drawing, System.Windows.Forms
    Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices;
public static class Desk {
    [StructLayout(LayoutKind.Sequential)] public struct Info { public int size, flags; public IntPtr cursor; public int x, y; }
    [DllImport("user32.dll")] static extern bool GetCursorInfo(ref Info i);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern IntPtr LoadCursor(IntPtr a, IntPtr b);
    [DllImport("user32.dll")] static extern bool DrawIconEx(IntPtr dc, int x, int y, IntPtr icon, int w, int h, int step, IntPtr brush, int flags);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int x, int y, int data, IntPtr extra);
    /// Goes there as a mouse would, not by decree.
    public static void SetCursorPos(int x, int y) { mouse_event(0x8001, (int)(((long)x * 65536 + 32768) / GetSystemMetrics(0)), (int)(((long)y * 65536 + 32768) / GetSystemMetrics(1)), 0, IntPtr.Zero); }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string c, string t);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr w, uint m, IntPtr a, IntPtr b);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
    [StructLayout(LayoutKind.Sequential)] struct Keys { public int size, flags, top, time, speed, r1, r2; }
    [DllImport("user32.dll")] static extern bool SystemParametersInfo(uint what, int n, ref Keys k, uint how);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int n);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr w);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr w, IntPtr dc);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr to, int x, int y, int w, int h, IntPtr from, int fx, int fy, uint how);
    /// A computer without a mouse shows no pointer, unless the keyboard is set to move it.
    public static void Start() { SetProcessDPIAware(); var k = new Keys(); k.size = Marshal.SizeOf(k); k.flags = 1 | 2 | 0x80; k.time = 3000; k.top = 40; SystemParametersInfo(0x37, k.size, ref k, 0); }
    public static string Cursor() { var i = new Info(); i.size = Marshal.SizeOf(i); bool ok = GetCursorInfo(ref i);
        return ok + " flags " + i.flags + " handle " + i.cursor + " arrow " + LoadCursor(IntPtr.Zero, (IntPtr)32512) + " at " + i.x + "," + i.y; }
    /// How many dots of the arrow's picture can be seen.
    public static int ArrowDots() {
        using (var b = new Bitmap(64, 64, PixelFormat.Format32bppRgb)) {
            using (var g = Graphics.FromImage(b)) { g.Clear(Color.Magenta); IntPtr dc = g.GetHdc(); DrawIconEx(dc, 0, 0, LoadCursor(IntPtr.Zero, (IntPtr)32512), 0, 0, 0, IntPtr.Zero, 3); g.ReleaseHdc(dc); }
            int n = 0; for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) if ((b.GetPixel(x, y).ToArgb() & 0xffffff) != 0xff00ff) n++;
            return n; } }
    public static void Shot(string file, int x, int y, int w, int h) {
        using (var b = new Bitmap(w, h)) { using (var g = Graphics.FromImage(b)) { IntPtr to = g.GetHdc(), from = GetDC(IntPtr.Zero); BitBlt(to, 0, 0, w, h, from, x, y, 0x40CC0020); ReleaseDC(IntPtr.Zero, from); g.ReleaseHdc(to); } b.Save(file, ImageFormat.Png); } }
    /// A hand: small relative steps, as a mouse sends them.
    public static void Move(int dx, int dy, int ms) {
        var w = System.Diagnostics.Stopwatch.StartNew(); double done = 0; var i = new Info(); i.size = Marshal.SizeOf(i); GetCursorInfo(ref i);
        while (done < 1) { done = Math.Min(1, w.Elapsed.TotalMilliseconds / ms); double k = done * done * (3 - 2 * done);
            SetCursorPos(i.x + (int)Math.Round(dx * k), i.y + (int)Math.Round(dy * k)); System.Threading.Thread.Sleep(6); } }
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, IntPtr extra);
    public static void Key(int key) { keybd_event((byte)key, 0, 0, IntPtr.Zero); keybd_event((byte)key, 0, 2, IntPtr.Zero); }
    [StructLayout(LayoutKind.Sequential)] struct Spot { public int x, y; }
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Spot p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr w, uint how);
    [DllImport("user32.dll")] static extern bool GetWindowBand(IntPtr w, out uint band);
    public static uint Layer() { var i = new Info(); i.size = Marshal.SizeOf(i); GetCursorInfo(ref i); var p = new Spot(); p.x = i.x; p.y = i.y; uint b; GetWindowBand(GetAncestor(WindowFromPoint(p), 2), out b); return b; }
    public static bool CatVisible() { var w = FindWindow("CatCursor.pane", null); return w != IntPtr.Zero && IsWindowVisible(w); }
    public static void OpenMenu() { PostMessage(FindWindow("CatCursor.desk", null), 0x8001, IntPtr.Zero, (IntPtr)0x205); }
    public static void CloseMenu() { PostMessage(FindWindow("CatCursor.desk", null), 0x1F, IntPtr.Zero, IntPtr.Zero); }
    public static void Command(int key) { PostMessage(FindWindow("CatCursor.desk", null), 0x312, (IntPtr)1, IntPtr.Zero); }
}
"@
    [Desk]::Start()
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    "screen $area, session $((Get-Process -Id $PID).SessionId), $([Desk]::Cursor())"
    # a page to walk on: white, with a text box and a button-like patch in another shape
    @'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$f = New-Object Windows.Forms.Form -Property @{ Text='page'; StartPosition='Manual'; Location='0,0'; Size='1000,700'; BackColor='White'; TopMost=$true }
$t = New-Object Windows.Forms.TextBox -Property @{ Multiline=$true; Location='600,60'; Size='330,220'; Text='text' }
$b = New-Object Windows.Forms.Label -Property @{ Location='600,320'; Size='330,200'; BackColor='LightGray'; Text='busy'; Cursor=[Windows.Forms.Cursors]::AppStarting }
$f.Controls.AddRange(@($t, $b)); [Windows.Forms.Application]::Run($f)
'@ | Set-Content "build\page.ps1"
    $page = Start-Process powershell -PassThru -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "build\page.ps1"
    Start-Sleep 5
    $n = 0
    function Shot([string]$name) { $script:n++; [Desk]::Shot("$out\$('{0:d2}' -f $script:n)-$name.png", 0, 0, $area.Width, $area.Height) }
    [Desk]::SetCursorPos(150, 250); [Desk]::Move(5, 5, 100)
    "before: $([Desk]::Cursor()), the arrow has $([Desk]::ArrowDots()) dots"
    Shot "before"

    $cat = Start-Process $exe -PassThru
    Start-Sleep 3
    [Desk]::Move(10, 0, 200); Start-Sleep -Milliseconds 700
    "running: $([Desk]::Cursor()), the arrow has $([Desk]::ArrowDots()) dots"
    Check "program runs" (-not $cat.HasExited)
    Check "cat is on the screen" ([Desk]::CatVisible())
    Check "arrow is put away" ([Desk]::ArrowDots() -eq 0)
    Shot "resting"
    [Desk]::Move(260, 60, 300); Shot "running"; Start-Sleep -Milliseconds 900; Shot "arrived"
    [Desk]::mouse_event(2, 0, 0, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 130; Shot "click"; [Desk]::mouse_event(4, 0, 0, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 700
    for ($i = 0; $i -lt 6; $i++) { [Desk]::mouse_event(0x800, 0, 0, -120, [IntPtr]::Zero); Start-Sleep -Milliseconds 60 }; Shot "wheel"; Start-Sleep -Milliseconds 900
    [Desk]::mouse_event(2, 0, 0, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 200; [Desk]::Move(-90, 40, 500); Shot "drag"; [Desk]::mouse_event(4, 0, 0, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 700
    [Desk]::SetCursorPos(700, 160); [Desk]::Move(6, 4, 200); Start-Sleep -Milliseconds 400
    "over text: $([Desk]::Cursor())"; Check "cat makes way for the text pointer" (-not [Desk]::CatVisible()); Shot "text"
    [Desk]::SetCursorPos(740, 440); [Desk]::Move(6, 4, 200); Start-Sleep -Milliseconds 900
    "over busy: $([Desk]::Cursor())"; Check "cat stays with the arrow with a ring" ([Desk]::CatVisible()); Shot "busy"
    [Desk]::SetCursorPos(250, 330); [Desk]::Move(6, 4, 200); Start-Sleep -Milliseconds 600
    Check "cat is back over the page" ([Desk]::CatVisible())
    [Desk]::OpenMenu(); Start-Sleep -Milliseconds 900; Shot "menu"
    [Desk]::CloseMenu(); Start-Sleep -Milliseconds 500

    # the start menu lies above everything, so there the arrow has to take over
    [Desk]::Key(0x5B); Start-Sleep 3; [Desk]::SetCursorPos([int]($area.Width / 2), [int]($area.Height * 0.6)); [Desk]::Move(8, 4, 200); Start-Sleep -Milliseconds 700
    "over the start menu: $([Desk]::Cursor()), the arrow has $([Desk]::ArrowDots()) dots, layer $([Desk]::Layer())"; Shot "start"
    if ([Desk]::Layer() -gt 1) { Check "cat makes way for the start menu" (-not [Desk]::CatVisible()); Check "arrow is back over the start menu" ([Desk]::ArrowDots() -gt 0) }
    [Desk]::Key(0x1B); Start-Sleep 1; [Desk]::SetCursorPos(250, 330); [Desk]::Move(6, 4, 200); Start-Sleep -Milliseconds 700
    Check "cat is back after the start menu" (([Desk]::CatVisible()) -and ([Desk]::ArrowDots() -eq 0))

    # the cost of moving and of resting
    $cat.Refresh(); $cpu = $cat.TotalProcessorTime.TotalMilliseconds; $w = [Diagnostics.Stopwatch]::StartNew()
    for ($i = 0; $i -lt 5; $i++) { [Desk]::Move(200, 0, 500); [Desk]::Move(-200, 0, 500) }
    $cat.Refresh(); "moving: {0:n1} % of one core, {1:n0} MB" -f (($cat.TotalProcessorTime.TotalMilliseconds - $cpu) / $w.Elapsed.TotalMilliseconds * 100), ($cat.PrivateMemorySize64 / 1MB)
    Start-Sleep 6; Shot "sitting"
    $cat.Refresh(); $cpu = $cat.TotalProcessorTime.TotalMilliseconds; $w.Restart(); Start-Sleep 8
    $cat.Refresh(); "sitting: {0:n1} % of one core" -f (($cat.TotalProcessorTime.TotalMilliseconds - $cpu) / $w.Elapsed.TotalMilliseconds * 100)

    [Desk]::Command(1); Start-Sleep -Milliseconds 800
    Check "paused: cat is gone" (-not [Desk]::CatVisible()); Check "paused: arrow is back" ([Desk]::ArrowDots() -gt 0); Shot "paused"
    [Desk]::Command(1); Start-Sleep -Milliseconds 800; [Desk]::Move(10, 0, 200); Start-Sleep -Milliseconds 600
    Check "going on: cat is back" ([Desk]::CatVisible()); Check "going on: arrow is away" ([Desk]::ArrowDots() -eq 0)
    Check "a second copy leaves" ((Start-Process $exe -PassThru).WaitForExit(4000))

    # killed without warning, the pointer has to come back all the same
    Stop-Process -Id $cat.Id -Force; Start-Sleep 2
    Check "killed: arrow is back" ([Desk]::ArrowDots() -gt 0); Shot "killed"
    Check "killed: nothing is left running" (-not (Get-Process CatCursor -ErrorAction SilentlyContinue))
    Stop-Process -Id $page.Id -Force
}
Get-Content $env:CATCURSOR_LOG -ErrorAction SilentlyContinue | Select-Object -Last 80
if ($problems) { throw "$($problems.Count) problems: $($problems -join '; ')" }
