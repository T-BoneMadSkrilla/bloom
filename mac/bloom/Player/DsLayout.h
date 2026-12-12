// The DS LAYOUT modes for the player: where the top and touch screens go on one screen, and when ONE SCREEN floats the
// touch screen in. The decisions are the Linux DS core's (linux/libretro-ds/layout.cpp, from the app's DsLayoutSettings.kt);
// the player draws the result in Metal. In ONE SCREEN a battle's FIGHT / BAG / POKéMON / RUN are drawn over the top
// screen (linux/libretro-ds/battle_strip.cpp) and picked with the buttons, on the carts PokeDaisy has checked.
#pragma once
#include <stdbool.h>
#include <stdint.h>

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
    bool strip;         // the top screen is pkds_strip_pixels (the battle buttons drawn over it), 512x384
} PkdsArrangement;

enum { PKDS_ONE = 0, PKDS_SIDE = 3, PKDS_STACKED = 4, PKDS_LARGE_SMALL = 5, PKDS_PIP = 6 };

/** A new game: forget the last one's scene, and identify the cart from its file (its SHA-1, as the Linux core does). */
void pkds_reset(const char* romPath);
/** Emulator thread, before a frame: the battle buttons take the D-pad, A and B while they're up. Clears the keys they
 *  take from [keys]; true when their tap replaces the stylus this frame ([down], [x], [y] in DS pixels). */
bool pkds_battle_input(uint32_t* keys, uint32_t pressed, bool* down, int* x, int* y);
/** Emulator thread, after a frame: what to show. [manualTouch] the player brought the touch screen up (T / LT);
 *  [nativeX] the game's X is held (its menu opening). */
PkdsArrangement pkds_arrange(int mode, bool manualTouch, bool nativeX);
/** The last arrangement's top screen with the battle buttons, 512x384 in the frames' own RGBA (when [strip]). */
const uint32_t* pkds_strip_pixels(void);
/** A point in the stage on the touch screen, in DS pixels. */
bool pkds_pen(PkdsArrangement a, int x, int y, int* dsX, int* dsY);

#ifdef __cplusplus
}
#endif
