// Bloom's way into Azahar (3DS games) on the Mac: the Android front end (n3ds/src/main/cpp/pk_n3ds_jni.cpp) without
// JNI. Vulkan through MoltenVK draws into the caller's CAMetalLayer, both screens in one layer.
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Once per process: Azahar's folders (its emulated SD card and NAND, config, shader caches) under userDir.
bool pkn3_init(const char* userDir);

// "<status>\t<program id hex>\t<title>" into out (status: Loader::ResultStatus, 0 = Success, 8 = ErrorEncrypted);
// false when no loader knows the file.
bool pkn3_probe(const char* path, char* out, int outSize);

// The layer to draw on (a CAMetalLayer*) and its size in pixels. Call again when the window's size changes.
void pkn3_set_layer(void* metalLayer, int width, int height);

// Boots path and runs it on this thread until pkn3_stop(); returns Core::System::ResultStatus (0 = stopped
// normally). layout: 0 stacked (the 3DS's own), 1 one large + one small, 2 side by side.
int pkn3_run(const char* path, int layout);
void pkn3_stop(void);
void pkn3_set_paused(bool paused);

// Settings::NativeButton bits: A 0, B 1, X 2, Y 3, UP 4, DOWN 5, LEFT 6, RIGHT 7, L 8, R 9, START 10, SELECT 11,
// ZL 14, ZR 15, HOME 16.
void pkn3_set_buttons(uint32_t bits);
// The circle pad, -1..1 each way, up positive.
void pkn3_set_stick(float x, float y);
// A touch in the layer's pixels: action 0 down, 1 moved, 2 up. Outside the touch screen it's ignored.
void pkn3_touch(int x, int y, int action);

// Between two frames; block until done, so never from the UI thread.
bool pkn3_save_state(const char* path);
bool pkn3_load_state(const char* path);

// Speed in percent of real time; 0 = as fast as it goes.
void pkn3_set_speed(int percent);
double pkn3_game_fps(void);

#ifdef __cplusplus
}
#endif
