// The DS LAYOUT modes for the player: where the top and touch screens go on one screen, and when ONE SCREEN floats the
// touch screen in. The decisions are the Linux DS core's (linux/libretro-ds/layout.cpp, from the app's DsLayoutSettings.kt);
// the player draws the result in Metal.
#pragma once
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/** In the 512x384 stage (two DS screens wide, two high). */
typedef struct { int x, y, w, h; } PkdsRect;

typedef struct {
    PkdsRect top, touch;
    bool floating;      // the touch screen floats over the dimmed game
    bool modal;         // a page on both screens, side by side over the dimmed game
    bool useField;      // behind it, the field picture held from before the page opened
    bool captureField;  // this frame's top screen is the field to hold
    bool battle;        // a battle runs
} PkdsArrangement;

enum { PKDS_ONE = 0, PKDS_SIDE = 3, PKDS_STACKED = 4, PKDS_LARGE_SMALL = 5, PKDS_PIP = 6 };

/** A new game: forget the last one's scene. */
void pkds_reset(void);
/** Emulator thread, after a frame: what to show. [manualTouch] the player brought the touch screen up (T / LT);
 *  [nativeX] the game's X is held (its menu opening). */
PkdsArrangement pkds_arrange(int mode, bool manualTouch, bool nativeX);
/** A point in the stage on the touch screen, in DS pixels. */
bool pkds_pen(PkdsArrangement a, int x, int y, int* dsX, int* dsY);

#ifdef __cplusplus
}
#endif
