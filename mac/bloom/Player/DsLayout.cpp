#include "DsLayout.h"

#include <CommonCrypto/CommonDigest.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

#include "battle_strip.h"
#include "companion.h"
#include "data_gen.h"
#include "layout.h"
#include "map_art.h"
#include "pk_nds.h"

// The Linux DS core's choose_layout / update_battle / draw_strip (linux/libretro-ds/pd_ds_libretro.cpp), without its
// HUD, companion and settings: keep the two in step.
namespace {
DsScenePolicy scene;
const PkNdsFieldGame* game = nullptr;
bool fieldMenuFlow = false, fieldValid = false;
// The exact carts PokeDaisy checked (ds_open_cart): [supported] is Platinum, whose field is held through its menus' fades.
bool supported = false;
DsGame companionGame = DsGame::Unsupported;
const DsBattleStyle* battleStyle = nullptr;

DsBattleStrip strip;
DsBattleTap tap;
DsBattleView drawn, balls;
std::string battleName;
std::array<uint32_t, 256 * 192> panelArt;
bool panelArtValid = false;
uint32_t held = 0;
int holdStrip = 0;
bool battleActive = false, injectTap = false, stripWanted = false;
unsigned tick = 0;
std::vector<uint8_t> ram;
std::array<uint32_t, 256 * 192> lowerX;
std::array<uint32_t, 512 * 384> stage, stripOut;

// pk_api.h's key bits.
constexpr uint32_t kA = 1u << 0, kB = 1u << 1, kRight = 1u << 4, kLeft = 1u << 5, kUp = 1u << 6, kDown = 1u << 7;
constexpr uint32_t battleKeys = kA | kB | kRight | kLeft | kUp | kDown;

uint32_t read32(uint32_t a) {
    uint8_t b[4] = {};
    pk_nds_read(a, b, 4);
    return b[0] | uint32_t(b[1]) << 8 | uint32_t(b[2]) << 16 | uint32_t(b[3]) << 24;
}

// The frames are RGBA bytes; the strip's code draws 0x00RRGGBB.
uint32_t toXrgb(uint32_t p) { return ((p & 0xff) << 16) | (p & 0xff00) | ((p >> 16) & 0xff); }
uint32_t toRgba(uint32_t p) { return 0xff000000u | ((p >> 16) & 0xff) | (p & 0xff00) | ((p & 0xff) << 16); }

const DsCompanion companionNow() {
    ram.resize(0x400000);
    pk_nds_read(0x02000000u, ram.data(), int(ram.size()));
    return ds_read_companion(ram.data(), ram.size(), companionGame);
}

bool oneColour(const uint32_t* px) {
    if (!px) return true;
    const uint32_t first = px[0] & 0xffffff;
    for (int gy = 0; gy < 12; ++gy)
        for (int gx = 0; gx < 16; ++gx)
            if ((px[(gy * 16 + 8) * 256 + gx * 16 + 8] & 0xffffff) != first) return false;
    return true;
}

PkdsRect rect(const DsRect& r) { return {r.x, r.y, r.w, r.h}; }

void clearBattle() {
    strip = {};
    tap = {};
    drawn = {};
    balls = {};
    battleName.clear();
    panelArtValid = false;
    held = 0;
    holdStrip = 0;
    battleActive = injectTap = false;
}

DsBattleView battleView(int bits) { return stripWanted ? ds_read_battle(game, read32, bits) : DsBattleView{}; }
}

void pkds_reset(const char* romPath) {
    scene.reset();
    clearBattle();
    game = nullptr;
    fieldMenuFlow = fieldValid = supported = stripWanted = false;
    companionGame = DsGame::Unsupported;
    battleStyle = nullptr;
    ds_battle_set_base_pp({});

    std::vector<uint8_t> rom;
    if (romPath) {
        std::ifstream f(romPath, std::ios::binary | std::ios::ate);
        if (f) {
            const auto size = f.tellg();
            if (size > 0) {
                rom.resize(size_t(size));
                f.seekg(0);
                if (!f.read(reinterpret_cast<char*>(rom.data()), size)) rom.clear();
            }
        }
    }
    if (rom.size() >= 512) {
        uint8_t hash[CC_SHA1_DIGEST_LENGTH];
        CC_SHA1(rom.data(), CC_LONG(rom.size()), hash);
        char dump[41];
        for (int i = 0; i < 20; ++i) std::snprintf(dump + 2 * i, 3, "%02x", hash[i]);
        const char* hex = ds_open_cart(dump);
        supported = !std::strcmp(hex, pd_ds_data::sha1);
        companionGame = ds_companion_game(hex);
        battleStyle = ds_battle_style(hex);
        if (companionGame != DsGame::Unsupported) ds_battle_set_base_pp(ds_move_base_pp(rom, companionGame));
    }
    char code[5] = {};
    if (pk_nds_rom_code(code)) game = pk_nds_field_game(code, pk_nds_rom_revision());
}

bool pkds_battle_input(uint32_t* keys, uint32_t pressed, bool* down, int* x, int* y) {
    held &= *keys;
    if (!stripWanted) {
        strip = {};
        tap = {};
        injectTap = false;
        return false;
    }
    const auto view = battleView(pk_nds_field_bits());
    if (view.panel != DsBattlePanel::Native) held |= *keys & battleKeys;
    auto hit = [&](uint32_t k) { return (pressed & k) != 0; };
    strip.select(view, hit(kRight) - hit(kLeft), hit(kDown) - hit(kUp), hit(kA), hit(kB));
    injectTap = strip.tapFrames > 0;
    tap = strip.tick();
    *keys &= ~held;
    if (!injectTap) return false;
    *down = tap.down;
    *x = tap.x;
    *y = tap.y;
    return true;
}

PkdsArrangement pkds_arrange(int mode, bool manualTouch, bool nativeX) {
    ++tick;
    stripWanted = game && battleStyle && mode == DS_ONE && !manualTouch;
    int bits = game ? pk_nds_field_bits() : 0;
    const bool inBattle = bits & PK_NDS_FIELD_BATTLE;
    const uint32_t* top = pk_nds_top();
    const uint32_t* bottom = pk_nds_bottom();
    const bool topBlank = oneColour(top), bottomBlank = oneColour(bottom);
    const bool fieldApp = !inBattle && (bits & PK_NDS_FIELD_MENU);
    const bool fieldScreen = bits & PK_NDS_FIELD_SCREEN;
    if (fieldApp || (fieldScreen && nativeX)) fieldMenuFlow = true;
    else if (inBattle || (fieldScreen && !(bits & PK_NDS_FIELD_LOCKED) && !topBlank)) fieldMenuFlow = false;
    if (topBlank && !bottomBlank) bits |= PK_NDS_FIELD_TOUCH;

    const auto view = battleView(bits);
    const bool stripWasUp = battleActive;
    battleActive = view.panel != DsBattlePanel::Native;
    if (battleActive) {
        const bool changed = drawn.panel != view.panel || drawn.personality != view.personality ||
            drawn.partySlot != view.partySlot || drawn.species != view.species ||
            (view.panel == DsBattlePanel::Moves && (drawn.moves != view.moves || drawn.pp != view.pp));
        if (changed) panelArtValid = false;
        // The ball rows change with the turn: read when the command panel comes up.
        if (changed || !stripWasUp) {
            balls = view;
            if (view.panel == DsBattlePanel::Actions && companionGame != DsGame::Unsupported) {
                const auto now = companionNow();
                ds_read_battle_balls(game, read32, ram.data(), ram.size(), now, balls);
            }
        }
        if (supported && !panelArtValid && bottom) {
            for (size_t i = 0; i < lowerX.size(); ++i) lowerX[i] = toXrgb(bottom[i]);
            const bool ready = view.panel == DsBattlePanel::Actions ? ds_platinum_has_command_art(lowerX.data())
                                                                    : ds_platinum_has_move_art(lowerX.data(), view);
            if (ready) {
                panelArt = lowerX;
                panelArtValid = true;
            }
        }
        if (drawn.personality != view.personality || drawn.partySlot != view.partySlot ||
            drawn.species != view.species || battleName.empty()) {
            battleName = ds_battle_species(view);
            if (companionGame != DsGame::Unsupported) {
                // The prompt names the Pokémon by its nickname: Gen 4 finds it by personality, Gen 5 by party slot.
                const auto party = companionNow().party;
                const auto mon = view.gen5
                    ? (view.partySlot >= 0 && size_t(view.partySlot) < party.size() ? party.begin() + view.partySlot
                                                                                      : party.end())
                    : std::find_if(party.begin(), party.end(),
                                   [&](const DsMon& m) { return m.personality == view.personality; });
                if (mon != party.end() && mon->species == view.species && !mon->nickname.empty())
                    battleName = mon->nickname;
            }
        }
        drawn = view;
        drawn.balls = balls.balls;
        drawn.partyBalls = balls.partyBalls;
        drawn.foeBalls = balls.foeBalls;
        holdStrip = 18;
    } else if (!stripWanted || !inBattle ||
               ((bits & PK_NDS_FIELD_TOUCH_BATTLE_MENU) && !(strip.moveCommitFrames > 0 && strip.cancelingMove))) {
        holdStrip = 0;
        drawn = {};
        panelArtValid = false;
    } else if (holdStrip > 0 && !(bits & PK_NDS_FIELD_TOUCH_FADES)) {
        --holdStrip;
    }
    // The stale move panel stays off the screen while a move is committed.
    int displayBits = bits;
    if (inBattle && strip.moveCommitFrames > 0 && !(bits & PK_NDS_FIELD_TOUCH_FADES))
        displayBits &= ~(PK_NDS_FIELD_TOUCH | PK_NDS_FIELD_TOUCH_BATTLE_MENU);
    // Without the buttons a battle's own touch menu floats in to be tapped (not under PIP, which shows it already).
    scene.tick(displayBits, topBlank, bottomBlank, !battleActive && mode != DS_PIP);

    DsArrangement a = ds_arrange(mode, scene, game != nullptr, manualTouch);
    if (mode == DS_ONE && !manualTouch && game && !supported) {
        a = ds_arrange_one_screen(a, scene, bits, topBlank, fieldValid, fieldMenuFlow);
    } else if (mode == DS_ONE && !manualTouch && fieldValid && fieldMenuFlow && !inBattle) {
        // The last field picture through the game's loading fades; a menu shows once the screens it needs are drawn.
        if (fieldApp && (bits & PK_NDS_FIELD_TOP_ONLY) && !topBlank)
            a = {{80, 60, 352, 264}, {}, false, true, true};
        else if (fieldApp && !(bits & (PK_NDS_FIELD_TOP_ONLY | PK_NDS_FIELD_TOUCH_ONLY)) && !topBlank && !bottomBlank)
            a = {{0, 96, 256, 192}, {256, 96, 256, 192}, false, true, true};
        else if (topBlank || (fieldApp && !(bits & PK_NDS_FIELD_TOUCH_ONLY)))
            a = {{}, {}, false, false, true};
    }
    if (battleActive && !scene.dark) a = {{0, 0, 512, 384}, {}};

    PkdsArrangement out{rect(a.top), rect(a.touch), a.floating, a.modal, a.useField && fieldValid, false, inBattle, false};
    if (scene.hud && !scene.dark && !(bits & PK_NDS_FIELD_LOCKED)) {
        out.captureField = true;
        fieldValid = true;
    }
    if (holdStrip > 0 && !scene.dark && a.top.w == 512 && stripWanted && top &&
        drawn.panel != DsBattlePanel::Native) {
        for (int y = 0; y < 384; ++y)
            for (int x = 0; x < 512; ++x) stage[y * 512 + x] = toXrgb(top[(y / 2) * 256 + x / 2]);
        const bool moves = drawn.panel == DsBattlePanel::Moves;
        const bool pressed = strip.tapFrames > 0;
        const int focus = !moves ? strip.actionFocus : pressed && strip.cancelingMove ? 4 : strip.moveFocus;
        ds_draw_battle_strip(stage.data(), *battleStyle, drawn, battleName, focus, battleActive && !pressed, tick,
                             panelArtValid ? panelArt.data() : nullptr, pressed);
        for (size_t i = 0; i < stage.size(); ++i) stripOut[i] = toRgba(stage[i]);
        out.strip = true;
    }
    return out;
}

const uint32_t* pkds_strip_pixels(void) { return stripOut.data(); }

bool pkds_pen(PkdsArrangement a, int x, int y, int* dsX, int* dsY) {
    DsArrangement d;
    d.touch = {a.touch.x, a.touch.y, a.touch.w, a.touch.h};
    const DsPen p = ds_pen(d, x, y);
    if (!p.valid) return false;
    *dsX = p.x;
    *dsY = p.y;
    return true;
}
