// The desk: pointer, buttons, wheel, volume, tray, settings and the turn of the program.
#include "Common.h"
#include <shellapi.h>
#include <dwmapi.h>
#include <wtsapi32.h>
#include <mmdeviceapi.h>
#include <endpointvolume.h>
#include <algorithm>
#include <atomic>
#include <cstdio>
#include <vector>

HWND desk, pane;
static std::string error;
static HostTick onTick;
static HostFillMenu onMenu;
static HostCommand onCommand;
static bool quitting, locked;
static uint32_t pressed;
static float wheel;
static std::atomic<int> volumeChanges{0};
static int volumeSeen;
static UINT taskbarCreated;
static NOTIFYICONDATAW tray;
static bool inTray;
enum { TrayMessage = WM_APP + 1, WakeMessage, SpeakerMessage };

bool fail(const char *what, HRESULT hr) {
    char text[256];
    snprintf(text, sizeof text, "%s (0x%08lx)", what, static_cast<unsigned long>(hr));
    error = text;
    host_log(text);
    return false;
}
const char *host_error(void) { return error.c_str(); }

double host_now(void) {
    static LARGE_INTEGER rate;
    if (!rate.QuadPart) QueryPerformanceFrequency(&rate);
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return static_cast<double>(t.QuadPart) / static_cast<double>(rate.QuadPart);
}

// ---- log ----

static const std::wstring &logFile() {
    static const std::wstring name = [] {
        wchar_t path[MAX_PATH] = L"";
        DWORD n = GetEnvironmentVariableW(L"CATCURSOR_LOG", path, MAX_PATH);
        return n > 0 && n < MAX_PATH ? std::wstring(path) : std::wstring();
    }();
    return name;
}
static int write(const wchar_t *file, const char *text, DWORD how) {
    HANDLE f = CreateFileW(file, how == OPEN_ALWAYS ? FILE_APPEND_DATA : GENERIC_WRITE, FILE_SHARE_READ, nullptr, how, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return 1;
    DWORD size = static_cast<DWORD>(strlen(text)), done = 0;
    BOOL ok = WriteFile(f, text, size, &done, nullptr);
    CloseHandle(f);
    return ok && done == size ? 0 : 1;
}
int host_logging(void) { return logFile().empty() ? 0 : 1; }
void host_log(const char *text) {
    if (logFile().empty()) return;
    char line[1200];
    snprintf(line, sizeof line, "%.3f %s\r\n", host_now(), text);
    write(logFile().c_str(), line, OPEN_ALWAYS);
}
int host_write(const uint16_t *file, const char *text) { return write(wide(file), text, CREATE_ALWAYS); }
void host_alert(const uint16_t *title, const uint16_t *text) { MessageBoxW(nullptr, wide(text), wide(title), MB_OK | MB_ICONERROR | MB_SETFOREGROUND); }

// ---- the arrow ----
// Windows keeps one picture per pointer shape. While the cat is out, the pictures of the arrow and of the arrow
// with a ring are empty ones; all other shapes stay as they are and show up by themselves.

static HCURSOR arrow, busy;
static bool hidden;

static HCURSOR emptyCursor() {
    int w = GetSystemMetrics(SM_CXCURSOR), h = GetSystemMetrics(SM_CYCURSOR), row = (w + 15) / 16 * 2;
    std::vector<BYTE> keep(static_cast<size_t>(row * h), 0xFF), flip(static_cast<size_t>(row * h), 0);
    return CreateCursor(GetModuleHandleW(nullptr), 0, 0, w, h, keep.data(), flip.data());
}
static void findCursors() {
    arrow = LoadCursorW(nullptr, IDC_ARROW);
    busy = LoadCursorW(nullptr, IDC_APPSTARTING);
}
static void resetCursors() { SystemParametersInfoW(SPI_SETCURSORS, 0, nullptr, 0); }

void host_arrow(int visible) {
    if ((visible != 0) != hidden) return;
    if (visible) resetCursors();
    else {
        SetSystemCursor(emptyCursor(), 32512);      // OCR_NORMAL
        SetSystemCursor(emptyCursor(), 32650);      // OCR_APPSTARTING
    }
    hidden = !visible;
    findCursors();
    host_log(visible ? "arrow back" : "arrow away");
}
/// Gives the arrow back and notes where it happened, as distances from the start of the program.
static LONG WINAPI crashed(EXCEPTION_POINTERS *e) {
    if (hidden) resetCursors();
    char line[900];
    int n = snprintf(line, sizeof line, "crash 0x%08lx at", static_cast<unsigned long>(e->ExceptionRecord->ExceptionCode));
    CONTEXT c = *e->ContextRecord;
    const DWORD64 start = reinterpret_cast<DWORD64>(GetModuleHandleW(nullptr));
    for (int i = 0; i < 40 && c.Rip && n < 860; i++) {
        n += snprintf(line + n, sizeof line - static_cast<size_t>(n), " %llx", static_cast<unsigned long long>(c.Rip - start));
        DWORD64 base = 0, frame = 0;
        void *data = nullptr;
        PRUNTIME_FUNCTION f = RtlLookupFunctionEntry(c.Rip, &base, nullptr);
        if (f) RtlVirtualUnwind(UNW_FLAG_NHANDLER, base, c.Rip, f, &c, &data, &frame, nullptr);
        else { c.Rip = *reinterpret_cast<DWORD64 *>(c.Rsp); c.Rsp += 8; }
    }
    host_log(line);
    return EXCEPTION_CONTINUE_SEARCH;
}
void host_watch_crashes(void) { SetUnhandledExceptionFilter(crashed); }

void host_guard(uint32_t process) {
    HANDLE h = OpenProcess(SYNCHRONIZE, FALSE, process);
    if (h) { WaitForSingleObject(h, INFINITE); CloseHandle(h); }
    resetCursors();
}
void host_spawn_guard(void) {
    wchar_t self[MAX_PATH];
    DWORD n = GetModuleFileNameW(nullptr, self, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return;
    std::wstring line = L"\"" + std::wstring(self) + L"\" --guard " + std::to_wstring(GetCurrentProcessId());
    STARTUPINFOW si = {};
    si.cb = sizeof si;
    PROCESS_INFORMATION pi = {};
    if (CreateProcessW(self, line.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    }
}

/// Start menu, search and the like live in layers above every ordinary window, ours included.
static bool isAbove(POINT p) {
    typedef BOOL(WINAPI *Band)(HWND, DWORD *);
    static const Band band = reinterpret_cast<Band>(reinterpret_cast<void *>(GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetWindowBand")));
    if (!band) return false;
    HWND w = WindowFromPoint(p);
    if (!w) return false;
    w = GetAncestor(w, GA_ROOT);
    DWORD layer = 0;
    return w && band(w, &layer) && layer > 1;
}

// ---- what the desk looks like ----

typedef HRESULT(WINAPI *DpiForMonitor)(HMONITOR, int, UINT *, UINT *);
static float scaleOf(HMONITOR m) {
    static const DpiForMonitor get = [] {
        HMODULE lib = LoadLibraryExW(L"shcore.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return lib ? reinterpret_cast<DpiForMonitor>(reinterpret_cast<void *>(GetProcAddress(lib, "GetDpiForMonitor"))) : nullptr;
    }();
    UINT x = 96, y = 96;
    if (!get || FAILED(get(m, 0, &x, &y)) || x == 0) return 1;
    return static_cast<float>(x) / 96.0f;
}

void host_desk(HostDesk *d) {
    static POINT last;
    d->now = host_now();
    CURSORINFO c = {};
    c.cbSize = sizeof c;
    if (!GetCursorInfo(&c)) {
        d->cursor = HostCursorCovered;
        c.ptScreenPos = last;
    } else if (!(c.flags & CURSOR_SHOWING) || (c.flags & CURSOR_SUPPRESSED)) d->cursor = HostCursorOther;
    else if (c.hCursor == arrow || c.hCursor == busy) d->cursor = isAbove(c.ptScreenPos) ? HostCursorCovered : c.hCursor == arrow ? HostCursorArrow : HostCursorBusy;
    else d->cursor = HostCursorOther;
    last = c.ptScreenPos;
    d->x = last.x;
    d->y = last.y;

    bool swapped = GetSystemMetrics(SM_SWAPBUTTON) != 0;
    auto down = [](int key) { return (GetAsyncKeyState(key) & 0x8000) != 0; };
    d->buttons = (down(swapped ? VK_RBUTTON : VK_LBUTTON) ? 1u : 0u) | (down(swapped ? VK_LBUTTON : VK_RBUTTON) ? 2u : 0u) | (down(VK_MBUTTON) ? 4u : 0u);
    d->pressed = pressed;
    d->wheel = wheel;
    pressed = 0;
    wheel = 0;
    int v = volumeChanges.load();
    d->volume = v != volumeSeen;
    volumeSeen = v;
    d->away = locked;

    static HMONITOR home;
    static float scale = 1;
    static RECT area;
    static double checked;
    HMONITOR m = MonitorFromPoint(last, MONITOR_DEFAULTTONEAREST);
    if (m != home || d->now - checked > 0.5) {
        MONITORINFO mi = {};
        mi.cbSize = sizeof mi;
        if (GetMonitorInfoW(m, &mi)) area = mi.rcMonitor;
        home = m;
        scale = scaleOf(m);
        checked = d->now;
    }
    d->left = area.left;
    d->top = area.top;
    d->right = area.right;
    d->bottom = area.bottom;
    d->scale = scale;
}

static void takeRaw(HRAWINPUT h) {
    RAWINPUT r;
    UINT size = sizeof r;
    if (GetRawInputData(h, RID_INPUT, &r, &size, sizeof(RAWINPUTHEADER)) == static_cast<UINT>(-1) || r.header.dwType != RIM_TYPEMOUSE) return;
    USHORT f = r.data.mouse.usButtonFlags;
    bool swapped = GetSystemMetrics(SM_SWAPBUTTON) != 0;
    if (f & RI_MOUSE_LEFT_BUTTON_DOWN) pressed |= swapped ? 2 : 1;
    if (f & RI_MOUSE_RIGHT_BUTTON_DOWN) pressed |= swapped ? 1 : 2;
    if (f & (RI_MOUSE_MIDDLE_BUTTON_DOWN | RI_MOUSE_BUTTON_4_DOWN | RI_MOUSE_BUTTON_5_DOWN)) pressed |= 4;
    if (f & RI_MOUSE_WHEEL) wheel += static_cast<float>(static_cast<SHORT>(r.data.mouse.usButtonData)) / WHEEL_DELTA;
}
void host_listen(int on) {
    static int now = -1;
    if (on == now) return;
    now = on;
    RAWINPUTDEVICE d = {1, 2, static_cast<DWORD>(on ? RIDEV_INPUTSINK : RIDEV_REMOVE), on ? desk : nullptr};
    if (!RegisterRawInputDevices(&d, 1, sizeof d)) host_log("no raw input");
    pressed = 0;
    wheel = 0;
}

// ---- volume ----

struct Ear final : IAudioEndpointVolumeCallback, IMMNotificationClient {
    ULONG STDMETHODCALLTYPE AddRef() override { return 2; }          // lives as long as the program
    ULONG STDMETHODCALLTYPE Release() override { return 1; }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (id == __uuidof(IUnknown) || id == __uuidof(IAudioEndpointVolumeCallback)) *out = static_cast<IAudioEndpointVolumeCallback *>(this);
        else if (id == __uuidof(IMMNotificationClient)) *out = static_cast<IMMNotificationClient *>(this);
        else { *out = nullptr; return E_NOINTERFACE; }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE OnNotify(PAUDIO_VOLUME_NOTIFICATION_DATA) override {
        volumeChanges++;
        PostMessageW(desk, WakeMessage, 0, 0);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow flow, ERole role, LPCWSTR) override {
        if (flow == eRender && role == eConsole) PostMessageW(desk, SpeakerMessage, 0, 0);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR, DWORD) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR, const PROPERTYKEY) override { return S_OK; }
};
static Ear ear;
static IMMDeviceEnumerator *speakers;
static IAudioEndpointVolume *speaker;

static void listenToVolume() {
    if (!speakers) {
        if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator), reinterpret_cast<void **>(&speakers)))) return;
        speakers->RegisterEndpointNotificationCallback(&ear);
    }
    if (speaker) {
        speaker->UnregisterControlChangeNotify(&ear);
        speaker->Release();
        speaker = nullptr;
    }
    Com<IMMDevice> device;
    if (FAILED(speakers->GetDefaultAudioEndpoint(eRender, eConsole, device.fill()))) return;
    if (FAILED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, reinterpret_cast<void **>(&speaker)))) return;
    speaker->RegisterControlChangeNotify(&ear);
}

// ---- tray ----

int host_tray_side(void) { return std::max(16, GetSystemMetrics(SM_CXSMICON)); }
void host_tray(const uint8_t *rgba, int side, const uint16_t *tip) {
    BITMAPV5HEADER h = {};
    h.bV5Size = sizeof h;
    h.bV5Width = side;
    h.bV5Height = -side;
    h.bV5Planes = 1;
    h.bV5BitCount = 32;
    h.bV5Compression = BI_BITFIELDS;
    h.bV5RedMask = 0x00FF0000;
    h.bV5GreenMask = 0x0000FF00;
    h.bV5BlueMask = 0x000000FF;
    h.bV5AlphaMask = 0xFF000000;
    void *bits = nullptr;
    HDC dc = GetDC(nullptr);
    HBITMAP colour = CreateDIBSection(dc, reinterpret_cast<BITMAPINFO *>(&h), DIB_RGB_COLORS, &bits, nullptr, 0);
    ReleaseDC(nullptr, dc);
    if (!colour) return;
    uint8_t *to = static_cast<uint8_t *>(bits);
    for (int i = 0; i < side * side; i++) {      // an icon wants its colours not yet multiplied by the opacity
        int a = rgba[i * 4 + 3];
        for (int k = 0; k < 3; k++) to[i * 4 + 2 - k] = static_cast<uint8_t>(a ? std::min(255, rgba[i * 4 + k] * 255 / a) : 0);
        to[i * 4 + 3] = static_cast<uint8_t>(a);
    }
    HBITMAP mask = CreateBitmap(side, side, 1, 1, nullptr);
    ICONINFO info = {TRUE, 0, 0, mask, colour};
    HICON icon = CreateIconIndirect(&info), old = tray.hIcon;
    DeleteObject(mask);
    DeleteObject(colour);
    if (!icon) return;
    tray.cbSize = sizeof tray;
    tray.hWnd = desk;
    tray.uID = 1;
    tray.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    tray.uCallbackMessage = TrayMessage;
    tray.hIcon = icon;
    lstrcpynW(tray.szTip, wide(tip), ARRAYSIZE(tray.szTip));
    if (!(inTray && Shell_NotifyIconW(NIM_MODIFY, &tray))) inTray = Shell_NotifyIconW(NIM_ADD, &tray) != 0;
    if (!inTray) host_log("no tray yet");
    if (old) DestroyIcon(old);
}
void host_menu_item(void *menu, const uint16_t *title, int id, int checked) {
    AppendMenuW(static_cast<HMENU>(menu), MF_STRING | (checked ? MF_CHECKED : 0u), static_cast<UINT_PTR>(id), wide(title));
}
void *host_menu_sub(void *menu, const uint16_t *title) {
    HMENU sub = CreatePopupMenu();
    AppendMenuW(static_cast<HMENU>(menu), MF_STRING | MF_POPUP, reinterpret_cast<UINT_PTR>(sub), wide(title));
    return sub;
}
void host_menu_line(void *menu) { AppendMenuW(static_cast<HMENU>(menu), MF_SEPARATOR, 0, nullptr); }

static void openMenu() {
    static bool open;
    if (open || !onMenu) return;
    open = true;
    HMENU menu = CreatePopupMenu();
    onMenu(menu);
    POINT p;
    GetCursorPos(&p);
    SetForegroundWindow(desk);          // otherwise the menu would not close on a click elsewhere
    SetTimer(desk, 1, 15, nullptr);     // the menu has a loop of its own; keep the cat going
    int id = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, p.x, p.y, 0, desk, nullptr);
    KillTimer(desk, 1);
    PostMessageW(desk, WM_NULL, 0, 0);
    DestroyMenu(menu);
    open = false;
    if (id) onCommand(id);
}

// ---- windows ----

static LRESULT CALLBACK deskProc(HWND w, UINT m, WPARAM a, LPARAM b) {
    if (m == taskbarCreated && m != 0) {
        if (tray.hIcon) inTray = Shell_NotifyIconW(NIM_ADD, &tray) != 0;
        return 0;
    }
    switch (m) {
    case WM_INPUT: takeRaw(reinterpret_cast<HRAWINPUT>(b)); break;       // DefWindowProc cleans up
    case WM_TIMER: if (onTick) onTick(); return 0;
    case WM_HOTKEY: onCommand(1); return 0;
    case TrayMessage: if (b == WM_RBUTTONUP || b == WM_LBUTTONUP) openMenu(); return 0;
    case SpeakerMessage: listenToVolume(); return 0;
    case WM_WTSSESSION_CHANGE:
        if (a == WTS_SESSION_LOCK || a == WTS_CONSOLE_DISCONNECT || a == WTS_REMOTE_DISCONNECT) { locked = true; host_arrow(1); }
        else if (a == WTS_SESSION_UNLOCK || a == WTS_CONSOLE_CONNECT || a == WTS_REMOTE_CONNECT) locked = false;
        return 0;
    case WM_QUERYENDSESSION: return TRUE;
    case WM_ENDSESSION: if (a) host_arrow(1); return 0;
    case WM_CLOSE: host_quit(); return 0;
    }
    return DefWindowProcW(w, m, a, b);
}
static LRESULT CALLBACK paneProc(HWND w, UINT m, WPARAM a, LPARAM b) {
    switch (m) {
    case WM_NCHITTEST: return HTTRANSPARENT;
    case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
    case WM_DPICHANGED: return 0;
    }
    return DefWindowProcW(w, m, a, b);
}

int host_already_running(void) {
    HANDLE h = CreateMutexW(nullptr, FALSE, L"Local\\CatCursor.one");
    return h && GetLastError() == ERROR_ALREADY_EXISTS;       // the handle stays open on purpose
}

int host_start(void) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (FAILED(hr)) { fail("COM", hr); return 1; }
    host_watch_crashes();
    HINSTANCE me = GetModuleHandleW(nullptr);
    WNDCLASSW c = {};
    c.hInstance = me;
    c.lpfnWndProc = deskProc;
    c.lpszClassName = L"CatCursor.desk";
    RegisterClassW(&c);
    c.lpfnWndProc = paneProc;
    c.lpszClassName = L"CatCursor.pane";
    RegisterClassW(&c);
    desk = CreateWindowExW(WS_EX_TOOLWINDOW, L"CatCursor.desk", L"CatCursor", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, me, nullptr);
    pane = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP | WS_EX_TOPMOST | WS_EX_TRANSPARENT | WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                           L"CatCursor.pane", L"CatCursor", WS_POPUP, 0, 0, 100, 100, nullptr, nullptr, me, nullptr);
    if (!desk || !pane) { fail("window", HRESULT_FROM_WIN32(GetLastError())); return 1; }
    SetLayeredWindowAttributes(pane, 0, 255, LWA_ALPHA);
    return gpu_start() ? 0 : 1;
}

static bool raised;
void host_show(int visible) {
    ShowWindow(pane, visible ? SW_SHOWNOACTIVATE : SW_HIDE);
    raised = false;
}
void host_place(int x, int y) {
    static int wasX, wasY;
    static double last;
    double now = host_now();
    bool moved = x != wasX || y != wasY;
    // menus and tooltips open in front of us, so keep stepping forward
    if (!moved && raised && now - last < 0.1) return;
    SetWindowPos(pane, HWND_TOPMOST, x, y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_NOREDRAW | SWP_NOSENDCHANGING);
    wasX = x;
    wasY = y;
    last = now;
    raised = true;
}

static void rest(int pace) {
    static int hasty;
    if (pace == HostPaceFull) {
        double before = host_now();
        HRESULT hr = DwmFlush();
        // with the screen off or nothing composed it returns at once
        hasty = FAILED(hr) || host_now() - before < 0.001 ? hasty + 1 : 0;
        if (hasty > 2) Sleep(4);
        return;
    }
    DWORD ms = pace == HostPaceSitting ? 33 : pace == HostPaceSleeping ? 66 : 100;
    MsgWaitForMultipleObjectsEx(0, nullptr, ms, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
}

void host_run(HostTick tick, HostFillMenu fill, HostCommand command) {
    onTick = tick;
    onMenu = fill;
    onCommand = command;
    taskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");
    resetCursors();
    findCursors();
    WTSRegisterSessionNotification(desk, NOTIFY_FOR_THIS_SESSION);
    if (!RegisterHotKey(desk, 1, MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, 'C')) host_log("no hot key");
    listenToVolume();
    while (!quitting) {
        MSG m;
        while (!quitting && PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) {
            if (m.message == WM_QUIT) quitting = true;
            TranslateMessage(&m);
            DispatchMessageW(&m);
        }
        if (quitting) break;
        rest(tick());
    }
    host_arrow(1);
    host_show(0);
    if (inTray) Shell_NotifyIconW(NIM_DELETE, &tray);
    WTSUnRegisterSessionNotification(desk);
    gpu_stop();
}
void host_quit(void) { quitting = true; }

// ---- settings ----

static const wchar_t *const ours = L"Software\\CatCursor", *const startup = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";

int host_load(const uint16_t *key, uint16_t *value, int room) {
    DWORD size = static_cast<DWORD>(room) * 2;
    return RegGetValueW(HKEY_CURRENT_USER, ours, wide(key), RRF_RT_REG_SZ, nullptr, value, &size) == ERROR_SUCCESS ? 0 : 1;
}
void host_store(const uint16_t *key, const uint16_t *value) {
    RegSetKeyValueW(HKEY_CURRENT_USER, ours, wide(key), REG_SZ, value, static_cast<DWORD>((wcslen(wide(value)) + 1) * 2));
}
static std::wstring startupLine() {
    wchar_t self[MAX_PATH];
    DWORD n = GetModuleFileNameW(nullptr, self, MAX_PATH);
    return n > 0 && n < MAX_PATH ? L"\"" + std::wstring(self) + L"\"" : std::wstring();
}
int host_autostart(void) {
    wchar_t value[MAX_PATH + 3] = L"";
    DWORD size = sizeof value;
    if (RegGetValueW(HKEY_CURRENT_USER, startup, L"CatCursor", RRF_RT_REG_SZ, nullptr, value, &size) != ERROR_SUCCESS) return 0;
    return startupLine() == value;
}
int host_set_autostart(int on) {
    if (!on) return RegDeleteKeyValueW(HKEY_CURRENT_USER, startup, L"CatCursor") == ERROR_SUCCESS ? 0 : 1;
    std::wstring line = startupLine();
    if (line.empty()) return 1;
    return RegSetKeyValueW(HKEY_CURRENT_USER, startup, L"CatCursor", REG_SZ, line.c_str(), static_cast<DWORD>((line.size() + 1) * 2)) == ERROR_SUCCESS ? 0 : 1;
}
int host_folder(uint16_t *path, int room) {
    wchar_t self[MAX_PATH];
    DWORD n = GetModuleFileNameW(nullptr, self, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return 1;
    while (n > 0 && self[n - 1] != L'\\') n--;
    if (static_cast<int>(n) >= room) return 1;
    self[n] = 0;
    lstrcpynW(reinterpret_cast<wchar_t *>(path), self, room);
    return 0;
}
