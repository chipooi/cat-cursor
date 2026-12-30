// Everything the cat needs from Windows, as plain C so that Swift can call it.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---- life of the program ----
void host_watch_crashes(void);
/// 0 if everything is ready; otherwise `host_error` says what is missing.
int host_start(void);
const char *host_error(void);
/// Another copy is already running.
int host_already_running(void);
/// Waits for the process to end and gives the user the normal pointer back, however it ended.
void host_guard(uint32_t process);
void host_spawn_guard(void);
void host_alert(const uint16_t *title, const uint16_t *text);
/// Only writes if CATCURSOR_LOG names a file.
int host_logging(void);
void host_log(const char *text);
int host_write(const uint16_t *file, const char *text);
double host_now(void);

/// How long to wait before the next turn.
enum { HostPaceFull = 0, HostPaceSitting = 1, HostPaceSleeping = 2, HostPaceStopped = 3 };
typedef int (*HostTick)(void);
typedef void (*HostFillMenu)(void *menu);
typedef void (*HostCommand)(int id);
/// Runs until `host_quit`. `tick` returns the pace.
void host_run(HostTick tick, HostFillMenu fill, HostCommand command);
void host_quit(void);

// ---- desk ----
enum {
    HostCursorCovered = -1,     // something our window cannot be in front of, or a secure screen: the user needs the real pointer
    HostCursorOther = 0,        // any other shape, or none
    HostCursorArrow = 1,
    HostCursorBusy = 2          // the arrow with a ring: a program is starting
};
typedef struct {
    double now;                 // seconds
    int32_t x, y;               // pointer in pixels, y down
    uint32_t buttons;           // held: 1 left, 2 right, 4 middle
    uint32_t pressed;           // went down since the last call
    float wheel;                // notches since the last call, away from the user is positive
    int32_t cursor;
    int32_t volume;             // the volume was changed since the last call
    int32_t away;               // locked, or another user's turn
    int32_t left, top, right, bottom;   // the screen the pointer is on
    float scale;                // its pixels per point
} HostDesk;
void host_desk(HostDesk *desk);
/// Clicks, wheel and movement only wake the program while it listens.
void host_listen(int on);
/// Shows or hides the arrow (and the arrow with a ring). Other shapes are never touched.
void host_arrow(int visible);

// ---- window ----
void host_show(int visible);
/// Puts the top left corner there and the window in front.
void host_place(int x, int y);

// ---- drawing ----
/// Takes finished shaders from the file if they belong to this text, or compiles them. 0 if that worked.
int host_shaders(const char *hlsl, const uint16_t *file);
int host_save_shaders(const uint16_t *file);
/// Side of the window and of the traced square in pixels. 0 if that worked.
int host_resize(int side, int tile);
/// The picture for the effects, `side` pixels square; drawn between these two calls. 0 if that worked.
int host_slate_begin(int side);
void host_slate_end(void);
/// Draws one picture; `width` and `height` are those of the traced box. 0 if that worked, 1 if the graphics
/// card went away and `host_reset` is needed.
int host_render(const void *scene, int sceneBytes, const void *deco, int decoBytes, int width, int height, int slate);
/// Puts the last picture into the window. Same results.
int host_present(void);
/// The last picture as RGBA.
int host_read_back(uint8_t *rgba);
/// Starts over on whatever card there is now.
int host_reset(void);
/// Waits until everything drawn so far is done.
void host_finish(void);
const char *host_card(void);
/// The processor does the drawing, as on a virtual machine without a graphics card.
int host_drawn_by_processor(void);
int host_save_png(const uint16_t *file, const uint8_t *rgba, int width, int height);

/// A path is a run of numbers: 0 x y move, 1 x y line, 2 cx cy x y curve, 3 c1 c2 x y curve, 4 close.
typedef struct { float m[6]; } HostMatrix;
typedef struct { float r, g, b, a; } HostColour;
void host_fill(const float *path, int count, const HostMatrix *m, const HostColour *c);
void host_stroke(const float *path, int count, const HostMatrix *m, const HostColour *c, float width, int round);
void host_clip(const float *path, int count, const HostMatrix *m);
void host_unclip(void);
/// A soft round shadow.
void host_glow(float x, float y, float radius, float blur, const HostMatrix *m, const HostColour *c);
/// Centred text with an optional outline, faded as a whole.
void host_text(const uint16_t *text, float size, const HostMatrix *m, const HostColour *c, float outline, const HostColour *paper, float alpha);

// ---- tray ----
/// Side of the icon in pixels.
int host_tray_side(void);
void host_tray(const uint8_t *rgba, int side, const uint16_t *tip);
void host_menu_item(void *menu, const uint16_t *title, int id, int checked);
void *host_menu_sub(void *menu, const uint16_t *title);
void host_menu_line(void *menu);

// ---- settings ----
int host_load(const uint16_t *key, uint16_t *value, int room);
void host_store(const uint16_t *key, const uint16_t *value);
int host_autostart(void);
int host_set_autostart(int on);
/// Folder of the program, ending in a backslash.
int host_folder(uint16_t *path, int room);

#ifdef __cplusplus
}
#endif
