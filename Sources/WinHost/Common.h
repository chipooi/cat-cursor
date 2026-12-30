#pragma once
// Swift brings its own Clang, usually a version behind the one this library asks for.
#define _ALLOW_COMPILER_AND_STL_VERSION_MISMATCH
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <unknwn.h>
#include <string>
#include "include/WinHost.h"

static_assert(sizeof(wchar_t) == sizeof(uint16_t), "Windows text is UTF-16");
inline const wchar_t *wide(const uint16_t *s) { return reinterpret_cast<const wchar_t *>(s); }

/// Owns one reference to a COM object.
template <class T> struct Com {
    T *p = nullptr;
    Com() = default;
    Com(const Com &) = delete;
    Com &operator=(const Com &) = delete;
    ~Com() { drop(); }
    void drop() { if (p) { p->Release(); p = nullptr; } }
    T **fill() { drop(); return &p; }
    T *operator->() const { return p; }
    explicit operator bool() const { return p != nullptr; }
};

/// Remembers what went wrong and returns false.
bool fail(const char *what, HRESULT hr);
extern HWND desk, pane;
bool gpu_start();
void gpu_stop();
