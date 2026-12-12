#include "DsLayout.h"

#include <cstdint>

#include "layout.h"
#include "pk_nds.h"

extern "C" {
// layout.cpp's ds_compose draws on the CPU with the 3DS port's canvas; Bloom draws in Metal and never calls it.
#include "pd_canvas.h"
void pd_canvas_init(struct pd_canvas*, int, int, uint32_t*) { __builtin_trap(); }
void pd_round_rect(struct pd_canvas*, int, int, int, int, int, uint32_t) { __builtin_trap(); }
void pd_dim(struct pd_canvas*, int) { __builtin_trap(); }
}

namespace {
DsScenePolicy scene;
const PkNdsFieldGame* game = nullptr;
bool gameChecked = false, fieldMenuFlow = false, fieldValid = false;

bool oneColour(const uint32_t* px) {
    if (!px) return true;
    const uint32_t first = px[0] & 0xffffff;
    for (int gy = 0; gy < 12; ++gy)
        for (int gx = 0; gx < 16; ++gx)
            if ((px[(gy * 16 + 8) * 256 + gx * 16 + 8] & 0xffffff) != first) return false;
    return true;
}

PkdsRect rect(const DsRect& r) { return {r.x, r.y, r.w, r.h}; }
}

void pkds_reset(void) {
    scene.reset();
    game = nullptr;
    gameChecked = fieldMenuFlow = fieldValid = false;
}

PkdsArrangement pkds_arrange(int mode, bool manualTouch, bool nativeX) {
    if (!gameChecked) {
        char code[5] = {};
        if (pk_nds_rom_code(code)) game = pk_nds_field_game(code, pk_nds_rom_revision());
        gameChecked = true;
    }
    int bits = game ? pk_nds_field_bits() : 0;
    const bool inBattle = bits & PK_NDS_FIELD_BATTLE;
    const bool topBlank = oneColour(pk_nds_top()), bottomBlank = oneColour(pk_nds_bottom());
    const bool fieldApp = !inBattle && (bits & PK_NDS_FIELD_MENU);
    const bool fieldScreen = bits & PK_NDS_FIELD_SCREEN;
    if (fieldApp || (fieldScreen && nativeX)) fieldMenuFlow = true;
    else if (inBattle || (fieldScreen && !(bits & PK_NDS_FIELD_LOCKED) && !topBlank)) fieldMenuFlow = false;
    if (topBlank && !bottomBlank) bits |= PK_NDS_FIELD_TOUCH;
    // No battle buttons on the top screen here, so a battle's own touch menu floats in to be tapped (not under PIP,
    // which shows it in the corner already).
    scene.tick(bits, topBlank, bottomBlank, mode != DS_PIP);
    DsArrangement a = ds_arrange(mode, scene, game != nullptr, manualTouch);
    if (mode == DS_ONE && !manualTouch && game)
        a = ds_arrange_one_screen(a, scene, bits, topBlank, fieldValid, fieldMenuFlow);
    PkdsArrangement out{rect(a.top), rect(a.touch), a.floating, a.modal, a.useField && fieldValid, false, inBattle};
    if (scene.hud && !scene.dark && !(bits & PK_NDS_FIELD_LOCKED)) {
        out.captureField = true;
        fieldValid = true;
    }
    return out;
}

bool pkds_pen(PkdsArrangement a, int x, int y, int* dsX, int* dsY) {
    DsArrangement d;
    d.touch = {a.touch.x, a.touch.y, a.touch.w, a.touch.h};
    const DsPen p = ds_pen(d, x, y);
    if (!p.valid) return false;
    *dsX = p.x;
    *dsY = p.y;
    return true;
}
