/// What the shared files stand on. On a Mac that is AppKit and simd; elsewhere the C runtime and the few
/// stand-ins in Windows/Stand-ins. `PORTABLE` builds the shared code without Apple's frameworks on a Mac.
#if os(Windows)
@_exported import CRT
#elseif PORTABLE
@_exported import Darwin
#else
@_exported import AppKit
@_exported import simd
#endif
