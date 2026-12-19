/*
ios_touch.m - iOS touch controls overlay
Copyright (C) 2026 sithewok

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.
*/

// The touch controls standard shared with the OpenJKDF2 (Jedi Knight) and
// Serious Sam iOS ports: a UIKit view over SDL's, shown only in a running
// game. Move stick where the left thumb lands (walks; pushed up to the ^^
// marker it runs), drag anywhere else to look, the FIRE cluster under the
// right thumb, a top row, and MENU's tray (hold 0.45 s).
// Written for manual reference counting, like the rest of the engine's
// Objective-C; the overlay lives for the whole process.

#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreMotion/CoreMotion.h>
#import <AudioToolbox/AudioToolbox.h>
#include <SDL.h>
#include <SDL_syswm.h>
#include <os/lock.h>
#include <math.h>
#include <string.h>
#include "ios_touch.h"
#include "launcher_menu.h"

// which graphics draw (ios_angle.c): for the build stamp under the tray
int IOS_Angle_Active( void );
int IOS_Angle_FellBack( void );

// Look speed: degrees of view turn per point of finger travel (the same turn
// as the Jedi Knight port at its default mouse settings), times SENS
#define IOSTOUCH_LOOK_DEG_X 0.64f
#define IOSTOUCH_LOOK_DEG_Y 0.39f
// Stick: appears where the thumb lands in this fraction of the screen
#define IOSTOUCH_STICK_ZONE 0.42f
#define IOSTOUCH_STICK_RADIUS 60.0
#define IOSTOUCH_STICK_KNOB 24.0
#define IOSTOUCH_STICK_DEADZONE 0.30f
// The run marker ("^^"): a circle above the stick; pushed to it, the player runs
#define IOSTOUCH_RUN_R 15.0
#define IOSTOUCH_RUN_DIST 100.0
#define IOSTOUCH_RUN_MIN_DIST 76.0
#define IOSTOUCH_RUN_ON 70.0
#define IOSTOUCH_RUN_OFF 60.0
#define IOSTOUCH_RUN_CONE 30.0
#define IOSTOUCH_RUN_CONE_OFF 40.0
// Looks
#define IOSTOUCH_IDLE_ALPHA 0.65
#define IOSTOUCH_OPACITY_MIN 0.2 // OPACITY's lowest: the controls never vanish
#define IOSTOUCH_CLUSTER_GAP 30.0
#define IOSTOUCH_ARC_RADIUS 115.0
#define IOSTOUCH_TOUCH_SLOP 6.0
#define IOSTOUCH_MIN_INSET 8.0
#define IOSTOUCH_TOP_ROW 26.0
#define IOSTOUCH_TRAY_STEP 50.0
#define IOSTOUCH_TRAY_DROP 52.0
// Holds
#define IOSTOUCH_SAVE_HOLD 0.3
#define IOSTOUCH_MENU_HOLD 0.45
// The FPS readout: its size in points, and how long it counts frames for
#define IOSTOUCH_FPS_W 70.0
#define IOSTOUCH_AIM_SIZE 40.0 // the player's own crosshair
#define IOSTOUCH_FPS_H 22.0
#define IOSTOUCH_FPS_PERIOD 0.5
// The cheat: CHEAT held this long switches it; tapped, with it on or off,
// the cheat menu (noclip, notarget, slow motion, low gravity)
#define IOSTOUCH_CHEAT_HOLD 0.5
#define IOSTOUCH_CHEAT_ROW_H 46.0
#define IOSTOUCH_CHEAT_MENU_W 230.0
// LEVEL: held this long it shows chapter 1, then counts on every step
#define IOSTOUCH_LEVEL_HOLD 0.5
#define IOSTOUCH_LEVEL_STEP 0.4
#define IOSTOUCH_TOAST_TIME 1.6
// CAMERA: tap = photo; held still = selfie; slid sideways = burst; slid
// down = Action Freeze; slid up = the cinematic burst
#define IOSTOUCH_CAM_HOLD 0.5
#define IOSTOUCH_CAM_SLIDE 10.0
#define IOSTOUCH_CAM_FAR 36.0
#define IOSTOUCH_BURST_STEP 0.2
#define IOSTOUCH_BURST_MAX 10
#define IOSTOUCH_SEQ_SETTLE 0.35   // a camera shot: the camera moves, then...
#define IOSTOUCH_SEQ_CAPTURE 0.12  // ...a moment later the photo
#define IOSTOUCH_SEQ_SHOW 0.9      // the last view stays this long
#define IOSTOUCH_CINEMA_SHOTS 5
// NEXT WPN: tap = next weapon; slid IOSTOUCH_WHEEL_OPEN_SLIDE = the weapon
// wheel at once, to slide to a slice and lift; held IOSTOUCH_WHEEL_HOLD =
// the wheel, to tap a slice. Picking by sliding is measured from where the
// thumb went down, pointing nowhere within IOSTOUCH_WHEEL_DEAD, the point
// trailing at most IOSTOUCH_WHEEL_LEASH behind; a slice stays picked until
// the thumb points IOSTOUCH_WHEEL_HYST degrees past it. The gap at the
// bottom (IOSTOUCH_WHEEL_GAP degrees) cancels.
#define IOSTOUCH_WHEEL_OPEN_SLIDE 10.0
#define IOSTOUCH_WHEEL_HOLD 0.3
#define IOSTOUCH_WHEEL_DEAD 14.0
#define IOSTOUCH_WHEEL_LEASH 60.0
#define IOSTOUCH_WHEEL_HYST 4.0
#define IOSTOUCH_WHEEL_GAP 50.0
#define IOSTOUCH_WHEEL_R1_MAX 200.0
#define IOSTOUCH_WHEEL_R0_FRAC 0.40
#define IOSTOUCH_WHEEL_POP 8.0
#define IOSTOUCH_WHEEL_MAX 32
#define IOSTOUCH_WHEEL_CANCEL (-2)
// Gyro
#define IOSTOUCH_GYRO_HZ 100.0
#define IOSTOUCH_GYRO_MAX_DT 0.05
#define IOSTOUCH_GYRO_MAX_FRAME 0.5
#define IOSTOUCH_GYRO_TURN_HOLD 0.35
#define IOSTOUCH_GYRO_YAW_RELAX 1.41
#define IOSTOUCH_GYRO_SMOOTH 4.0 // deg/s: slower than this is smoothed
#define IOSTOUCH_GYRO_SMOOTH_N 12
#define IOSTOUCH_GYRO_SOFT 1.5 // deg/s: the soft dead zone

#define IOSTOUCH_MAX_TOUCHES 10
#define IOSTOUCH_MAX_ACTIONS 16
#define BIT_CMD( c ) ( 1U << ( c ))
#define IOSTOUCH_COUNT( a ) ( sizeof( a ) / sizeof(( a )[0] ))

// settings, the same keys as the other ports where the setting is the same
#define KEY_GYRO_MODE @"iosTouchGyroMode"
#define KEY_GYRO_LAST @"iosTouchGyroLastMode"
#define KEY_GYRO_SENS @"iosTouchGyroSens"
#define KEY_LOOK_SENS @"iosTouchLookSens"
#define KEY_SHOW_FPS  @"iosTouchShowFps"
#define KEY_MAX_FPS   @"iosTouchMaxFps" // 60 or 120
#define KEY_SHOW_TAPS @"iosTouchShowTaps"
#define KEY_ALWAYS_RUN @"iosTouchAlwaysRun"
#define KEY_SWAPPED   @"iosTouchSwapped"
#define KEY_BHOP      @"iosTouchBunnyHop"
#define KEY_AIM       @"iosTouchAim" // [ on, dx, dy ]: the crosshair and how far the player moved it from the middle
#define KEY_USER_CMDS @"iosTouchUserCommands" // label -> the console commands of a player-set button
#define KEY_BTN_OFFSETS @"iosTouchButtonOffsets" // label -> [dx, dy] from the default place
#define KEY_SHOW_CHEAT @"iosTouchShowCheat"
#define KEY_OPACITY @"iosTouchOpacity"
#define KEY_SHOW_CAMERA @"iosTouchShowCamera"
#define KEY_CAMERA_KINDS @"iosTouchCameraKinds"
#define KEY_SELFIES   @"iosTouchSelfieShots"
#define KEY_FREEZE    @"iosTouchFreeze"

enum { GYRO_OFF, GYRO_TOUCH, GYRO_ALWAYS, GYRO_NUM_MODES };
static const float gyro_sens[] = { 1.0f, 1.5f, 2.0f, 3.0f };
static const float look_sens[] = { 0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f };

typedef enum
{
	BTN_FIRE,
	BTN_ALT,
	BTN_DUCK,
	BTN_USE,
	BTN_JUMP,
	BTN_RELOAD,
	BTN_NEXTWPN,
	BTN_FLASH,
	BTN_QSAVE,
	BTN_QLOAD,
	BTN_MENU,
	BTN_CHEAT,
	BTN_CAMERA,
	BTN_FREEZE_X,
	BTN_TRAY_GYRO,
	BTN_TRAY_SENS,
	BTN_TRAY_RUN,
	BTN_TRAY_OPACITY,
	BTN_TRAY_FPS,
	BTN_TRAY_TAPS,
	BTN_TRAY_CAM,
	BTN_TRAY_CHEAT,
	BTN_TRAY_LEVEL,
	BTN_TRAY_CTRL,
	BTN_TRAY_KEYS,
	BTN_TRAY_GAMES,
	BTN_GYRO_MODE,
	BTN_GYRO_SENS,
	BTN_CAM_CLEAN,
	BTN_CAM_HUD,
	BTN_CAM_BTNS,
	BTN_CAM_SELFIES,
	BTN_CAM_FREEZE,
	// Counter-Strike only
	BTN_CS_BUY,
	BTN_CS_DROP,
	BTN_CS_TEAM,
	BTN_CS_SCORE,
	BTN_CS_NUMS,   // opens / closes the number row
	// the buttons the player makes (EDIT, NEW): a name and console commands of their own
	BTN_U1, BTN_U2, BTN_U3, BTN_U4, BTN_U5, BTN_U6,
	BTN_U7, BTN_U8, BTN_U9, BTN_U10, BTN_U11, BTN_U12,
	BTN_CS_N1, BTN_CS_N2, BTN_CS_N3, BTN_CS_N4, BTN_CS_N5,
	BTN_CS_N6, BTN_CS_N7, BTN_CS_N8, BTN_CS_N9, BTN_CS_N0,
	// the button editor: its tray button, and DONE / RESET while it is on
	BTN_TRAY_EDIT,
	BTN_EDIT_DONE,
	BTN_EDIT_RESET,
	BTN_EDIT_BIGGER,
	BTN_EDIT_SMALLER,
	BTN_EDIT_BIND,
	BTN_EDIT_NEW,
	BTN_EDIT_DELETE,
	BTN_EDIT_AIM,
	BTN_TRAY_BHOP,
	// Counter-Strike: pick a weapon by kind, down the right edge
	BTN_CS_W_KNIFE,
	BTN_CS_W_PISTOL,
	BTN_CS_W_RIFLE,
	BTN_CS_W_GREN,
	BTN_CS_W_BOMB,
	BTN_COUNT
} button_id_t;

typedef enum
{
	KIND_HOLD,     // holds a command while down
	KIND_TAP,      // runs an action when tapped
	KIND_HOLDACT,  // SAVE / LOAD: tap = the game's Save / Load Game menu, held = quick save / load (a ring)
	KIND_MENU,     // tap: Escape, hold: tray
	KIND_TRAY,     // a tray or option row button
	KIND_CHEAT,    // held: the cheat on or off; tapped: the cheat menu
	KIND_LEVEL,    // held: counts the chapters, lifted: goes there
	KIND_CAMERA,   // the photo mode's gestures
	KIND_WHEEL,    // tap: next weapon, slide or hold: the weapon wheel
} button_kind_t;

enum { ROW_MAIN, ROW_TRAY, ROW_GYRO, ROW_CAM, ROW_FREEZE, ROW_CS, ROW_CSNUM, ROW_EDIT };

typedef struct
{
	const char *label;
	button_kind_t kind;
	int arg;       // IOSTOUCH_CMD_* or IOSTOUCH_ACT_*
	CGFloat radius;
	int look;      // a drag that starts on it also looks
	int row;
	CGFloat hold;  // seconds, for holds
} button_def_t;

static const button_def_t buttons[BTN_COUNT] =
{
[BTN_FIRE]      = { "FIRE",         KIND_HOLD,    IOSTOUCH_CMD_ATTACK,    42, 0, ROW_MAIN },
[BTN_ALT]       = { "ALT",          KIND_HOLD,    IOSTOUCH_CMD_ATTACK2,   28, 0, ROW_MAIN },
[BTN_DUCK]      = { "DUCK",         KIND_HOLD,    IOSTOUCH_CMD_DUCK,      29, 0, ROW_MAIN },
[BTN_USE]       = { "USE",          KIND_HOLD,    IOSTOUCH_CMD_USE,       29, 0, ROW_MAIN },
[BTN_JUMP]      = { "JUMP",         KIND_HOLD,    IOSTOUCH_CMD_JUMP,      31, 0, ROW_MAIN },
[BTN_RELOAD]    = { "RELOAD",       KIND_HOLD,    IOSTOUCH_CMD_RELOAD,    28, 0, ROW_MAIN },
[BTN_NEXTWPN]   = { "NEXT\nWPN",    KIND_WHEEL,   IOSTOUCH_ACT_NEXTWEAPON, 22, 0, ROW_MAIN, IOSTOUCH_WHEEL_HOLD },
[BTN_FLASH]     = { "LIGHT",        KIND_TAP,     IOSTOUCH_ACT_FLASHLIGHT, 22, 0, ROW_MAIN },
[BTN_QSAVE]     = { "SAVE",         KIND_HOLDACT, IOSTOUCH_ACT_QUICKSAVE, 22, 0, ROW_MAIN, IOSTOUCH_SAVE_HOLD },
[BTN_QLOAD]     = { "LOAD",         KIND_HOLDACT, IOSTOUCH_ACT_QUICKLOAD, 22, 0, ROW_MAIN, IOSTOUCH_SAVE_HOLD },
[BTN_MENU]      = { "MENU",         KIND_MENU,    IOSTOUCH_ACT_ESCAPE,    22, 0, ROW_MAIN, IOSTOUCH_MENU_HOLD },
[BTN_CHEAT]     = { "\u03BB",      KIND_CHEAT,   0,                      22, 0, ROW_MAIN, IOSTOUCH_CHEAT_HOLD },
[BTN_CAMERA]    = { "",             KIND_CAMERA,  0,                      22, 0, ROW_MAIN, IOSTOUCH_CAM_HOLD },
[BTN_FREEZE_X]  = { "X",            KIND_TAP,     0,                      22, 0, ROW_FREEZE },
[BTN_TRAY_GYRO] = { "GYRO",         KIND_TRAY,    0,                      20, 0, ROW_TRAY, IOSTOUCH_MENU_HOLD },
[BTN_TRAY_SENS] = { "SENS",         KIND_TRAY,    0,                      20, 0, ROW_TRAY, IOSTOUCH_MENU_HOLD },
[BTN_TRAY_RUN]  = { "RUN",          KIND_TRAY,    0,                      20, 0, ROW_TRAY },
[BTN_TRAY_OPACITY] = { "OPACITY",   KIND_TRAY,    0,                      20, 0, ROW_TRAY, IOSTOUCH_MENU_HOLD },
[BTN_TRAY_FPS]  = { "FPS",          KIND_TRAY,    0,                      20, 0, ROW_TRAY, IOSTOUCH_MENU_HOLD },
[BTN_TRAY_TAPS] = { "TAPS",         KIND_TRAY,    0,                      20, 0, ROW_TRAY },
[BTN_TRAY_CAM]  = { "CAMERA",       KIND_TRAY,    0,                      20, 0, ROW_TRAY, IOSTOUCH_MENU_HOLD },
[BTN_TRAY_CHEAT] = { "CHEAT",       KIND_TRAY,    0,                      20, 0, ROW_TRAY },
[BTN_TRAY_LEVEL] = { "LEVEL",       KIND_LEVEL,   0,                      20, 0, ROW_TRAY, IOSTOUCH_LEVEL_HOLD },
[BTN_TRAY_CTRL] = { "CONTROLS",     KIND_TRAY,    0,                      20, 0, ROW_TRAY },
[BTN_TRAY_KEYS] = { "CONSOLE",      KIND_TRAY,    IOSTOUCH_ACT_CONSOLE,   20, 0, ROW_TRAY },
[BTN_TRAY_GAMES] = { "GAMES",       KIND_TRAY,    0,                      20, 0, ROW_TRAY },
[BTN_GYRO_MODE] = { "MODE",         KIND_TRAY,    0,                      20, 0, ROW_GYRO },
[BTN_GYRO_SENS] = { "SENS",         KIND_TRAY,    0,                      20, 0, ROW_GYRO },
[BTN_CAM_CLEAN] = { "CLEAN",        KIND_TRAY,    IOSTOUCH_PHOTO_CLEAN,   20, 0, ROW_CAM },
[BTN_CAM_HUD]   = { "HUD",          KIND_TRAY,    IOSTOUCH_PHOTO_HUD,     20, 0, ROW_CAM },
[BTN_CAM_BTNS]  = { "HUD+\nBTNS",   KIND_TRAY,    IOSTOUCH_PHOTO_HUDBTNS, 20, 0, ROW_CAM },
[BTN_CAM_SELFIES] = { "SELFIES",    KIND_TRAY,    0,                      20, 0, ROW_CAM },
[BTN_CAM_FREEZE] = { "FREEZE",      KIND_TRAY,    0,                      20, 0, ROW_CAM },
[BTN_CS_BUY]    = { "BUY",          KIND_TAP,     IOSTOUCH_ACT_CS_BUY,    20, 0, ROW_CS },
[BTN_CS_DROP]   = { "DROP",         KIND_TAP,     IOSTOUCH_ACT_CS_DROP,   20, 0, ROW_CS },
[BTN_CS_TEAM]   = { "TEAM",         KIND_TAP,     IOSTOUCH_ACT_CS_TEAM,   20, 0, ROW_CS },
[BTN_CS_SCORE]  = { "SCORE",        KIND_TAP,     0,                      20, 0, ROW_CS },
[BTN_CS_NUMS]   = { "123",          KIND_TAP,     0,                      20, 0, ROW_CS },
[BTN_U1]        = { "U1",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U2]        = { "U2",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U3]        = { "U3",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U4]        = { "U4",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U5]        = { "U5",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U6]        = { "U6",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U7]        = { "U7",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U8]        = { "U8",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U9]        = { "U9",         KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U10]       = { "U10",        KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U11]       = { "U11",        KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_U12]       = { "U12",        KIND_TAP,     IOSTOUCH_ACT_CUSTOM,    22, 0, ROW_MAIN },
[BTN_EDIT_BIND]  = { "BIND",        KIND_TRAY,    0,                      26, 0, ROW_EDIT },
[BTN_EDIT_NEW]   = { "NEW",         KIND_TRAY,    0,                      26, 0, ROW_EDIT },
[BTN_EDIT_AIM]    = { "AIM",         KIND_TRAY,    0,                      26, 0, ROW_EDIT },
[BTN_EDIT_DELETE] = { "DELETE",     KIND_TRAY,    0,                      26, 0, ROW_EDIT },
[BTN_CS_N1]     = { "1",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT1,  19, 0, ROW_CSNUM },
[BTN_CS_N2]     = { "2",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT2,  19, 0, ROW_CSNUM },
[BTN_CS_N3]     = { "3",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT3,  19, 0, ROW_CSNUM },
[BTN_CS_N4]     = { "4",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT4,  19, 0, ROW_CSNUM },
[BTN_CS_N5]     = { "5",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT5,  19, 0, ROW_CSNUM },
[BTN_CS_N6]     = { "6",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT6,  19, 0, ROW_CSNUM },
[BTN_CS_N7]     = { "7",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT7,  19, 0, ROW_CSNUM },
[BTN_CS_N8]     = { "8",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT8,  19, 0, ROW_CSNUM },
[BTN_CS_N9]     = { "9",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT9,  19, 0, ROW_CSNUM },
[BTN_CS_N0]     = { "0",            KIND_TAP,     IOSTOUCH_ACT_CS_SLOT10, 19, 0, ROW_CSNUM },
[BTN_TRAY_EDIT] = { "EDIT",         KIND_TRAY,    0,                      20, 0, ROW_TRAY },
[BTN_EDIT_DONE] = { "DONE",         KIND_TRAY,    0,                      28, 0, ROW_EDIT },
[BTN_EDIT_RESET] = { "RESET",       KIND_TRAY,    0,                      28, 0, ROW_EDIT },
[BTN_EDIT_BIGGER] = { "+",          KIND_TRAY,    0,                      26, 0, ROW_EDIT },
[BTN_EDIT_SMALLER] = { "-",         KIND_TRAY,    0,                      26, 0, ROW_EDIT },
[BTN_TRAY_BHOP] = { "BHOP",         KIND_TRAY,    0,                      20, 0, ROW_TRAY },
[BTN_CS_W_KNIFE]  = { "KNIFE",      KIND_TAP,     IOSTOUCH_ACT_CS_SLOT3,  21, 0, ROW_CS },
[BTN_CS_W_PISTOL] = { "PISTOL",     KIND_TAP,     IOSTOUCH_ACT_CS_SLOT2,  21, 0, ROW_CS },
[BTN_CS_W_RIFLE]  = { "RIFLE",      KIND_TAP,     IOSTOUCH_ACT_CS_SLOT1,  21, 0, ROW_CS },
[BTN_CS_W_GREN]   = { "GREN",       KIND_TAP,     IOSTOUCH_ACT_CS_SLOT4,  21, 0, ROW_CS },
[BTN_CS_W_BOMB]   = { "BOMB",       KIND_TAP,     IOSTOUCH_ACT_CS_SLOT5,  21, 0, ROW_CS },
};

typedef enum { ROLE_NONE, ROLE_STICK, ROLE_LOOK, ROLE_BUTTON, ROLE_IGNORE, ROLE_EDIT, ROLE_EDIT_AIM } role_t;

typedef struct
{
	UITouch *touch;
	role_t role;
	int button;
	CGPoint start, last;
	CFTimeInterval t0;
	int done;     // a hold already fired
	int off;      // slid off its button: no tap, no hold
	CGFloat moved; // farthest it has been from where it went down
	CGPoint off0;  // the editor: where the button's offset stood when the drag began
} slot_t;

// the button editor: a button the player may move (the MENU button stays put,
// the tray hangs from it)
static int Draggable( int i )
{
	int row = buttons[i].row;

	return ( row == ROW_MAIN || row == ROW_CS || row == ROW_CSNUM ) && i != BTN_MENU;
}

// shared with the motion queue
static os_unfair_lock gyro_lock = OS_UNFAIR_LOCK_INIT;
static double gyro_yaw, gyro_pitch, gyro_last_t, gyro_side_q;
static double gyro_smooth[IOSTOUCH_GYRO_SMOOTH_N][2];
static int gyro_smooth_next;

// main thread state
static int gyro_mode = GYRO_OFF, gyro_last_mode = GYRO_TOUCH, gyro_sens_i = 1;
#define LOOK_SENS_DEFAULT 2 // 1x
static int look_sens_i = LOOK_SENS_DEFAULT;
static int max_fps = 60; // FPS held: 60 or 120 frames a second
static void ApplyMaxFps( void );
static int show_fps, show_taps, always_run, swapped, show_cheat, cheat_on, bhop;
static int level_counting, level_index;
static int show_camera = 1, camera_kinds = IOSTOUCH_PHOTO_CLEAN, selfie_shots = 3, freeze_on = 1, cam_row_open;

// the camera: a burst while CAMERA is held, a selfie or cinematic sequence,
// or Action Freeze
enum { SEQ_NONE, SEQ_SELFIE, SEQ_CINEMA };
static int burst_on, burst_count;
static CFTimeInterval burst_next;
static int seq, seq_i, seq_n, seq_phase;
static CFTimeInterval seq_next;
static int freezing;
static int overlay_shown; // in a running game, the controls up

// the weapon wheel
static ios_wheel_item_t wheel_items[IOSTOUCH_WHEEL_MAX];
static int wheel_n, wheel_open, wheel_slide, wheel_pick = -1;
static CGPoint wheel_center, wheel_ref;
static CGFloat wheel_r0, wheel_r1;
static CFTimeInterval level_next, toast_until;
static int levels_open, level_rows, level_now = -1; // LEVEL's list of chapters
static int cheatmenu_open; // CHEAT's menu

static int gyro_running, gyro_was_ok, gyro_last_side;
static CFTimeInterval gyro_turned_round, gyro_last_frame;
static CMMotionManager *motion;
static NSOperationQueue *motion_queue;

static float look_yaw, look_pitch;
static unsigned int held_cmds;
static int actions[IOSTOUCH_MAX_ACTIONS], actions_head, actions_tail;
static int tray_open, gyro_row_open;
static int edit_mode;                // the button editor is on
static int aim_on;                   // the player's own crosshair is on
static CGPoint aim_off;              // how far the player moved it from the middle of the screen
static int edit_sel = -1;            // the button picked in the editor (the + and - buttons size it)
static NSMutableDictionary *user_cmds; // the commands the player set on the ARMOR / AMMO / USER buttons
static NSMutableArray *custom_q;       // commands waiting for the engine to run them
static CGPoint btn_off[BTN_COUNT];  // how far the player has moved each button from its default place
static float btn_scale[BTN_COUNT];  // how much bigger or smaller the player made it (0 = untouched, as 1)

static float BtnScale( int i )
{
	return btn_scale[i] > 0.0f ? btn_scale[i] : 1.0f;
}

// the radius it has now: what a touch has to land on
static CGFloat BtnRadius( int i )
{
	return buttons[i].radius * BtnScale( i );
}
static int cs_nums_open, cs_scores_on; // Counter-Strike: the number row, the scoreboard button
static float ctrl_opacity = 1.0f; // OPACITY: the controls' strength, the tray aside
static int opacity_open;          // its slider is out

static void QueueAction( int action )
{
	int next = ( actions_tail + 1 ) % IOSTOUCH_MAX_ACTIONS;

	if( next == actions_head )
		return;

	actions[actions_tail] = action;
	actions_tail = next;
}

static void Haptic( int selection )
{
	if( selection )
	{
		static UISelectionFeedbackGenerator *sel;
		if( !sel )
			sel = [[UISelectionFeedbackGenerator alloc] init];
		[sel selectionChanged];
	}
	else
	{
		static UIImpactFeedbackGenerator *imp;
		if( !imp )
			imp = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
		[imp impactOccurred];
	}
}

// ---------------------------------------------------------------- gyro aiming
// From the Jedi Knight port: turning is taken about world up ("player space")
// while the screen faces up, smoothed only where slow, with a soft dead zone.

static void GyroSample( double wx, double wy, double wz, double gx, double gy, double gz, NSTimeInterval t )
{
	os_unfair_lock_lock( &gyro_lock );
	double dt = gyro_last_t > 0.0 ? t - gyro_last_t : 0.0;
	double s = gyro_side_q;
	double gn = sqrt( gx * gx + gy * gy + gz * gz );

	gyro_last_t = t;

	if( s != 0.0 && dt > 0.0 && dt <= IOSTOUCH_GYRO_MAX_DT && gn > 0.1 )
	{
		double rx = s * wy, ry = -s * wx, rz = wz;
		double ux = -s * gy / gn, uy = s * gx / gn, uz = -gz / gn;
		double tilt = sqrt( ux * ux + uy * uy );

		if( tilt < 0.5 || uy > -0.5 * tilt )
		{
			double yaw = ry, pitch = rx;

			if( uz >= 0.0 && ( tilt < 0.5 || uy > 0.5 * tilt ))
			{
				double mag = sqrt( ry * ry + rz * rz );
				yaw = uy * ry + uz * rz;
				yaw = copysign( fmin( fabs( yaw ) * IOSTOUCH_GYRO_YAW_RELAX, mag ), yaw );
			}

			yaw *= 180.0 / M_PI;
			pitch *= 180.0 / M_PI;

			double m = sqrt( yaw * yaw + pitch * pitch );
			double direct = ( m - IOSTOUCH_GYRO_SMOOTH * 0.5 ) / ( IOSTOUCH_GYRO_SMOOTH * 0.5 );
			direct = direct < 0.0 ? 0.0 : ( direct > 1.0 ? 1.0 : direct );
			gyro_smooth[gyro_smooth_next][0] = yaw * ( 1.0 - direct );
			gyro_smooth[gyro_smooth_next][1] = pitch * ( 1.0 - direct );
			gyro_smooth_next = ( gyro_smooth_next + 1 ) % IOSTOUCH_GYRO_SMOOTH_N;

			double sum_yaw = 0.0, sum_pitch = 0.0;
			for( int i = 0; i < IOSTOUCH_GYRO_SMOOTH_N; i++ )
			{
				sum_yaw += gyro_smooth[i][0];
				sum_pitch += gyro_smooth[i][1];
			}
			yaw = yaw * direct + sum_yaw / IOSTOUCH_GYRO_SMOOTH_N;
			pitch = pitch * direct + sum_pitch / IOSTOUCH_GYRO_SMOOTH_N;

			m = sqrt( yaw * yaw + pitch * pitch );
			if( m < IOSTOUCH_GYRO_SOFT )
			{
				yaw *= m / IOSTOUCH_GYRO_SOFT;
				pitch *= m / IOSTOUCH_GYRO_SOFT;
			}

			gyro_yaw += yaw * dt;
			gyro_pitch += pitch * dt;
		}
	}
	os_unfair_lock_unlock( &gyro_lock );
}

static void GyroRun( int run )
{
	run = run != 0;
	if( run == gyro_running )
		return;

	gyro_running = run;

	if( !run )
	{
		[motion stopDeviceMotionUpdates];
		return;
	}

	os_unfair_lock_lock( &gyro_lock );
	gyro_last_t = 0.0;
	gyro_yaw = gyro_pitch = 0.0;
	memset( gyro_smooth, 0, sizeof( gyro_smooth ));
	os_unfair_lock_unlock( &gyro_lock );

	motion.deviceMotionUpdateInterval = 1.0 / IOSTOUCH_GYRO_HZ;
	[motion startDeviceMotionUpdatesUsingReferenceFrame:CMAttitudeReferenceFrameXArbitraryZVertical
		toQueue:motion_queue withHandler:^( CMDeviceMotion *dm, NSError *err ) {
		if( !dm || err )
			return;
		GyroSample( dm.rotationRate.x, dm.rotationRate.y, dm.rotationRate.z,
			dm.gravity.x, dm.gravity.y, dm.gravity.z, dm.timestamp );
	}];
}

static void LoadSettings( void )
{
	NSUserDefaults *d = [NSUserDefaults standardUserDefaults];

	if( [d objectForKey:KEY_GYRO_MODE] )
	{
		NSInteger m = [d integerForKey:KEY_GYRO_MODE];
		gyro_mode = ( m >= 0 && m < GYRO_NUM_MODES ) ? (int)m : GYRO_OFF;
	}

	if( [d objectForKey:KEY_GYRO_LAST] )
		gyro_last_mode = [d integerForKey:KEY_GYRO_LAST] == GYRO_ALWAYS ? GYRO_ALWAYS : GYRO_TOUCH;

	if( gyro_mode != GYRO_OFF )
		gyro_last_mode = gyro_mode;

	if( [d objectForKey:KEY_GYRO_SENS] )
	{
		float k = [d floatForKey:KEY_GYRO_SENS];
		for( int i = 0; i < (int)IOSTOUCH_COUNT( gyro_sens ); i++ )
		{
			if( fabsf( gyro_sens[i] - k ) < fabsf( gyro_sens[gyro_sens_i] - k ))
				gyro_sens_i = i;
		}
	}

	if( [d objectForKey:KEY_LOOK_SENS] )
	{
		float k = [d floatForKey:KEY_LOOK_SENS];
		for( int i = 0; i < (int)IOSTOUCH_COUNT( look_sens ); i++ )
		{
			if( fabsf( look_sens[i] - k ) < fabsf( look_sens[look_sens_i] - k ))
				look_sens_i = i;
		}
	}

	show_fps = (int)[d boolForKey:KEY_SHOW_FPS];
	max_fps = [d integerForKey:KEY_MAX_FPS] == 120 ? 120 : 60;
	show_taps = (int)[d boolForKey:KEY_SHOW_TAPS];
	always_run = (int)[d boolForKey:KEY_ALWAYS_RUN];
	show_cheat = (int)[d boolForKey:KEY_SHOW_CHEAT];
	if( [d objectForKey:KEY_OPACITY] )
		ctrl_opacity = MAX( IOSTOUCH_OPACITY_MIN, MIN( 1.0f, [d floatForKey:KEY_OPACITY] ));

	if( [d objectForKey:KEY_SHOW_CAMERA] )
		show_camera = (int)[d boolForKey:KEY_SHOW_CAMERA];
	if( [d objectForKey:KEY_CAMERA_KINDS] )
		camera_kinds = (int)[d integerForKey:KEY_CAMERA_KINDS] & 7;
	if( !camera_kinds )
		camera_kinds = IOSTOUCH_PHOTO_CLEAN;
	if( [d objectForKey:KEY_SELFIES] )
	{
		NSInteger n = [d integerForKey:KEY_SELFIES];
		selfie_shots = n == 1 || n == 5 ? (int)n : 3;
	}
	if( [d objectForKey:KEY_FREEZE] )
		freeze_on = (int)[d boolForKey:KEY_FREEZE];
	swapped = (int)[d boolForKey:KEY_SWAPPED];
	bhop = (int)[d boolForKey:KEY_BHOP];
	{
		NSArray *aa = [d arrayForKey:KEY_AIM];

		aim_on = 0;
		aim_off = CGPointZero;
		if( aa.count == 3 )
		{
			float ax = [aa[1] floatValue], ay = [aa[2] floatValue];

			aim_on = [aa[0] intValue] ? 1 : 0;
			if( fabsf( ax ) < 2000.0f && fabsf( ay ) < 2000.0f )
				aim_off = CGPointMake( ax, ay );
		}
	}
	{
		NSDictionary *u = [d dictionaryForKey:KEY_USER_CMDS];

		[user_cmds release];
		user_cmds = u ? [u mutableCopy] : [[NSMutableDictionary alloc] init];
		if( !custom_q )
			custom_q = [[NSMutableArray alloc] init];
	}

	// where the player has put the buttons
	memset( btn_off, 0, sizeof( btn_off ));
	memset( btn_scale, 0, sizeof( btn_scale ));
	NSDictionary *offs = [d dictionaryForKey:KEY_BTN_OFFSETS];
	for( int i = 0; i < BTN_COUNT; i++ )
	{
		NSArray *a;

		if( !Draggable( i ))
			continue;

		a = offs[[NSString stringWithUTF8String:buttons[i].label]];
		if( [a isKindOfClass:[NSArray class]] && a.count >= 2 )
		{
			float x = [a[0] floatValue], y = [a[1] floatValue];

			if( fabsf( x ) < 4000.0f && fabsf( y ) < 4000.0f )
				btn_off[i] = CGPointMake( x, y );

			if( a.count >= 3 )
			{
				float sc = [a[2] floatValue];

				if( sc >= 0.5f && sc <= 2.5f )
					btn_scale[i] = sc;
			}
		}
	}
}

static void SaveOffsets( void )
{
	NSMutableDictionary *offs = [NSMutableDictionary dictionary];

	for( int i = 0; i < BTN_COUNT; i++ )
	{
		if( Draggable( i ) && ( btn_off[i].x != 0 || btn_off[i].y != 0 || BtnScale( i ) != 1.0f ))
			offs[[NSString stringWithUTF8String:buttons[i].label]] = @[ @( btn_off[i].x ), @( btn_off[i].y ), @( BtnScale( i )) ];
	}

	[[NSUserDefaults standardUserDefaults] setObject:offs forKey:KEY_BTN_OFFSETS];
}

// a button the player made: [ name, commands ] under its slot's label, or nothing
static NSArray *UserEntry( int i )
{
	NSArray *a = user_cmds[[NSString stringWithUTF8String:buttons[i].label]];

	return ( [a isKindOfClass:[NSArray class]] && a.count == 2 ) ? a : nil;
}

static int IsUserButton( int i )
{
	return i >= BTN_U1 && i <= BTN_U12;
}

static int UserExists( int i )
{
	return IsUserButton( i ) && UserEntry( i ) != nil;
}

static NSString *UserName( int i )
{
	NSArray *a = UserEntry( i );

	return a ? a[0] : @"";
}

static NSString *UserCommand( int i )
{
	NSArray *a = UserEntry( i );

	return a ? a[1] : @"";
}

static void SaveAim( void )
{
	[[NSUserDefaults standardUserDefaults] setObject:@[ @( aim_on ), @( aim_off.x ), @( aim_off.y ) ] forKey:KEY_AIM];
}

static void SaveUserCmds( void )
{
	[[NSUserDefaults standardUserDefaults] setObject:user_cmds forKey:KEY_USER_CMDS];
}

static void SaveGyro( void )
{
	NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
	[d setInteger:gyro_mode forKey:KEY_GYRO_MODE];
	[d setInteger:gyro_last_mode forKey:KEY_GYRO_LAST];
	[d setFloat:gyro_sens[gyro_sens_i] forKey:KEY_GYRO_SENS];
}

// ---------------------------------------------------------------- the overlay

// LEVEL's list of chapters sits on this, which keeps the touches on it
// (UIKit would hand those the list doesn't take on up to the overlay, which
// takes them for touches outside it and closes the list)
@interface IOSLevelPanel : UIView
@end

@implementation IOSLevelPanel
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {}
@end

@interface IOSTouchOverlay : UIView <UITableViewDataSource, UITableViewDelegate>
{
@public
	UIView *btn_views[BTN_COUNT];
	UILabel *btn_labels[BTN_COUNT];
	CAShapeLayer *btn_rings[BTN_COUNT];
	CGPoint btn_pos[BTN_COUNT];  // where each button is (its default place and the player's move)
	CGPoint btn_base[BTN_COUNT]; // its default place
	int btn_shown[BTN_COUNT];
	int btn_lit[BTN_COUNT];      // a switch that is on

	UIView *stick_ring, *stick_knob, *run_marker;
	UIView *opacity_panel;       // OPACITY's slider, under the tray
	UISlider *opacity_slider;
	UILabel *tray_version;       // the build stamp, under the middle of the tray
	UIView *aim_view;            // the player's own crosshair
	UILabel *fps_label;          // the FPS readout (the tray's FPS), under SAVE and LOAD
	int fps_label_shown;         // the number it says (-1: none yet)
	CAShapeLayer *run_chevrons, *run_link;
	int run_lit;                 // what run_marker shows (-1: not yet set)
	UILabel *toast;
	UIView *flash;
	UIView *wheel;               // the weapon wheel, made each time it opens
	UILabel *wheel_title, *wheel_ammo;
	UIImageView *wheel_big;              // the picked weapon's icon, in the middle
	CAShapeLayer *wheel_slices[IOSTOUCH_WHEEL_MAX];
	UIView *wheel_cells[IOSTOUCH_WHEEL_MAX];
	NSMutableDictionary *icon_cache;

	// CHEAT's menu, made the first time it opens
	IOSLevelPanel *cheat_panel;
	UIButton *cheat_rows[4];

	// LEVEL's list of chapters, made the first time it opens
	IOSLevelPanel *level_panel;
	UILabel *level_title;
	UIButton *level_close;
	UITableView *level_table;

	// LIGHT: the game's flashlight picture, filled to the battery, the
	// beam lit while it's on
	UIView *flash_group;
	UIImageView *flash_empty, *flash_full, *flash_beam;
	CAShapeLayer *flash_mask;
	int flash_shown_on, flash_shown_bat;
	CGPoint stick_center;
	CGFloat run_dist;            // 0: no marker
	int running;

	slot_t slots[IOSTOUCH_MAX_TOUCHES];
	CGRect laid_out_for;
	UIEdgeInsets laid_out_insets;
	int laid_out_swapped;
}
- (UIEdgeInsets)insets;
- (void)layoutButtons;
- (void)releaseAll;
- (void)updateHolds;
- (int)gyroThumbDown;
- (int)savePending;
- (void)countFrame:(CFTimeInterval)now restart:(int)restart;
- (void)showToast:(NSString *)text;
- (void)setCheat:(int)on;
- (void)confirmGames;
- (void)closeConsole;
- (void)updateShown;
- (void)updateLabels;
- (void)updateAim;
- (void)flash:(int)burst;
- (void)endCamera;
- (void)closeWheel:(int)select;
- (void)openLevels;
- (void)closeLevels;
- (void)placeLevelPanel;
- (void)placeCheatMenu;
- (void)updateCheatMenu;
- (void)openCheatMenu;
- (void)closeCheatMenu;
@end

static UIView *MakeCircle( CGFloat radius, CGFloat alpha )
{
	UIView *v = [[UIView alloc] initWithFrame:CGRectMake( 0, 0, radius * 2, radius * 2 )];
	v.backgroundColor = [UIColor colorWithWhite:1.0 alpha:alpha];
	v.layer.cornerRadius = radius;
	v.layer.borderWidth = 1.5;
	v.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.45].CGColor;
	v.userInteractionEnabled = NO;
	return v;
}

static CGFloat FontSize( const char *label, CGFloat radius )
{
	if( strchr( label, '\n' ))
		return radius >= 28 ? 10 : 9;
	if( strlen( label ) > 6 )
		return 8;
	return radius >= 40 ? 16 : ( radius >= 25 ? 13 : 10 );
}

static CAShapeLayer *MakeHoldRing( CGFloat r )
{
	CAShapeLayer *ring = [CAShapeLayer layer];
	ring.frame = CGRectMake( 0, 0, r * 2, r * 2 );
	ring.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake( r, r ) radius:r - 2.5
		startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES].CGPath;
	ring.fillColor = [UIColor clearColor].CGColor;
	ring.strokeColor = [UIColor colorWithRed:0.47 green:0.78 blue:1.0 alpha:0.95].CGColor;
	ring.lineWidth = 3.0;
	ring.strokeEnd = 0.0;
	return ring;
}

static CGFloat Dist( CGPoint a, CGPoint b )
{
	return hypot( a.x - b.x, a.y - b.y );
}

// a button's look idle or pressed: the controls, MENU among them, at
// OPACITY's strength (at least its lowest, so MENU can always be found), the
// tray at full
static CGFloat ButtonAlpha( int i, int on )
{
	CGFloat a = on ? 1.0 : IOSTOUCH_IDLE_ALPHA;

	if( buttons[i].row == ROW_MAIN || buttons[i].row == ROW_CS || buttons[i].row == ROW_CSNUM )
		a *= ctrl_opacity;
	return a;
}

@implementation IOSTouchOverlay

- (instancetype)initWithFrame:(CGRect)frame
{
	self = [super initWithFrame:frame];
	if( !self )
		return nil;

	self.multipleTouchEnabled = YES;
	self.backgroundColor = [UIColor clearColor];
	self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

	for( int i = 0; i < BTN_COUNT; i++ )
	{
		const button_def_t *b = &buttons[i];
		UIView *v = MakeCircle( b->radius, 0.15 );
		UILabel *l = [[UILabel alloc] initWithFrame:v.bounds];

		l.text = @( b->label );
		l.numberOfLines = 2;
		l.textAlignment = NSTextAlignmentCenter;
		l.textColor = [UIColor whiteColor];
		l.font = [UIFont boldSystemFontOfSize:FontSize( b->label, b->radius )];
		l.adjustsFontSizeToFitWidth = YES;
		l.minimumScaleFactor = 0.6;
		[v addSubview:l];

		if( b->kind == KIND_HOLDACT || b->kind == KIND_MENU || b->hold > 0 || i == BTN_JUMP || i == BTN_USE )
		{
			btn_rings[i] = [MakeHoldRing( b->radius ) retain];
			[v.layer addSublayer:btn_rings[i]];
		}

		v.alpha = ButtonAlpha( i, 0 );
		btn_views[i] = v;
		btn_labels[i] = l;
		[self addSubview:v];
	}


	toast = [[UILabel alloc] init];
	toast.textAlignment = NSTextAlignmentCenter;
	toast.textColor = [UIColor whiteColor];
	toast.font = [UIFont boldSystemFontOfSize:14];
	toast.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
	toast.layer.cornerRadius = 8;
	toast.layer.masksToBounds = YES;
	toast.hidden = YES;
	[self addSubview:toast];

	// PHOTO: a camera; CHEAT: the lambda, big
	if( @available( iOS 13.0, * ))
	{
		UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightSemibold];
		UIImageView *cam = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"camera.fill" withConfiguration:cfg]];
		cam.tintColor = [UIColor whiteColor];
		cam.contentMode = UIViewContentModeCenter;
		cam.frame = btn_views[BTN_CAMERA].bounds;
		[btn_views[BTN_CAMERA] addSubview:cam];
	}
	else btn_labels[BTN_CAMERA].text = @"PHOTO";

	btn_labels[BTN_CHEAT].font = [UIFont systemFontOfSize:26 weight:UIFontWeightHeavy];
	icon_cache = [[NSMutableDictionary alloc] init];

	flash = [[UIView alloc] initWithFrame:self.bounds];
	flash.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	flash.backgroundColor = [UIColor whiteColor];
	flash.userInteractionEnabled = NO;
	flash.alpha = 0.0;
	[self addSubview:flash];

	stick_ring = MakeCircle( IOSTOUCH_STICK_RADIUS, 0.08 );
	stick_knob = MakeCircle( IOSTOUCH_STICK_KNOB, 0.30 );
	// The run marker, as in the Jedi Knight port: a small circle in the
	// buttons' style with two chevrons in it, joined to the stick's ring by
	// a line; the knob sits on it while running and it lights up blue
	{
		const CGFloat rr = IOSTOUCH_RUN_R;
		UIBezierPath *chev = [UIBezierPath bezierPath];

		run_marker = MakeCircle( rr, 0.0 );
		run_chevrons = [[CAShapeLayer layer] retain];
		run_chevrons.frame = CGRectMake( 0, 0, rr * 2, rr * 2 );
		for( int i = 0; i < 2; i++ )
		{
			// two chevrons, 12 pt wide, 5.5 pt apart, centred
			CGFloat tip = rr - 5.5 + 5.5 * i;
			[chev moveToPoint:CGPointMake( rr - 6.0, tip + 5.0 )];
			[chev addLineToPoint:CGPointMake( rr, tip )];
			[chev addLineToPoint:CGPointMake( rr + 6.0, tip + 5.0 )];
		}
		run_chevrons.path = chev.CGPath;
		run_chevrons.lineWidth = 2.0;
		run_chevrons.lineCap = kCALineCapRound;
		run_chevrons.lineJoin = kCALineJoinRound;
		run_chevrons.fillColor = [UIColor clearColor].CGColor;
		[run_marker.layer addSublayer:run_chevrons];
	}

	run_link = [[CAShapeLayer layer] retain];
	run_link.lineWidth = 1.5;
	run_link.lineCap = kCALineCapRound;
	run_link.fillColor = [UIColor clearColor].CGColor;
	[self.layer addSublayer:run_link];
	run_lit = -1;

	[self addSubview:stick_ring];
	[self addSubview:run_marker];
	[self addSubview:stick_knob];
	stick_ring.hidden = stick_knob.hidden = run_marker.hidden = YES;
	run_link.hidden = YES;
	stick_ring.alpha = stick_knob.alpha = ctrl_opacity;
	[self setRunLit:0];

	// OPACITY's slider: dark glass round a slider
	opacity_panel = [[UIView alloc] initWithFrame:CGRectMake( 0, 0, 240, 44 )];
	opacity_panel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
	opacity_panel.layer.cornerRadius = 22;
	opacity_panel.layer.borderWidth = 1;
	opacity_panel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.3].CGColor;
	opacity_panel.hidden = YES;

	opacity_slider = [[UISlider alloc] initWithFrame:CGRectMake( 16, 7, 208, 30 )];
	opacity_slider.minimumValue = IOSTOUCH_OPACITY_MIN;
	opacity_slider.maximumValue = 1.0;
	opacity_slider.value = ctrl_opacity;
	opacity_slider.minimumTrackTintColor = [UIColor colorWithRed:0.47 green:0.78 blue:1.0 alpha:0.95];
	[opacity_slider addTarget:self action:@selector( opacitySlid: ) forControlEvents:UIControlEventValueChanged];
	[opacity_slider addTarget:self action:@selector( opacityLifted: ) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
	[opacity_panel addSubview:opacity_slider];
	[self addSubview:opacity_panel];

	// the build stamp, "build 80 · Nov 9". Just text: touches go past it.
	tray_version = [[UILabel alloc] init];
	tray_version.text = IOS_BuildStamp();
	tray_version.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
	tray_version.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
	tray_version.userInteractionEnabled = NO;
	tray_version.hidden = YES;
	[self addSubview:tray_version];

	// the FPS readout: just text, touches go past it
	fps_label = [[UILabel alloc] initWithFrame:CGRectMake( 0, 0, IOSTOUCH_FPS_W, IOSTOUCH_FPS_H )];
	fps_label.textAlignment = NSTextAlignmentCenter;
	fps_label.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
	fps_label.textColor = [UIColor colorWithWhite:1.0 alpha:0.85];
	fps_label.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.3];
	fps_label.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.8];
	fps_label.shadowOffset = CGSizeMake( 0, 1 );
	fps_label.layer.cornerRadius = IOSTOUCH_FPS_H * 0.5;
	fps_label.clipsToBounds = YES;
	fps_label.userInteractionEnabled = NO;
	fps_label.text = @"-- FPS";
	fps_label_shown = -1;
	fps_label.hidden = YES;
	[self addSubview:fps_label];

	// the player's own crosshair: where the player put it (EDIT), whatever the game draws
	aim_view = [[UIView alloc] initWithFrame:CGRectMake( 0, 0, IOSTOUCH_AIM_SIZE, IOSTOUCH_AIM_SIZE )];
	aim_view.userInteractionEnabled = NO;
	aim_view.backgroundColor = [UIColor clearColor];
	aim_view.hidden = YES;
	for( int pass = 0; pass < 2; pass++ )
	{
		CAShapeLayer *l = [CAShapeLayer layer];
		UIBezierPath *path = [UIBezierPath bezierPath];
		CGFloat c = IOSTOUCH_AIM_SIZE * 0.5, gap = 3.0, len = 9.0;

		[path moveToPoint:CGPointMake( c - gap - len, c )];
		[path addLineToPoint:CGPointMake( c - gap, c )];
		[path moveToPoint:CGPointMake( c + gap, c )];
		[path addLineToPoint:CGPointMake( c + gap + len, c )];
		[path moveToPoint:CGPointMake( c, c - gap - len )];
		[path addLineToPoint:CGPointMake( c, c - gap )];
		[path moveToPoint:CGPointMake( c, c + gap )];
		[path addLineToPoint:CGPointMake( c, c + gap + len )];
		l.path = path.CGPath;
		l.fillColor = nil;
		l.lineWidth = pass == 0 ? 4.0 : 2.0;
		l.strokeColor = ( pass == 0 ? [UIColor colorWithWhite:0.0 alpha:0.75] : [UIColor colorWithRed:0.25 green:1.0 blue:0.25 alpha:1.0] ).CGColor;
		[aim_view.layer addSublayer:l];
	}
	[self addSubview:aim_view];

	return self;
}

- (UIEdgeInsets)insets
{
	UIEdgeInsets in = UIEdgeInsetsZero;

	if( @available( iOS 11.0, * ))
		in = self.safeAreaInsets;

	in.left = MAX( in.left, IOSTOUCH_MIN_INSET );
	in.right = MAX( in.right, IOSTOUCH_MIN_INSET );
	in.top = MAX( in.top, IOSTOUCH_MIN_INSET );
	in.bottom = MAX( in.bottom, IOSTOUCH_MIN_INSET );
	return in;
}

- (CGFloat)topRowY
{
	return [self insets].top + IOSTOUCH_TOP_ROW;
}

- (void)place:(int)i at:(CGPoint)p
{
	btn_base[i] = p;
	p.x += btn_off[i].x;
	p.y += btn_off[i].y;
	btn_pos[i] = p;
	btn_views[i].transform = CGAffineTransformMakeScale( BtnScale( i ), BtnScale( i ));
	btn_views[i].center = p;
}

// the crosshair: in the middle of the screen, plus the player's move; a ring round it
// while the buttons are being edited, so it can be taken and dragged
- (void)updateAim
{
	CGSize sz = self.bounds.size;

	aim_view.center = CGPointMake( sz.width * 0.5 + aim_off.x, sz.height * 0.5 + aim_off.y );
	aim_view.hidden = !aim_on;
	aim_view.layer.cornerRadius = IOSTOUCH_AIM_SIZE * 0.5;
	aim_view.layer.borderWidth = ( edit_mode && aim_on ) ? 1.0 : 0.0;
	aim_view.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.7].CGColor;
}

- (void)updateLabels
{
	[self updateAim];

	static const char *modes[GYRO_NUM_MODES] = { "OFF", "TOUCH", "ALWAYS" };

	btn_labels[BTN_TRAY_GYRO].text = [NSString stringWithFormat:@"GYRO\n%s", modes[gyro_mode]];
	btn_labels[BTN_TRAY_SENS].text = [NSString stringWithFormat:@"SENS\n%gx", look_sens[look_sens_i]];
	btn_labels[BTN_TRAY_OPACITY].text = [NSString stringWithFormat:@"OPACITY\n%d%%", (int)lroundf( ctrl_opacity * 100.0f )];
	btn_lit[BTN_TRAY_OPACITY] = opacity_open;
	btn_labels[BTN_TRAY_CTRL].text = swapped ? @"CTRL\nSWAP" : @"CTRL\nNORMAL";
	btn_labels[BTN_GYRO_MODE].text = [NSString stringWithFormat:@"MODE\n%s", modes[gyro_last_mode]];
	btn_labels[BTN_GYRO_SENS].text = [NSString stringWithFormat:@"GYRO\n%gx", gyro_sens[gyro_sens_i]];

	btn_lit[BTN_TRAY_GYRO] = gyro_mode != GYRO_OFF;
	btn_lit[BTN_TRAY_FPS] = show_fps;
	btn_labels[BTN_TRAY_FPS].text = [NSString stringWithFormat:@"FPS\n%d", max_fps];
	btn_lit[BTN_TRAY_TAPS] = show_taps;
	btn_lit[BTN_TRAY_RUN] = always_run;
	btn_lit[BTN_TRAY_CTRL] = swapped;
	for( int k = 0; k < 12; k++ )
		btn_labels[BTN_U1 + k].text = UserExists( BTN_U1 + k ) ? UserName( BTN_U1 + k ) : @"";
	btn_labels[BTN_TRAY_BHOP].text = bhop ? @"BHOP\nON" : @"BHOP\nOFF";
	btn_lit[BTN_TRAY_BHOP] = bhop;
	btn_labels[BTN_EDIT_AIM].text = aim_on ? @"AIM\nON" : @"AIM\nOFF";
	btn_lit[BTN_EDIT_AIM] = aim_on;
	btn_lit[BTN_TRAY_CHEAT] = show_cheat;
	btn_lit[BTN_TRAY_CAM] = show_camera;
	btn_lit[BTN_CAM_CLEAN] = ( camera_kinds & IOSTOUCH_PHOTO_CLEAN ) != 0;
	btn_lit[BTN_CAM_HUD] = ( camera_kinds & IOSTOUCH_PHOTO_HUD ) != 0;
	btn_lit[BTN_CAM_BTNS] = ( camera_kinds & IOSTOUCH_PHOTO_HUDBTNS ) != 0;
	btn_lit[BTN_CAM_FREEZE] = freeze_on;
	btn_labels[BTN_CAM_SELFIES].text = [NSString stringWithFormat:@"SELFIES\n%d", selfie_shots];
	btn_labels[BTN_CAM_FREEZE].text = freeze_on ? @"FREEZE\nON" : @"FREEZE\nOFF";
	btn_lit[BTN_CHEAT] = cheat_on;
	btn_lit[BTN_CS_SCORE] = cs_scores_on;
	btn_lit[BTN_CS_NUMS] = cs_nums_open;

	if( cheatmenu_open )
		[self updateCheatMenu];

	// CHEAT: gold while the cheat is on
	btn_views[BTN_CHEAT].layer.borderColor = cheat_on ?
		[UIColor colorWithRed:1.0 green:0.8 blue:0.2 alpha:1.0].CGColor : [UIColor colorWithWhite:0.6 alpha:0.6].CGColor;
	btn_labels[BTN_CHEAT].textColor = cheat_on ? [UIColor colorWithRed:1.0 green:0.85 blue:0.3 alpha:1.0] : [UIColor colorWithWhite:0.7 alpha:1.0];
	btn_views[BTN_CHEAT].layer.borderWidth = cheat_on ? 2.5 : 1.5;
	btn_views[BTN_CHEAT].layer.shadowColor = [UIColor colorWithRed:1.0 green:0.75 blue:0.1 alpha:1.0].CGColor;
	btn_views[BTN_CHEAT].layer.shadowRadius = 6;
	btn_views[BTN_CHEAT].layer.shadowOffset = CGSizeZero;
	btn_views[BTN_CHEAT].layer.shadowOpacity = cheat_on ? 0.9 : 0.0;

	for( int i = 0; i < BTN_COUNT; i++ )
	{
		if( i == BTN_CHEAT || ( i == BTN_FLASH && flash_group ))
			continue;

		btn_views[i].layer.borderColor = ( btn_lit[i] || ( edit_mode && i == edit_sel )) ?
			[UIColor colorWithRed:0.47 green:0.78 blue:1.0 alpha:0.95].CGColor :
			[UIColor colorWithWhite:1.0 alpha:0.45].CGColor;
	}
}

- (void)layoutButtons
{
	CGSize size = self.bounds.size;
	UIEdgeInsets in = [self insets];
	CGFloat right = size.width - in.right;
	CGFloat bottom = size.height - in.bottom;
	CGFloat top = [self topRowY];
	CGPoint fire;

	fire.x = right - ( in.right < 20 ? 100 : 76 );
	fire.y = bottom - 58;

	// the arc round FIRE: DUCK left, USE up-left, JUMP up
	static const int arc[] = { BTN_DUCK, BTN_USE, BTN_JUMP };
	static const CGFloat arc_deg[] = { 180, 135, 90 };

	[self place:BTN_FIRE at:fire];
	for( int i = 0; i < 3; i++ )
	{
		CGFloat a = arc_deg[i] * M_PI / 180.0;
		[self place:arc[i] at:CGPointMake( fire.x + IOSTOUCH_ARC_RADIUS * cos( a ), fire.y - IOSTOUCH_ARC_RADIUS * sin( a ))];
	}

	// ALT up and to the right of FIRE, RELOAD up and to the right of JUMP,
	// each a cluster gap clear and kept on screen
	CGFloat d = buttons[BTN_FIRE].radius + IOSTOUCH_CLUSTER_GAP + buttons[BTN_ALT].radius;
	CGPoint p = CGPointMake( fire.x + d * cos( 40 * M_PI / 180 ), fire.y - d * sin( 40 * M_PI / 180 ));
	p.x = MIN( p.x, right - buttons[BTN_ALT].radius );
	[self place:BTN_ALT at:p];

	CGPoint jump = btn_base[BTN_JUMP];
	d = buttons[BTN_JUMP].radius + IOSTOUCH_CLUSTER_GAP + buttons[BTN_RELOAD].radius;
	p = CGPointMake( jump.x + d * cos( 30 * M_PI / 180 ), jump.y - d * sin( 30 * M_PI / 180 ));
	p.x = MIN( p.x, right - buttons[BTN_RELOAD].radius );
	p.y = MAX( p.y, top + 22 + IOSTOUCH_CLUSTER_GAP * 0.5 + buttons[BTN_RELOAD].radius );
	[self place:BTN_RELOAD at:p];

	// CONTROLS: SWAPPED mirrors the cluster to the left
	if( swapped )
	{
		static const int cluster[] = { BTN_FIRE, BTN_ALT, BTN_DUCK, BTN_USE, BTN_JUMP, BTN_RELOAD };
		for( int i = 0; i < (int)IOSTOUCH_COUNT( cluster ); i++ )
			[self place:cluster[i] at:CGPointMake( size.width - btn_base[cluster[i]].x, btn_base[cluster[i]].y )];
	}

	// the top row
	[self place:BTN_NEXTWPN at:CGPointMake( in.left + 24, top )];
	[self place:BTN_FLASH at:CGPointMake( in.left + 84, top )];
	[self place:BTN_QSAVE at:CGPointMake( right - 156, top )];
	[self place:BTN_QLOAD at:CGPointMake( right - 90, top )];
	[self place:BTN_MENU at:CGPointMake( right - 24, top )];
	[self place:BTN_CAMERA at:CGPointMake( size.width * 0.5, top )];
	[self place:BTN_FREEZE_X at:CGPointMake( right - 24, top )];
	// Counter-Strike: a second row under NEXT WPN and LIGHT, the number row under it
	{
		static const int cs_row[] = { BTN_CS_BUY, BTN_CS_DROP, BTN_CS_TEAM, BTN_CS_SCORE, BTN_CS_NUMS };
		static const int cs_nums[] = { BTN_CS_N1, BTN_CS_N2, BTN_CS_N3, BTN_CS_N4, BTN_CS_N5, BTN_CS_N6, BTN_CS_N7, BTN_CS_N8, BTN_CS_N9, BTN_CS_N0 };
		CGFloat y2 = top + 50, y3 = top + 98;

		for( int i = 0; i < (int)IOSTOUCH_COUNT( cs_row ); i++ )
			[self place:cs_row[i] at:CGPointMake( in.left + 24 + i * 46, y2 )];
		for( int i = 0; i < (int)IOSTOUCH_COUNT( cs_nums ); i++ )
			[self place:cs_nums[i] at:CGPointMake( in.left + 24 + i * 44, y3 )];

		// the player's own buttons start in rows under the number row
		for( int k = 0; k < 12; k++ )
			[self place:BTN_U1 + k at:CGPointMake( in.left + 24 + ( k % 6 ) * 46, top + 150 + ( k / 6 ) * 46 )];

		// the weapon kinds, in a column down the right edge, under MENU
		{
			static const int cs_weap[] = { BTN_CS_W_KNIFE, BTN_CS_W_PISTOL, BTN_CS_W_RIFLE, BTN_CS_W_GREN, BTN_CS_W_BOMB };

			for( int i = 0; i < (int)IOSTOUCH_COUNT( cs_weap ); i++ )
				[self place:cs_weap[i] at:CGPointMake( size.width - in.right - 24, top + 76 + i * 50 )];
		}
	}
	// CHEAT between the middle of the top row (CAMERA's place) and SAVE
	[self place:BTN_CHEAT at:CGPointMake(( size.width * 0.5 + btn_base[BTN_QSAVE].x ) * 0.5, top )];
	// the button editor's DONE and RESET, in the middle
	// (lower than the middle: the crosshair sits there, to be dragged)
	CGFloat ecy = size.height * 0.5 + 90;
	[self place:BTN_EDIT_DONE at:CGPointMake( size.width * 0.5 - 44, ecy )];
	[self place:BTN_EDIT_RESET at:CGPointMake( size.width * 0.5 + 44, ecy )];
	[self place:BTN_EDIT_SMALLER at:CGPointMake( size.width * 0.5 - 44, ecy - 68 )];
	[self place:BTN_EDIT_BIGGER at:CGPointMake( size.width * 0.5 + 44, ecy - 68 )];
	[self place:BTN_EDIT_NEW at:CGPointMake( size.width * 0.5 - 88, ecy + 68 )];
	[self place:BTN_EDIT_BIND at:CGPointMake( size.width * 0.5, ecy + 68 )];
	[self place:BTN_EDIT_DELETE at:CGPointMake( size.width * 0.5 + 88, ecy + 68 )];
	[self place:BTN_EDIT_AIM at:CGPointMake( size.width * 0.5, ecy - 136 )];
	[self updateAim];
	// the FPS readout under SAVE and LOAD, clear of the corner (the open
	// tray lies over this spot, so it hides while the tray is open)
	fps_label.center = CGPointMake(( btn_pos[BTN_QSAVE].x + btn_pos[BTN_QLOAD].x ) * 0.5,
		top + buttons[BTN_QSAVE].radius + 8 + IOSTOUCH_FPS_H * 0.5 );

	toast.frame = CGRectMake( 0, 0, MIN( 360, size.width - 2 * ( in.left + 140 )), 28 );
	toast.center = CGPointMake( size.width * 0.5, top + IOSTOUCH_TRAY_DROP * 2 + 10 );

	laid_out_for = self.bounds;
	laid_out_insets = in;
	if( levels_open )
		[self placeLevelPanel];
	if( cheatmenu_open )
		[self placeCheatMenu];
	laid_out_swapped = swapped;
	[self updateShown];
	[self updateLabels];
}

- (void)updateShown
{
	static const int tray[] = { BTN_TRAY_GYRO, BTN_TRAY_SENS, BTN_TRAY_RUN, BTN_TRAY_OPACITY, BTN_TRAY_FPS, BTN_TRAY_CAM, BTN_TRAY_CHEAT, BTN_TRAY_LEVEL, BTN_TRAY_CTRL, BTN_TRAY_EDIT, BTN_TRAY_BHOP, BTN_TRAY_KEYS, BTN_TRAY_GAMES };
	static const int camrow[] = { BTN_CAM_CLEAN, BTN_CAM_HUD, BTN_CAM_BTNS, BTN_CAM_SELFIES, BTN_CAM_FREEZE };
	CGFloat top = [self topRowY];
	int n = 0;

	for( int i = 0; i < BTN_COUNT; i++ )
	{
		int row = buttons[i].row;
		btn_shown[i] = row == ROW_MAIN || ( row == ROW_TRAY && tray_open ) || ( row == ROW_GYRO && tray_open && gyro_row_open )
			|| ( row == ROW_CAM && tray_open && cam_row_open );

		if( i == BTN_CAMERA && !show_camera )
			btn_shown[i] = 0;

		// the player's own: only those that have been made
		if( IsUserButton( i ) && !UserExists( i ))
			btn_shown[i] = 0;

		// Counter-Strike: its own buttons, and no SAVE / LOAD (no saving in a network game) and no NEXT WPN wheel (the weapon buttons replace it)
		{
			int cs = IOS_IsCounterStrike( );

			if( row == ROW_CS )
				btn_shown[i] = cs && !tray_open;
			else if( row == ROW_CSNUM )
				btn_shown[i] = cs && !tray_open && cs_nums_open;
			else if( cs && ( i == BTN_QSAVE || i == BTN_QLOAD || i == BTN_NEXTWPN ))
				btn_shown[i] = 0;
		}

		// the button editor: every CS button out to be moved, and DONE / RESET
		if( row == ROW_EDIT )
			btn_shown[i] = edit_mode;
		else if( edit_mode && ( row == ROW_CS || row == ROW_CSNUM ))
			btn_shown[i] = IOS_IsCounterStrike( );

		// a camera sequence shows nothing; Action Freeze only CAMERA and X
		if( seq != SEQ_NONE )
			btn_shown[i] = 0;
		else if( freezing )
			btn_shown[i] = i == BTN_CAMERA || i == BTN_FREEZE_X;
		else if( row == ROW_FREEZE )
			btn_shown[i] = 0;

		// no gyro on this device: no gyro buttons
		if(( i == BTN_TRAY_GYRO || row == ROW_GYRO ) && !motion.deviceMotionAvailable )
			btn_shown[i] = 0;

		if( i == BTN_CHEAT && !show_cheat )
			btn_shown[i] = 0;

		// TAPS stays off the tray (console: ios_taps)
		if( i == BTN_TRAY_TAPS )
			btn_shown[i] = 0;

		// LEVEL only while the cheat is on, in single player
		if( i == BTN_TRAY_LEVEL && ( !cheat_on || IOS_LevelCount( ) <= 0 ))
			btn_shown[i] = 0;

		btn_views[i].hidden = !btn_shown[i];
	}

	// MENU's tray, the buttons shown in it ending under MENU, and the gyro
	// options under its GYRO
	for( int i = 0; i < (int)IOSTOUCH_COUNT( tray ); i++ )
		n += btn_shown[tray[i]] || !tray_open;

	CGFloat x = btn_pos[BTN_MENU].x - ( n - 1 ) * IOSTOUCH_TRAY_STEP;
	for( int i = 0; i < (int)IOSTOUCH_COUNT( tray ); i++ )
	{
		if( tray_open && !btn_shown[tray[i]] )
			continue;

		[self place:tray[i] at:CGPointMake( x, top + IOSTOUCH_TRAY_DROP )];
		x += IOSTOUCH_TRAY_STEP;
	}

	// the camera options, ending under the tray's CAMERA
	x = btn_pos[BTN_TRAY_CAM].x - ( IOSTOUCH_COUNT( camrow ) - 1 ) * IOSTOUCH_TRAY_STEP;
	for( int i = 0; i < (int)IOSTOUCH_COUNT( camrow ); i++ )
		[self place:camrow[i] at:CGPointMake( MAX( x + i * IOSTOUCH_TRAY_STEP, [self insets].left + 24 + i * IOSTOUCH_TRAY_STEP ), top + 2 * IOSTOUCH_TRAY_DROP )];

	[self place:BTN_GYRO_MODE at:CGPointMake( btn_pos[BTN_TRAY_GYRO].x, top + 2 * IOSTOUCH_TRAY_DROP )];
	[self place:BTN_GYRO_SENS at:CGPointMake( btn_pos[BTN_TRAY_GYRO].x + IOSTOUCH_TRAY_STEP, top + 2 * IOSTOUCH_TRAY_DROP )];

	// OPACITY's slider under it, kept on screen
	opacity_open = opacity_open && tray_open && btn_shown[BTN_TRAY_OPACITY];
	opacity_panel.hidden = !opacity_open;
	if( opacity_open )
	{
		CGFloat w = opacity_panel.bounds.size.width;
		CGFloat cx = MIN( MAX( btn_pos[BTN_TRAY_OPACITY].x, [self insets].left + w / 2 + 8 ),
			self.bounds.size.width - [self insets].right - w / 2 - 8 );
		opacity_panel.center = CGPointMake( cx, top + 2 * IOSTOUCH_TRAY_DROP );
		opacity_slider.value = ctrl_opacity;
	}

	fps_label.hidden = !show_fps || tray_open || seq != SEQ_NONE || freezing;

	// the build stamp, centred under the tray's shown buttons
	tray_version.hidden = !tray_open || seq != SEQ_NONE || freezing;
	// and which graphics draw: "build 82 · Nov 10 · Metal" (OpenGL ES 3 on
	// ANGLE) or "· old GL" (Apple's OpenGL ES)
	if( !tray_version.hidden )
		tray_version.text = [NSString stringWithFormat:@"%@ \u00B7 %@", IOS_BuildStamp(), IOS_Angle_Active() ? @"Metal" : @"old GL"];
	[tray_version sizeToFit];
	tray_version.center = CGPointMake( btn_pos[BTN_MENU].x - ( n - 1 ) * IOSTOUCH_TRAY_STEP / 2,
		top + IOSTOUCH_TRAY_DROP + 30 );
}

// OPACITY: every control at this strength (the tray aside)
- (void)setOpacity:(float)k
{
	ctrl_opacity = MAX( IOSTOUCH_OPACITY_MIN, MIN( 1.0f, k ));
	opacity_slider.value = ctrl_opacity;

	for( int i = 0; i < BTN_COUNT; i++ )
		btn_views[i].alpha = ButtonAlpha( i, 0 );

	stick_ring.alpha = stick_knob.alpha = ctrl_opacity;
	run_lit = -1; // redone at its next look
	run_marker.alpha = IOSTOUCH_IDLE_ALPHA * ctrl_opacity;
}

- (void)opacitySlid:(UISlider *)slider
{
	// whole 5 % steps
	[self setOpacity:roundf( slider.value * 20.0f ) / 20.0f];
	[self updateLabels];
}

- (void)opacityLifted:(UISlider *)slider
{
	[[NSUserDefaults standardUserDefaults] setFloat:ctrl_opacity forKey:KEY_OPACITY];
}

- (void)showToast:(NSString *)text
{
	toast.text = text;
	toast.hidden = NO;
	toast_until = CACurrentMediaTime() + IOSTOUCH_TOAST_TIME;
}

// GAMES: back to "Choose a game", after a word on what's lost
// the console's CLOSE: toggleconsole closes it again
- (void)closeConsole
{
	QueueAction( IOSTOUCH_ACT_CONSOLE );
}

// a player-set button: its commands go to the engine
- (void)runUser:(int)b
{
	NSString *c = UserCommand( b );

	if( c.length == 0 )
	{
		[self showToast:@"No commands on this button: MENU > EDIT, tap it, BIND"];
		return;
	}

	[custom_q addObject:c];
	QueueAction( IOSTOUCH_ACT_CUSTOM );
}

// NEW and BIND: a button's name and console commands, typed in a box
- (void)editUser:(int)b
{
	UIViewController *host = self.window.rootViewController;
	NSString *key = [NSString stringWithUTF8String:buttons[b].label];
	int fresh = !UserExists( b );
	__block UIAlertController *ba;
	UIAlertController *a;

	if( !host || host.presentedViewController )
		return;

	a = [UIAlertController alertControllerWithTitle:fresh ? @"New button" : @"Button"
		message:@"A name (a few letters) and the console commands, ; between them. For example: ARMOR and vesthelm"
		preferredStyle:UIAlertControllerStyleAlert];
	ba = a;
	[a addTextFieldWithConfigurationHandler:^( UITextField *tf ) {
		tf.placeholder = @"Name";
		tf.text = UserName( b );
		tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
		tf.autocorrectionType = UITextAutocorrectionTypeNo;
	}];
	[a addTextFieldWithConfigurationHandler:^( UITextField *tf ) {
		tf.placeholder = @"Commands";
		tf.text = UserCommand( b );
		tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
		tf.autocorrectionType = UITextAutocorrectionTypeNo;
		tf.clearButtonMode = UITextFieldViewModeWhileEditing;
	}];
	[a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	[a addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^( UIAlertAction *act ) {
		NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
		NSString *name = [ba.textFields[0].text stringByTrimmingCharactersInSet:ws];
		NSString *cmd = [ba.textFields[1].text stringByTrimmingCharactersInSet:ws];

		if( !name.length )
			name = @"BTN";
		if( name.length > 8 )
			name = [name substringToIndex:8];
		if( !cmd )
			cmd = @"";

		user_cmds[key] = @[ name, cmd ];
		SaveUserCmds( );
		if( fresh )
			edit_sel = b; // made: drag it where it should be
		[self updateShown];
		[self updateLabels];
		if( fresh )
			[self showToast:@"Made: drag it where you want it"];
	}]];
	[host presentViewController:a animated:YES completion:nil];
}

- (void)confirmGames
{
	UIViewController *host = self.window.rootViewController;

	if( !host || host.presentedViewController )
		return;

	// "Switch game" over the game, paused behind it: Cancel goes back to it
	[self releaseAll];
	[self closeTray];
	QueueAction( IOSTOUCH_ACT_PAUSE );
	IOS_PresentSwitch( host, ^( int picked ) {
		QueueAction( picked ? IOSTOUCH_ACT_GAMES : IOSTOUCH_ACT_UNPAUSE );
	});
}

- (void)setCheat:(int)on
{
	if( on && !IOS_CheatAllowed( ))
	{
		[self showToast:@"Cheats are for single player games"];
		return;
	}

	cheat_on = on;
	IOS_CheatSet( on );
	if( !on )
		[self closeLevels];
	Haptic( 0 );
	[self showToast:on ? @"Cheat on: god mode, all weapons, endless ammo" : @"Cheat off"];
	[self updateShown];
	[self updateLabels];
}

- (int)buttonAt:(CGPoint)p
{
	int best = -1;
	CGFloat best_d = 0;

	for( int i = 0; i < BTN_COUNT; i++ )
	{
		CGFloat d;

		if( !btn_shown[i] )
			continue;

		d = Dist( p, btn_pos[i] ) - BtnRadius( i );
		if( d <= IOSTOUCH_TOUCH_SLOP && ( best < 0 || d < best_d ))
		{
			best = i;
			best_d = d;
		}
	}

	return best;
}

- (int)inStickZone:(CGPoint)p
{
	CGFloat w = self.bounds.size.width;
	return swapped ? p.x > w * ( 1.0 - IOSTOUCH_STICK_ZONE ) : p.x < w * IOSTOUCH_STICK_ZONE;
}

- (slot_t *)slotFor:(UITouch *)t
{
	for( int i = 0; i < IOSTOUCH_MAX_TOUCHES; i++ )
	{
		if( slots[i].touch == t )
			return &slots[i];
	}

	return NULL;
}

- (int)stickTaken
{
	for( int i = 0; i < IOSTOUCH_MAX_TOUCHES; i++ )
	{
		if( slots[i].touch && slots[i].role == ROLE_STICK )
			return 1;
	}

	return 0;
}

- (void)setPressed:(int)i on:(int)on
{
	btn_views[i].alpha = ButtonAlpha( i, on );
	if( !( i == BTN_FLASH && flash_group ))
		btn_views[i].backgroundColor = [UIColor colorWithWhite:1.0 alpha:on ? 0.4 : 0.15];

	if( !on && btn_rings[i] )
		btn_rings[i].strokeEnd = 0.0;
}

- (void)closeTray
{
	tray_open = gyro_row_open = cam_row_open = opacity_open = 0;
	level_counting = 0;
	[self updateShown];
}

// The run marker's look: as an idle button (a little darker inside, so its
// chevrons show over bright walls too), or lit blue at full strength while
// the thumb is on it
- (void)setRunLit:(int)lit
{
	lit = lit != 0;
	if( run_lit == lit )
		return;

	run_lit = lit;
	run_marker.alpha = ( lit ? 1.0 : IOSTOUCH_IDLE_ALPHA ) * ctrl_opacity;
	run_marker.backgroundColor = lit ? [UIColor colorWithRed:0.47 green:0.78 blue:1.0 alpha:0.55] : [UIColor colorWithWhite:0.0 alpha:0.35];
	run_marker.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:lit ? 0.85 : 0.45].CGColor;

	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	run_chevrons.strokeColor = [UIColor colorWithWhite:1.0 alpha:lit ? 1.0 : 0.85].CGColor;
	run_link.strokeColor = lit ? [UIColor colorWithRed:0.47 green:0.78 blue:1.0 alpha:0.95].CGColor : [UIColor colorWithWhite:1.0 alpha:0.45].CGColor;
	run_link.opacity = ( lit ? 1.0 : IOSTOUCH_IDLE_ALPHA ) * ctrl_opacity;
	[CATransaction commit];
}

// the run marker above a stick at c, as high as fits under the top row
- (void)placeStick:(CGPoint)c
{
	CGFloat limit = [self topRowY] + 22 + 4 + IOSTOUCH_RUN_R;

	stick_center = c;
	run_dist = IOSTOUCH_RUN_DIST;

	if( c.y - run_dist < limit )
		run_dist = c.y - limit;

	// always running: no marker to run on
	if( run_dist < IOSTOUCH_RUN_MIN_DIST || always_run )
		run_dist = 0;

	stick_ring.center = c;
	stick_knob.center = c;
	stick_ring.hidden = stick_knob.hidden = NO;
	run_marker.hidden = run_dist <= 0;
	run_link.hidden = run_dist <= 0;
	running = 0;

	if( run_dist > 0 )
	{
		CGPoint m = CGPointMake( c.x, c.y - run_dist );
		UIBezierPath *path = [UIBezierPath bezierPath];

		run_marker.center = m;
		[self setRunLit:0];
		[path moveToPoint:CGPointMake( c.x, c.y - IOSTOUCH_STICK_RADIUS )];
		[path addLineToPoint:CGPointMake( c.x, m.y + IOSTOUCH_RUN_R )];
		run_link.path = path.CGPath;
	}
}

- (void)moveStick:(CGPoint)p
{
	CGFloat dx = p.x - stick_center.x, dy = p.y - stick_center.y;
	CGFloat d = hypot( dx, dy );
	CGFloat up = d > 0 ? acos( fmax( -1.0, fmin( 1.0, -dy / d ))) * 180.0 / M_PI : 180.0;
	CGFloat vx, vy;

	if( run_dist > 0 )
	{
		if( running && ( d < IOSTOUCH_RUN_OFF || up > IOSTOUCH_RUN_CONE_OFF ))
			running = 0;
		else if( !running && d >= IOSTOUCH_RUN_ON && up <= IOSTOUCH_RUN_CONE )
		{
			running = 1;
			Haptic( 1 );
		}
	}

	held_cmds &= ~( BIT_CMD( IOSTOUCH_CMD_FORWARD ) | BIT_CMD( IOSTOUCH_CMD_BACK ) |
		BIT_CMD( IOSTOUCH_CMD_MOVELEFT ) | BIT_CMD( IOSTOUCH_CMD_MOVERIGHT ) | BIT_CMD( IOSTOUCH_CMD_SPEED ));

	if( running )
	{
		// straight ahead at running speed, the knob on the marker
		held_cmds |= BIT_CMD( IOSTOUCH_CMD_FORWARD );
		stick_knob.center = CGPointMake( stick_center.x, stick_center.y - run_dist );
		[self setRunLit:1];
		return;
	}

	[self setRunLit:0];

	vx = dx / IOSTOUCH_STICK_RADIUS;
	vy = dy / IOSTOUCH_STICK_RADIUS;
	if( d > IOSTOUCH_STICK_RADIUS )
	{
		vx = dx / d;
		vy = dy / d;
	}

	stick_knob.center = CGPointMake( stick_center.x + vx * IOSTOUCH_STICK_RADIUS, stick_center.y + vy * IOSTOUCH_STICK_RADIUS );

	// walks, however far it is pushed (runs with RUN on)
	if( !always_run )
		held_cmds |= BIT_CMD( IOSTOUCH_CMD_SPEED );
	if( vy < -IOSTOUCH_STICK_DEADZONE ) held_cmds |= BIT_CMD( IOSTOUCH_CMD_FORWARD );
	if( vy > IOSTOUCH_STICK_DEADZONE ) held_cmds |= BIT_CMD( IOSTOUCH_CMD_BACK );
	if( vx < -IOSTOUCH_STICK_DEADZONE ) held_cmds |= BIT_CMD( IOSTOUCH_CMD_MOVELEFT );
	if( vx > IOSTOUCH_STICK_DEADZONE ) held_cmds |= BIT_CMD( IOSTOUCH_CMD_MOVERIGHT );
}

- (void)endStick
{
	held_cmds &= ~( BIT_CMD( IOSTOUCH_CMD_FORWARD ) | BIT_CMD( IOSTOUCH_CMD_BACK ) |
		BIT_CMD( IOSTOUCH_CMD_MOVELEFT ) | BIT_CMD( IOSTOUCH_CMD_MOVERIGHT ) | BIT_CMD( IOSTOUCH_CMD_SPEED ));
	stick_ring.hidden = stick_knob.hidden = run_marker.hidden = YES;
	run_link.hidden = YES;
	running = 0;
}

- (void)look:(CGPoint)from to:(CGPoint)to
{
	float k = look_sens[look_sens_i];
	look_yaw -= ( to.x - from.x ) * IOSTOUCH_LOOK_DEG_X * k;
	look_pitch += ( to.y - from.y ) * IOSTOUCH_LOOK_DEG_Y * k;
}

- (void)tapTray:(int)i
{
	switch( i )
	{
	case BTN_TRAY_GYRO:
		if( gyro_mode != GYRO_OFF )
		{
			gyro_last_mode = gyro_mode;
			gyro_mode = GYRO_OFF;
		}
		else gyro_mode = gyro_last_mode;
		SaveGyro();
		break;
	case BTN_GYRO_MODE:
		gyro_last_mode = gyro_last_mode == GYRO_TOUCH ? GYRO_ALWAYS : GYRO_TOUCH;
		if( gyro_mode != GYRO_OFF )
			gyro_mode = gyro_last_mode;
		SaveGyro();
		break;
	case BTN_GYRO_SENS:
		gyro_sens_i = ( gyro_sens_i + 1 ) % IOSTOUCH_COUNT( gyro_sens );
		SaveGyro();
		break;
	case BTN_TRAY_SENS:
		look_sens_i = ( look_sens_i + 1 ) % IOSTOUCH_COUNT( look_sens );
		[[NSUserDefaults standardUserDefaults] setFloat:look_sens[look_sens_i] forKey:KEY_LOOK_SENS];
		[self showToast:[NSString stringWithFormat:@"Look sensitivity %gx%@", look_sens[look_sens_i],
			look_sens_i == LOOK_SENS_DEFAULT ? @" (default)" : @" — hold SENS for the default"]];
		break;
	case BTN_TRAY_OPACITY:
		opacity_open = !opacity_open;
		if( opacity_open )
			gyro_row_open = cam_row_open = 0;
		[self updateShown];
		break;
	case BTN_TRAY_FPS:
		show_fps = !show_fps;
		[[NSUserDefaults standardUserDefaults] setBool:show_fps forKey:KEY_SHOW_FPS];
		[self updateShown];
		break;
	case BTN_TRAY_GAMES:
		[self confirmGames];
		break;
	case BTN_TRAY_RUN:
		always_run = !always_run;
		[[NSUserDefaults standardUserDefaults] setBool:always_run forKey:KEY_ALWAYS_RUN];
		[self showToast:always_run ? @"Always run: the stick runs, however far it's pushed" : @"Walk by default: push up to the marker to run"];
		break;
	case BTN_TRAY_TAPS:
		show_taps = !show_taps;
		[[NSUserDefaults standardUserDefaults] setBool:show_taps forKey:KEY_SHOW_TAPS];
		[self showToast:show_taps ? @"Taps shown: white ring = your finger, red cross = the game's tap" : @"Taps hidden"];
		break;
	case BTN_TRAY_CTRL:
		swapped = !swapped;
		[[NSUserDefaults standardUserDefaults] setBool:swapped forKey:KEY_SWAPPED];
		[self layoutButtons];
		break;
	case BTN_TRAY_CAM:
		show_camera = !show_camera;
		[[NSUserDefaults standardUserDefaults] setBool:show_camera forKey:KEY_SHOW_CAMERA];
		if( show_camera )
			IOSPhotos_AskAccess();
		[self updateShown];
		break;
	case BTN_CAM_CLEAN:
	case BTN_CAM_HUD:
	case BTN_CAM_BTNS:
		// at least one kind stays ticked
		if(( camera_kinds ^ buttons[i].arg ) != 0 )
			camera_kinds ^= buttons[i].arg;
		[[NSUserDefaults standardUserDefaults] setInteger:camera_kinds forKey:KEY_CAMERA_KINDS];
		break;
	case BTN_CAM_SELFIES:
		selfie_shots = selfie_shots == 1 ? 3 : ( selfie_shots == 3 ? 5 : 1 );
		[[NSUserDefaults standardUserDefaults] setInteger:selfie_shots forKey:KEY_SELFIES];
		break;
	case BTN_CAM_FREEZE:
		freeze_on = !freeze_on;
		[[NSUserDefaults standardUserDefaults] setBool:freeze_on forKey:KEY_FREEZE];
		break;
	case BTN_TRAY_CHEAT:
		// shows the CHEAT button and switches the cheat on; again, hides it
		show_cheat = !show_cheat;
		[[NSUserDefaults standardUserDefaults] setBool:show_cheat forKey:KEY_SHOW_CHEAT];
		if( show_cheat != cheat_on )
			[self setCheat:show_cheat];
		// hidden: nothing of its menu stays on without its button to end it
		if( !show_cheat )
		{
			[self closeCheatMenu];
			IOS_CheatExtrasOff( );
		}
		[self updateShown];
		break;
	case BTN_TRAY_BHOP:
		bhop = !bhop;
		[[NSUserDefaults standardUserDefaults] setBool:bhop forKey:KEY_BHOP];
		[self showToast:bhop ? @"Bunny hop on: hold JUMP and keep hopping" : @"Bunny hop off"];
		break;
	case BTN_TRAY_EDIT:
		// drag the buttons about; DONE keeps them, RESET puts them back
		[self closeTray];
		cs_nums_open = 0;
		edit_mode = 1;
		edit_sel = -1;
		[self updateShown];
		[self showToast:@"Drag the buttons to where you want them"];
		break;
	case BTN_EDIT_DONE:
		edit_mode = 0;
		edit_sel = -1;
		SaveOffsets( );
		[self updateShown];
		break;
	case BTN_EDIT_AIM:
		aim_on = !aim_on;
		SaveAim( );
		[self updateAim];
		[self showToast:aim_on ? @"Crosshair on: drag it to where the shots land" : @"Crosshair off"];
		break;
	case BTN_EDIT_NEW:
	{
		int slot = -1;

		for( int k = 0; k < 12 && slot < 0; k++ )
		{
			if( !UserExists( BTN_U1 + k ))
				slot = BTN_U1 + k;
		}

		if( slot < 0 )
			[self showToast:@"That is all twelve buttons"];
		else
			[self editUser:slot];
		break;
	}
	case BTN_EDIT_BIND:
		if( UserExists( edit_sel ))
			[self editUser:edit_sel];
		else
			[self showToast:@"Tap one of your own buttons first"];
		break;
	case BTN_EDIT_DELETE:
		if( UserExists( edit_sel ))
		{
			[user_cmds removeObjectForKey:[NSString stringWithUTF8String:buttons[edit_sel].label]];
			btn_off[edit_sel] = CGPointZero;
			btn_scale[edit_sel] = 0;
			edit_sel = -1;
			SaveUserCmds( );
			SaveOffsets( );
			[self layoutButtons];
			[self showToast:@"Button deleted"];
		}
		else
			[self showToast:@"Tap one of your own buttons first"];
		break;
	case BTN_EDIT_BIGGER:
	case BTN_EDIT_SMALLER:
		if( edit_sel < 0 )
			[self showToast:@"Tap a button first"];
		else
		{
			float sc = BtnScale( edit_sel ) + ( i == BTN_EDIT_BIGGER ? 0.1f : -0.1f );

			btn_scale[edit_sel] = MIN( MAX( sc, 0.6f ), 2.0f );
			[self place:edit_sel at:btn_base[edit_sel]];
			SaveOffsets( );
		}
		break;
	case BTN_EDIT_RESET:
		memset( btn_off, 0, sizeof( btn_off ));
		memset( btn_scale, 0, sizeof( btn_scale ));
		SaveOffsets( );
		[self layoutButtons];
		[self showToast:@"Buttons back in their places"];
		break;
	case BTN_TRAY_KEYS:
		// the console, with the system keyboard (see Key_SetKeyDest)
		[self closeTray];
		QueueAction( IOSTOUCH_ACT_CONSOLE );
		break;
	}

	[self updateLabels];
}

- (void)flash:(int)burst
{
	[flash.layer removeAllAnimations];
	flash.alpha = burst ? 0.35 : 0.85;
	[UIView animateWithDuration:burst ? 0.12 : 0.3 animations:^{ flash.alpha = 0.0; }];
}

// a photo of each kind ticked (in Action Freeze and camera shots: clean)
- (void)takePhoto:(int)burst
{
	int kinds = ( freezing || seq != SEQ_NONE ) ? IOSTOUCH_PHOTO_CLEAN : camera_kinds;

	IOSPhotos_AskAccess();

	for( int k = IOSTOUCH_PHOTO_CLEAN; k <= IOSTOUCH_PHOTO_HUDBTNS; k <<= 1 )
	{
		if( kinds & k )
			IOS_PhotoCapture( k, burst );
	}
}

// everything held lets go, so the player stands still for the camera
- (void)letGoExcept:(slot_t *)keep
{
	for( int i = 0; i < IOSTOUCH_MAX_TOUCHES; i++ )
	{
		slot_t *s = &slots[i];

		if( !s->touch || s == keep )
			continue;

		if( s->role == ROLE_BUTTON )
			[self setPressed:s->button on:0];
		s->role = ROLE_IGNORE;
	}

	held_cmds = 0;
	[self endStick];
	[self closeTray];
}

- (void)startSequence:(int)type
{
	int ok = type == SEQ_SELFIE ? IOS_PhotoSelfieBegin() : IOS_PhotoOrbitBegin();

	if( !ok )
	{
		[self showToast:@"Selfies are for single player games"];
		return;
	}

	seq = type;
	seq_i = 0;
	seq_n = type == SEQ_SELFIE ? selfie_shots : IOSTOUCH_CINEMA_SHOTS;
	seq_phase = 0;
	seq_next = CACurrentMediaTime() + IOSTOUCH_SEQ_SETTLE;
	IOSPhotos_SetBatch( seq_n > 1 );
	[self letGoExcept:NULL];
	[self updateShown];
	[self updateLabels];
}

- (void)startFreeze:(slot_t *)keep
{
	if( !IOS_PhotoFreezeBegin() )
	{
		[self showToast:@"Action Freeze is for single player games"];
		return;
	}

	freezing = 1;
	[self letGoExcept:keep];
	[self showToast:@"One finger: orbit. Two: move and zoom. X: back"];
	[self updateShown];
	[self updateLabels];
}

- (void)endCamera
{
	IOS_PhotoCameraEnd();
	look_yaw = look_pitch = 0;
	if( burst_on || seq != SEQ_NONE )
		IOSPhotos_SetBatch( 0 );
	freezing = 0;
	seq = SEQ_NONE;
	burst_on = 0;
	[self updateShown];
	[self updateLabels];
}

// once a frame: the burst and the camera sequences
- (void)cameraFrame
{
	CFTimeInterval now = CACurrentMediaTime();

	if( burst_on && now >= burst_next && burst_count < IOSTOUCH_BURST_MAX )
	{
		[self takePhoto:1];
		burst_count++;
		burst_next = now + IOSTOUCH_BURST_STEP;
	}

	if( seq == SEQ_NONE || now < seq_next )
		return;

	if( seq_phase == 0 )
	{
		// the camera to the shot's place, then a moment to settle
		if( seq == SEQ_SELFIE )
			IOS_PhotoSelfieShot( seq_i, seq_n );
		else IOS_PhotoOrbitShot( seq_i, seq_n );
		seq_phase = 1;
		seq_next = now + IOSTOUCH_SEQ_CAPTURE;
	}
	else if( seq_phase == 1 )
	{
		[self takePhoto:seq_n > 1];
		if( ++seq_i < seq_n )
		{
			seq_phase = 0;
			seq_next = now + IOSTOUCH_SEQ_SETTLE;
		}
		else
		{
			seq_phase = 2;
			seq_next = now + IOSTOUCH_SEQ_SHOW;
		}
	}
	else
	{
		IOSPhotos_SetBatch( 0 );
		[self endCamera];
	}
}

// Action Freeze: one finger orbits, two pan and pinch
- (void)freezeMoved:(NSSet<UITouch *> *)touches
{
	slot_t *f[2] = { NULL, NULL };
	int n = 0;

	for( int i = 0; i < IOSTOUCH_MAX_TOUCHES && n < 2; i++ )
	{
		if( slots[i].touch && slots[i].role == ROLE_LOOK )
			f[n++] = &slots[i];
	}

	if( n == 1 && [touches containsObject:f[0]->touch] )
	{
		CGPoint p = [f[0]->touch locationInView:self];
		IOS_PhotoFreezeMove( p.x - f[0]->last.x, p.y - f[0]->last.y, 0, 0, 0 );
	}
	else if( n == 2 )
	{
		CGPoint a0 = f[0]->last, b0 = f[1]->last;
		CGPoint a1 = [f[0]->touch locationInView:self], b1 = [f[1]->touch locationInView:self];
		CGFloat h = MAX( self.bounds.size.height, 1.0 );
		CGFloat d0 = Dist( a0, b0 ), d1 = Dist( a1, b1 );

		IOS_PhotoFreezeMove( 0, 0,
			(( a1.x + b1.x ) - ( a0.x + b0.x )) * 0.5 / h,
			(( a1.y + b1.y ) - ( a0.y + b0.y )) * 0.5 / h,
			d0 > 1.0 ? d1 / d0 : 0.0 );
	}
}

// ---------------------------------------------------------------- weapon wheel

static UIColor *HudOrange( CGFloat a )
{
	return [UIColor colorWithRed:1.0 green:160.0 / 255.0 blue:0.0 alpha:a];
}

// a weapon's HUD icon as a UIImage, made once
- (UIImage *)iconFor:(const ios_wheel_item_t *)it
{
	NSString *key = [NSString stringWithFormat:@"%d %s", it->id, it->name];
	UIImage *img = icon_cache[key];
	const unsigned char *rgba;
	int w = 0, h = 0;

	if( img )
		return [img isKindOfClass:[UIImage class]] ? img : nil;

	rgba = IOS_WeaponIcon( it->id, &w, &h );
	if( rgba && w > 0 && h > 0 )
	{
		CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
		CFDataRef data = CFDataCreate( NULL, rgba, (CFIndex)w * h * 4 );
		CGDataProviderRef prov = CGDataProviderCreateWithCFData( data );
		CGImageRef cg = CGImageCreate( w, h, 8, 32, (size_t)w * 4, cs,
			(CGBitmapInfo)kCGImageAlphaPremultipliedLast, prov, NULL, false, kCGRenderingIntentDefault );

		if( cg )
		{
			img = [UIImage imageWithCGImage:cg];
			CGImageRelease( cg );
		}
		CGDataProviderRelease( prov );
		CFRelease( data );
		CGColorSpaceRelease( cs );
	}

	icon_cache[key] = img ? img : (id)[NSNull null];
	return img;
}

// slice i's angles in degrees, clockwise from the right, the gap at the bottom
static void WheelSlice( int i, CGFloat *a0, CGFloat *a1 )
{
	CGFloat span = ( 360.0 - IOSTOUCH_WHEEL_GAP ) / MAX( wheel_n, 1 );
	CGFloat start = 90.0 + IOSTOUCH_WHEEL_GAP * 0.5;

	*a0 = start + i * span;
	*a1 = *a0 + span;
}

static CGFloat AngleDiff( CGFloat a, CGFloat b )
{
	CGFloat d = fmod( a - b, 360.0 );
	if( d < 0 )
		d += 360.0;
	return d;
}

// which slice a direction (degrees) points at; the gap cancels
static int WheelSliceAt( CGFloat deg, int keep )
{
	CGFloat a0, a1;

	if( keep >= 0 )
	{
		WheelSlice( keep, &a0, &a1 );
		if( AngleDiff( deg, a0 - IOSTOUCH_WHEEL_HYST ) <= a1 - a0 + 2 * IOSTOUCH_WHEEL_HYST )
			return keep;
	}

	for( int i = 0; i < wheel_n; i++ )
	{
		WheelSlice( i, &a0, &a1 );
		if( AngleDiff( deg, a0 ) < a1 - a0 )
			return i;
	}

	return IOSTOUCH_WHEEL_CANCEL;
}

static UIBezierPath *SectorPath( CGPoint c, CGFloat r0, CGFloat r1, CGFloat a0, CGFloat a1 )
{
	UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:c radius:r1 startAngle:a0 * M_PI / 180.0 endAngle:a1 * M_PI / 180.0 clockwise:YES];
	[path addArcWithCenter:c radius:r0 startAngle:a1 * M_PI / 180.0 endAngle:a0 * M_PI / 180.0 clockwise:NO];
	[path closePath];
	return path;
}

- (void)showWheelPick
{
	int shown = wheel_pick;

	for( int i = 0; i < wheel_n; i++ )
	{
		CGFloat a0, a1, mid, pop = i == wheel_pick ? IOSTOUCH_WHEEL_POP : 0.0;
		CGFloat rm = ( wheel_r0 + wheel_r1 ) * 0.5 + pop;
		const ios_wheel_item_t *it = &wheel_items[i];

		WheelSlice( i, &a0, &a1 );
		mid = ( a0 + a1 ) * 0.5 * M_PI / 180.0;

		wheel_slices[i].path = SectorPath( CGPointMake( wheel_center.x + pop * cos( mid ), wheel_center.y + pop * sin( mid )),
			wheel_r0, wheel_r1, a0 + 0.8, a1 - 0.8 ).CGPath;
		wheel_slices[i].fillColor = ( i == wheel_pick ? HudOrange( 0.38 ) :
			( it->current ? HudOrange( 0.14 ) : [UIColor colorWithWhite:1.0 alpha:0.05] )).CGColor;
		wheel_slices[i].strokeColor = ( i == wheel_pick ? HudOrange( 1.0 ) : [UIColor colorWithWhite:1.0 alpha:0.14] ).CGColor;
		wheel_slices[i].lineWidth = i == wheel_pick ? 2.0 : 1.0;
		wheel_cells[i].center = CGPointMake( wheel_center.x + rm * cos( mid ), wheel_center.y + rm * sin( mid ));
		wheel_cells[i].transform = i == wheel_pick ? CGAffineTransformMakeScale( 1.12, 1.12 ) : CGAffineTransformIdentity;

		if( shown < 0 && it->current )
			shown = i;
	}

	// the middle: the picked weapon (or the one in hand) big, its name, its ammo
	if( wheel_pick == IOSTOUCH_WHEEL_CANCEL )
	{
		wheel_big.image = nil;
		wheel_title.text = @"Cancel";
		wheel_ammo.text = @"";
		return;
	}

	if( shown >= 0 )
	{
		const ios_wheel_item_t *it = &wheel_items[shown];

		wheel_big.image = [self iconFor:it];
		wheel_big.alpha = it->has_ammo ? 1.0 : 0.4;
		wheel_title.text = @( it->name );
		if( it->clip >= 0 && it->reserve >= 0 )
			wheel_ammo.text = [NSString stringWithFormat:@"%d  |  %d", it->clip, it->reserve];
		else if( it->reserve >= 0 )
			wheel_ammo.text = it->has_ammo ? [NSString stringWithFormat:@"%d", it->reserve] : @"No ammo";
		else wheel_ammo.text = @"";
	}
}

- (void)setWheelPick:(int)pick
{
	if( pick == wheel_pick )
		return;

	wheel_pick = pick;
	Haptic( 1 );
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	[self showWheelPick];
	[CATransaction commit];
}

- (void)openWheel:(int)slide from:(CGPoint)start
{
	CGSize size = self.bounds.size;

	wheel_n = IOS_WeaponList( wheel_items, IOSTOUCH_WHEEL_MAX );
	if( wheel_n <= 0 )
	{
		[self showToast:@"No weapons"];
		return;
	}

	wheel_open = 1;
	wheel_slide = slide;
	wheel_pick = -1;
	wheel_ref = start;
	wheel_center = CGPointMake( size.width * 0.5, size.height * 0.5 );
	wheel_r1 = MIN( IOSTOUCH_WHEEL_R1_MAX, size.height * 0.47 );
	wheel_r0 = wheel_r1 * IOSTOUCH_WHEEL_R0_FRAC;

	[wheel removeFromSuperview];
	[wheel release];
	wheel = [[UIView alloc] initWithFrame:self.bounds];
	wheel.userInteractionEnabled = NO;

	// frosted glass under the ring, a dark disc in the middle
	UIBezierPath *ring = [UIBezierPath bezierPathWithArcCenter:wheel_center radius:wheel_r1 + 6 startAngle:0 endAngle:2 * M_PI clockwise:YES];
	UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
	UIVisualEffectView *glass = [[[UIVisualEffectView alloc] initWithEffect:blur] autorelease];
	CAShapeLayer *mask = [CAShapeLayer layer];

	glass.frame = wheel.bounds;
	mask.path = ring.CGPath;
	glass.layer.mask = mask;
	[wheel addSubview:glass];

	CAShapeLayer *tint = [CAShapeLayer layer];
	tint.path = ring.CGPath;
	tint.fillColor = [UIColor colorWithWhite:0.0 alpha:0.35].CGColor;
	tint.strokeColor = HudOrange( 0.55 ).CGColor;
	tint.lineWidth = 1.5;
	[wheel.layer addSublayer:tint];

	CAShapeLayer *hub = [CAShapeLayer layer];
	hub.path = [UIBezierPath bezierPathWithArcCenter:wheel_center radius:wheel_r0 - 4 startAngle:0 endAngle:2 * M_PI clockwise:YES].CGPath;
	hub.fillColor = [UIColor colorWithWhite:0.0 alpha:0.45].CGColor;
	hub.strokeColor = HudOrange( 0.35 ).CGColor;
	hub.lineWidth = 1.0;
	[wheel.layer addSublayer:hub];

	for( int i = 0; i < wheel_n; i++ )
	{
		const ios_wheel_item_t *it = &wheel_items[i];
		CGFloat a0, a1, cw, ch, chord;
		UIImage *icon = [self iconFor:it];
		UIView *cell;
		NSString *count = nil;

		wheel_slices[i] = [CAShapeLayer layer];
		[wheel.layer addSublayer:wheel_slices[i]];

		// the icon as big as the slice allows (HUD icons are wide, about
		// 4:1), the ammo under it
		WheelSlice( i, &a0, &a1 );
		chord = 2.0 * ( wheel_r0 + wheel_r1 ) * 0.5 * sin(( a1 - a0 ) * 0.5 * M_PI / 180.0 );
		cw = MIN( wheel_r1 - wheel_r0 - 8.0, chord * 1.15 );
		ch = MIN( cw * 0.42, chord * 0.62 );
		cell = [[[UIView alloc] initWithFrame:CGRectMake( 0, 0, cw, ch + 14 )] autorelease];
		cell.alpha = it->has_ammo ? 1.0 : 0.35;

		if( icon )
		{
			UIImageView *iv = [[[UIImageView alloc] initWithImage:icon] autorelease];
			iv.contentMode = UIViewContentModeScaleAspectFit;
			iv.frame = CGRectMake( 0, 0, cw, ch );
			iv.layer.shadowColor = HudOrange( 1.0 ).CGColor;
			iv.layer.shadowRadius = 4;
			iv.layer.shadowOpacity = 0.5;
			iv.layer.shadowOffset = CGSizeZero;
			[cell addSubview:iv];
		}
		else
		{
			UILabel *name = [[[UILabel alloc] initWithFrame:CGRectMake( 0, 0, cw, ch )] autorelease];
			name.text = @( it->name );
			name.textColor = HudOrange( 1.0 );
			name.font = [UIFont boldSystemFontOfSize:13];
			name.textAlignment = NSTextAlignmentCenter;
			name.adjustsFontSizeToFitWidth = YES;
			name.minimumScaleFactor = 0.5;
			[cell addSubview:name];
		}

		if( it->reserve >= 0 )
			count = [NSString stringWithFormat:@"%d", it->reserve + ( it->clip > 0 ? it->clip : 0 )];

		if( count )
		{
			UILabel *ammo = [[[UILabel alloc] initWithFrame:CGRectMake( 0, ch, cw, 14 )] autorelease];
			ammo.text = count;
			ammo.textColor = [UIColor colorWithWhite:1.0 alpha:0.85];
			ammo.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightSemibold];
			ammo.textAlignment = NSTextAlignmentCenter;
			[cell addSubview:ammo];
		}

		wheel_cells[i] = cell;
		[wheel addSubview:cell];
	}

	// the middle
	wheel_big = [[[UIImageView alloc] initWithFrame:CGRectMake( 0, 0, wheel_r0 * 1.6, wheel_r0 * 0.55 )] autorelease];
	wheel_big.center = CGPointMake( wheel_center.x, wheel_center.y - wheel_r0 * 0.22 );
	wheel_big.contentMode = UIViewContentModeScaleAspectFit;
	wheel_big.layer.shadowColor = HudOrange( 1.0 ).CGColor;
	wheel_big.layer.shadowRadius = 8;
	wheel_big.layer.shadowOpacity = 0.7;
	wheel_big.layer.shadowOffset = CGSizeZero;
	[wheel addSubview:wheel_big];

	wheel_title = [[[UILabel alloc] initWithFrame:CGRectMake( 0, 0, wheel_r0 * 1.7, 20 )] autorelease];
	wheel_title.center = CGPointMake( wheel_center.x, wheel_center.y + wheel_r0 * 0.25 );
	wheel_title.textAlignment = NSTextAlignmentCenter;
	wheel_title.textColor = HudOrange( 1.0 );
	wheel_title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightHeavy];
	wheel_title.adjustsFontSizeToFitWidth = YES;
	wheel_title.minimumScaleFactor = 0.6;
	[wheel addSubview:wheel_title];

	wheel_ammo = [[[UILabel alloc] initWithFrame:CGRectMake( 0, 0, wheel_r0 * 1.7, 16 )] autorelease];
	wheel_ammo.center = CGPointMake( wheel_center.x, wheel_center.y + wheel_r0 * 0.5 );
	wheel_ammo.textAlignment = NSTextAlignmentCenter;
	wheel_ammo.textColor = [UIColor colorWithWhite:1.0 alpha:0.85];
	wheel_ammo.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
	[wheel addSubview:wheel_ammo];

	[self insertSubview:wheel belowSubview:toast];
	[self showWheelPick];

	// the game holds still while the wheel is open
	IOS_HoldGame( 1 );
	Haptic( 0 );
}

// sliding to pick: the direction from where the thumb went down
- (void)slideWheel:(CGPoint)p
{
	CGFloat dx = p.x - wheel_ref.x, dy = p.y - wheel_ref.y, d = hypot( dx, dy );

	if( d > IOSTOUCH_WHEEL_LEASH )
	{
		wheel_ref.x = p.x - dx / d * IOSTOUCH_WHEEL_LEASH;
		wheel_ref.y = p.y - dy / d * IOSTOUCH_WHEEL_LEASH;
	}

	if( d < IOSTOUCH_WHEEL_DEAD )
		return;

	[self setWheelPick:WheelSliceAt( atan2( dy, dx ) * 180.0 / M_PI, wheel_pick )];
}

// tapping: the slice under the finger, -1 for none
- (int)wheelSliceUnder:(CGPoint)p
{
	CGFloat dx = p.x - wheel_center.x, dy = p.y - wheel_center.y, d = hypot( dx, dy );

	if( d < wheel_r0 || d > wheel_r1 + IOSTOUCH_WHEEL_POP )
		return -1;

	return WheelSliceAt( atan2( dy, dx ) * 180.0 / M_PI, -1 );
}

- (void)closeWheel:(int)select
{
	if( !wheel_open )
		return;

	if( select && wheel_pick >= 0 && wheel_pick < wheel_n )
		IOS_WeaponSelect( wheel_items[wheel_pick].id );

	wheel_open = 0;
	wheel_pick = -1;
	[wheel removeFromSuperview];
	[wheel release];
	wheel = nil;
	IOS_HoldGame( 0 );
}

// ---------------------------------------------------------------- CHEAT's menu

// A tap on CHEAT opens this under it, the cheat on or not, the game holding
// still meanwhile: noclip, notarget, slow motion and low gravity, each
// switched by a tap on its row (gold while it's on), several at once if
// wanted. A touch anywhere off it closes it. All four end at the next level
// (ios_cheats.c), and when the tray's CHEAT hides the button.

static NSString *const cheat_names[4] = { @"NOCLIP", @"NOTARGET", @"SLOW MOTION", @"LOW GRAVITY" };
static NSString *const cheat_about[4] = { @"fly through walls", @"enemies ignore you", @"half speed", @"a quarter of the gravity" };

// the rows' labels, found by tag: unlike any row's own (its index, 0 to 3),
// which viewWithTag: finds first
#define CHEAT_ROW_NAME 101
#define CHEAT_ROW_STATE 102

static UIColor *CheatGold( CGFloat a )
{
	return [UIColor colorWithRed:1.0 green:0.85 blue:0.3 alpha:a];
}

- (void)makeCheatMenu
{
	UIVisualEffectView *glass;
	UILabel *title;

	if( cheat_panel )
		return;

	cheat_panel = [[IOSLevelPanel alloc] initWithFrame:CGRectZero];
	cheat_panel.backgroundColor = [UIColor clearColor];
	cheat_panel.layer.cornerRadius = 14.0;
	cheat_panel.layer.borderWidth = 1.5;
	cheat_panel.layer.borderColor = CheatGold( 0.6 ).CGColor;
	cheat_panel.clipsToBounds = YES;
	cheat_panel.hidden = YES;

	glass = [[[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]] autorelease];
	glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	glass.userInteractionEnabled = NO;
	[cheat_panel addSubview:glass];
	{
		UIView *tint = [[[UIView alloc] init] autorelease];
		tint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		tint.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
		tint.userInteractionEnabled = NO;
		[cheat_panel addSubview:tint];
	}

	title = [[[UILabel alloc] initWithFrame:CGRectMake( 16, 8, IOSTOUCH_CHEAT_MENU_W - 32, 22 )] autorelease];
	title.text = @"λ  CHEATS";
	title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightHeavy];
	title.textColor = CheatGold( 1.0 );
	[cheat_panel addSubview:title];

	for( int i = 0; i < 4; i++ )
	{
		UIButton *row = [UIButton buttonWithType:UIButtonTypeCustom];
		UILabel *name = [[[UILabel alloc] initWithFrame:CGRectMake( 16, 6, IOSTOUCH_CHEAT_MENU_W - 80, 20 )] autorelease];
		UILabel *about = [[[UILabel alloc] initWithFrame:CGRectMake( 16, 25, IOSTOUCH_CHEAT_MENU_W - 80, 14 )] autorelease];
		UILabel *state = [[[UILabel alloc] initWithFrame:CGRectMake( IOSTOUCH_CHEAT_MENU_W - 60, 0, 46, IOSTOUCH_CHEAT_ROW_H )] autorelease];

		row.frame = CGRectMake( 0, 36 + i * IOSTOUCH_CHEAT_ROW_H, IOSTOUCH_CHEAT_MENU_W, IOSTOUCH_CHEAT_ROW_H );
		row.tag = i;
		[row addTarget:self action:@selector(tapCheatRow:) forControlEvents:UIControlEventTouchUpInside];

		name.text = cheat_names[i];
		name.font = [UIFont systemFontOfSize:15 weight:UIFontWeightHeavy];
		name.tag = CHEAT_ROW_NAME;
		about.text = cheat_about[i];
		about.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
		about.textColor = [UIColor colorWithWhite:1.0 alpha:0.5];
		state.font = [UIFont systemFontOfSize:13 weight:UIFontWeightHeavy];
		state.textAlignment = NSTextAlignmentRight;
		state.tag = CHEAT_ROW_STATE;
		for( UILabel *l in @[ name, about, state ] )
		{
			l.userInteractionEnabled = NO;
			[row addSubview:l];
		}

		cheat_rows[i] = [row retain];
		[cheat_panel addSubview:row];
	}

	[self addSubview:cheat_panel];
}

// under CHEAT, inside the safe area
- (void)placeCheatMenu
{
	CGSize size = self.bounds.size;
	UIEdgeInsets in = [self insets];
	CGFloat w = IOSTOUCH_CHEAT_MENU_W;
	CGFloat h = 36 + 4 * IOSTOUCH_CHEAT_ROW_H + 6;
	CGFloat x = btn_pos[BTN_CHEAT].x - w * 0.5;
	CGFloat y = btn_pos[BTN_CHEAT].y + buttons[BTN_CHEAT].radius + 8;

	x = MAX( in.left + 8, MIN( x, size.width - in.right - 8 - w ));
	y = MAX( in.top + 8, MIN( y, size.height - in.bottom - 8 - h ));
	cheat_panel.frame = CGRectMake( x, y, w, h );
}

static int CheatOn( int i )
{
	switch( i )
	{
	case 0: return IOS_CheatNoclip( );
	case 1: return IOS_CheatNotarget( );
	case 2: return IOS_CheatSlowmo( );
	default: return IOS_CheatLowgrav( );
	}
}

- (void)updateCheatMenu
{
	for( int i = 0; i < 4; i++ )
	{
		int on = CheatOn( i );
		UILabel *name = (UILabel *)[cheat_rows[i] viewWithTag:CHEAT_ROW_NAME];
		UILabel *state = (UILabel *)[cheat_rows[i] viewWithTag:CHEAT_ROW_STATE];

		cheat_rows[i].backgroundColor = on ? CheatGold( 0.22 ) : [UIColor clearColor];
		name.textColor = on ? CheatGold( 1.0 ) : [UIColor colorWithWhite:1.0 alpha:0.92];
		state.text = on ? @"ON" : @"OFF";
		state.textColor = on ? CheatGold( 1.0 ) : [UIColor colorWithWhite:1.0 alpha:0.4];
	}
}

- (void)tapCheatRow:(UIButton *)row
{
	int i = (int)row.tag;
	int on;

	if( !cheatmenu_open || i < 0 || i >= 4 )
		return;

	on = !CheatOn( i );
	switch( i )
	{
	case 0: IOS_CheatSetNoclip( on ); break;
	case 1: IOS_CheatSetNotarget( on ); break;
	case 2: IOS_CheatSetSlowmo( on ); break;
	default: IOS_CheatSetLowgrav( on ); break;
	}

	Haptic( 1 );
	[self updateLabels];
}

- (void)openCheatMenu
{
	if( cheatmenu_open || !IOS_CheatAllowed( ))
		return;

	[self closeWheel:0];
	[self letGoExcept:NULL]; // (closes the tray too)
	[self makeCheatMenu];

	cheatmenu_open = 1;
	toast.hidden = YES;
	[self placeCheatMenu];
	[self updateCheatMenu];
	cheat_panel.hidden = NO;
	[self bringSubviewToFront:cheat_panel];

	// the game holds still while it's open
	IOS_HoldGame( 1 );
	Haptic( 0 );
}

- (void)closeCheatMenu
{
	if( !cheatmenu_open )
		return;

	cheatmenu_open = 0;
	cheat_panel.hidden = YES;
	IOS_HoldGame( 0 );
}

// ---------------------------------------------------------------- LEVEL's list

// A tap on the tray's LEVEL opens this over the game, which holds still
// meanwhile (as for the wheel): the game's chapters in order, numbered, the
// chapter's title and its first map under it, the one being played ticked.
// A tap on one goes there (as a hold of LEVEL does); the X, or a touch
// anywhere off the list, closes it. In the HUD's orange on the wheel's dark
// glass, its heavy letters.

- (void)makeLevelPanel
{
	UIVisualEffectView *glass;

	if( level_panel )
		return;

	level_panel = [[IOSLevelPanel alloc] initWithFrame:CGRectZero];
	level_panel.backgroundColor = [UIColor clearColor];
	level_panel.layer.cornerRadius = 14.0;
	level_panel.layer.borderWidth = 1.5;
	level_panel.layer.borderColor = HudOrange( 0.55 ).CGColor;
	level_panel.clipsToBounds = YES;
	level_panel.hidden = YES;

	glass = [[[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]] autorelease];
	glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	glass.userInteractionEnabled = NO;
	[level_panel addSubview:glass];
	{
		UIView *tint = [[[UIView alloc] init] autorelease];
		tint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		tint.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
		tint.userInteractionEnabled = NO;
		[level_panel addSubview:tint];
	}

	level_title = [[UILabel alloc] initWithFrame:CGRectZero];
	level_title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightHeavy];
	level_title.textColor = HudOrange( 1.0 );
	level_title.adjustsFontSizeToFitWidth = YES;
	level_title.minimumScaleFactor = 0.6;
	[level_panel addSubview:level_title];

	level_close = [[UIButton buttonWithType:UIButtonTypeSystem] retain];
	if( @available( iOS 13.0, * ))
	{
		UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightBold];
		UIImage *x = [UIImage systemImageNamed:@"xmark" withConfiguration:cfg];

		if( x )
			[level_close setImage:x forState:UIControlStateNormal];
	}
	if( ![level_close imageForState:UIControlStateNormal] )
	{
		[level_close setTitle:@"X" forState:UIControlStateNormal];
		level_close.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightHeavy];
	}
	level_close.tintColor = HudOrange( 1.0 );
	[level_close addTarget:self action:@selector(closeLevels) forControlEvents:UIControlEventTouchUpInside];
	[level_panel addSubview:level_close];

	level_table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
	level_table.backgroundColor = [UIColor clearColor];
	level_table.separatorColor = HudOrange( 0.18 );
	level_table.indicatorStyle = UIScrollViewIndicatorStyleWhite;
	level_table.rowHeight = 52.0;
	level_table.dataSource = self;
	level_table.delegate = self;
	[level_panel addSubview:level_table];

	[self addSubview:level_panel];
}

// in the middle, inside the safe area, as tall as it allows
- (void)placeLevelPanel
{
	CGSize size = self.bounds.size;
	UIEdgeInsets in = [self insets];
	CGFloat top = in.top + 8.0;
	CGFloat bottom = in.bottom + 8.0;
	CGFloat w = MIN( 440.0, size.width - in.left - in.right - 40.0 );
	CGFloat h = MAX( 120.0, size.height - top - bottom );

	level_panel.frame = CGRectMake( in.left + ( size.width - in.left - in.right - w ) * 0.5, top, w, h );
	for( UIView *v in level_panel.subviews )
	{
		// the glass and its tint, under all of it
		if( v != level_title && v != level_close && v != level_table )
			v.frame = level_panel.bounds;
	}
	level_title.frame = CGRectMake( 18, 10, w - 70, 26 );
	level_close.frame = CGRectMake( w - 46, 4, 42, 38 );
	level_table.frame = CGRectMake( 0, 46, w, h - 46 );
}

- (void)openLevels
{
	int count = IOS_LevelCount( );

	if( levels_open || count <= 0 || !cheat_on )
		return;

	[self closeWheel:0];
	[self letGoExcept:NULL]; // (closes the tray too)
	[self makeLevelPanel];

	levels_open = 1;
	level_rows = count;
	level_now = IOS_LevelCurrent( );
	level_title.text = [NSString stringWithFormat:@"CHAPTERS  (%d)", count];
	toast.hidden = YES;

	[self placeLevelPanel];
	[level_table reloadData];
	level_panel.hidden = NO;
	[self bringSubviewToFront:level_panel];
	[level_table layoutIfNeeded];

	// the chapter being played in view
	if( level_now >= 0 && level_now < level_rows )
		[level_table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:level_now inSection:0] atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
	else [level_table setContentOffset:CGPointZero animated:NO];

	// the game holds still while it's open
	IOS_HoldGame( 1 );
	Haptic( 0 );
}

- (void)closeLevels
{
	if( !levels_open )
		return;

	levels_open = 0;
	level_rows = 0;
	level_panel.hidden = YES;
	IOS_HoldGame( 0 );
}

static NSString *LevelString( const char *s )
{
	NSString *str = s ? [NSString stringWithUTF8String:s] : nil;

	if( !str && s )
		str = [NSString stringWithCString:s encoding:NSWindowsCP1252StringEncoding];

	return str ? str : @"";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
	return level_rows;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
	UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"chapter"];
	NSInteger row = indexPath.row;
	NSMutableAttributedString *text;
	UIFont *font = [UIFont systemFontOfSize:16 weight:UIFontWeightHeavy];

	if( !cell )
	{
		UIView *sel = [[[UIView alloc] init] autorelease];

		cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"chapter"] autorelease];
		cell.backgroundColor = [UIColor clearColor];
		cell.detailTextLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
		cell.detailTextLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.5];
		cell.tintColor = HudOrange( 1.0 );
		sel.backgroundColor = HudOrange( 0.3 );
		cell.selectedBackgroundView = sel;
	}

	if( row < 0 || row >= level_rows )
	{
		cell.textLabel.text = @"";
		cell.detailTextLabel.text = @"";
		cell.accessoryType = UITableViewCellAccessoryNone;
		return cell;
	}

	// the number in the HUD's orange, then the title
	text = [[[NSMutableAttributedString alloc] initWithString:[NSString stringWithFormat:@"%d.  ", (int)row + 1]
		attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: HudOrange( 1.0 ) }] autorelease];
	[text appendAttributedString:[[[NSAttributedString alloc] initWithString:LevelString( IOS_LevelTitle( (int)row ))
		attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.92] }] autorelease]];
	cell.textLabel.attributedText = text;
	cell.detailTextLabel.text = LevelString( IOS_LevelMap( (int)row ));
	cell.accessoryType = row == level_now ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
	return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
	int row = (int)indexPath.row;

	[tableView deselectRowAtIndexPath:indexPath animated:NO];
	if( !levels_open || row < 0 || row >= level_rows )
		return;

	// the game goes on first, then the chapter's map loads (with the suit
	// and the weapons, as from a hold of LEVEL)
	Haptic( 1 );
	[self closeLevels];
	IOS_GoToLevel( row );
}

// ---------------------------------------------------------------- LIGHT

static UIImage *TemplateImage( const unsigned char *rgba, int w, int h )
{
	UIImage *img = nil;
	CGColorSpaceRef cs;
	CFDataRef data;
	CGDataProviderRef prov;
	CGImageRef cg;

	if( !rgba || w <= 0 || h <= 0 )
		return nil;

	cs = CGColorSpaceCreateDeviceRGB();
	data = CFDataCreate( NULL, rgba, (CFIndex)w * h * 4 );
	prov = CGDataProviderCreateWithCFData( data );
	cg = CGImageCreate( w, h, 8, 32, (size_t)w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, prov, NULL, false, kCGRenderingIntentDefault );
	if( cg )
	{
		// drawn in the button's colour from its shape alone
		img = [[UIImage imageWithCGImage:cg] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
		CGImageRelease( cg );
	}
	CGDataProviderRelease( prov );
	CFRelease( data );
	CGColorSpaceRelease( cs );
	return img;
}

// made once the game's pictures can be read; until then LIGHT is a word
- (void)setupFlashlight
{
	const unsigned char *px[IOSTOUCH_FLASH_PARTS];
	int w[IOSTOUCH_FLASH_PARTS] = { 0 }, h[IOSTOUCH_FLASH_PARTS] = { 0 };
	CGFloat r = buttons[BTN_FLASH].radius, k, total;

	if( flash_group )
		return;

	for( int i = 0; i < IOSTOUCH_FLASH_PARTS; i++ )
		px[i] = IOS_FlashlightIcon( i, &w[i], &h[i] );

	if( !px[IOSTOUCH_FLASH_EMPTY] || !px[IOSTOUCH_FLASH_FULL] )
		return;

	// the lamp and its beam, fitted round the button
	total = w[IOSTOUCH_FLASH_EMPTY] + ( px[IOSTOUCH_FLASH_BEAM] ? w[IOSTOUCH_FLASH_BEAM] : 0 );
	k = MIN( r * 2.6 / total, r * 1.3 / MAX( h[IOSTOUCH_FLASH_EMPTY], 1 ));

	flash_group = [[UIView alloc] initWithFrame:CGRectMake( 0, 0, total * k, h[IOSTOUCH_FLASH_EMPTY] * k )];
	flash_group.center = CGPointMake( r, r );
	flash_group.userInteractionEnabled = NO;

	// the beam shines out of the lamp's head, on its right, as on the HUD
	CGRect lamp = CGRectMake( 0, 0, w[IOSTOUCH_FLASH_EMPTY] * k, h[IOSTOUCH_FLASH_EMPTY] * k );

	flash_empty = [[UIImageView alloc] initWithImage:TemplateImage( px[IOSTOUCH_FLASH_EMPTY], w[IOSTOUCH_FLASH_EMPTY], h[IOSTOUCH_FLASH_EMPTY] )];
	flash_empty.frame = lamp;
	flash_empty.alpha = 0.45;
	[flash_group addSubview:flash_empty];

	flash_full = [[UIImageView alloc] initWithImage:TemplateImage( px[IOSTOUCH_FLASH_FULL], w[IOSTOUCH_FLASH_FULL], h[IOSTOUCH_FLASH_FULL] )];
	flash_full.frame = lamp;
	flash_mask = [[CAShapeLayer layer] retain];
	flash_full.layer.mask = flash_mask;
	[flash_group addSubview:flash_full];

	if( px[IOSTOUCH_FLASH_BEAM] )
	{
		flash_beam = [[UIImageView alloc] initWithImage:TemplateImage( px[IOSTOUCH_FLASH_BEAM], w[IOSTOUCH_FLASH_BEAM], h[IOSTOUCH_FLASH_BEAM] )];
		flash_beam.frame = CGRectMake( w[IOSTOUCH_FLASH_EMPTY] * k, ( h[IOSTOUCH_FLASH_EMPTY] - h[IOSTOUCH_FLASH_BEAM] ) * 0.5 * k, w[IOSTOUCH_FLASH_BEAM] * k, h[IOSTOUCH_FLASH_BEAM] * k );
		[flash_group addSubview:flash_beam];
	}

	// no ring: the lamp itself is the button, glowing like the HUD's
	flash_group.layer.shadowColor = HudOrange( 1.0 ).CGColor;
	flash_group.layer.shadowRadius = 5;
	flash_group.layer.shadowOpacity = 0.85;
	flash_group.layer.shadowOffset = CGSizeZero;
	btn_views[BTN_FLASH].backgroundColor = [UIColor clearColor];
	btn_views[BTN_FLASH].layer.borderWidth = 0.0;
	btn_labels[BTN_FLASH].hidden = YES;
	[btn_views[BTN_FLASH] addSubview:flash_group];
	flash_shown_on = flash_shown_bat = -1;
}

- (void)updateFlashlight
{
	int on = 0, bat = 100;
	UIColor *color;

	[self setupFlashlight];
	if( !flash_group )
		return;

	IOS_FlashlightState( &on, &bat );
	if( on == flash_shown_on && bat == flash_shown_bat )
		return;

	flash_shown_on = on;
	flash_shown_bat = bat;

	// as on the HUD: red under 20%, the charge filling from the right
	color = bat < 20 ? [UIColor colorWithRed:1.0 green:0.2 blue:0.15 alpha:1.0] : HudOrange( 1.0 );
	flash_empty.tintColor = flash_full.tintColor = flash_beam.tintColor = color;

	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	CGFloat w = flash_full.bounds.size.width, h = flash_full.bounds.size.height;
	flash_mask.path = [UIBezierPath bezierPathWithRect:CGRectMake( w * ( 1.0 - bat / 100.0 ), 0, w * bat / 100.0, h )].CGPath;
	[CATransaction commit];

	flash_beam.hidden = !on;
	flash_group.layer.shadowOpacity = on ? 1.0 : 0.6;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
	{
		CGPoint p = [t locationInView:self];
		slot_t *s = [self slotFor:nil];
		int b;

		if( !s )
			continue;

		memset( s, 0, sizeof( *s ));
		s->touch = t;

		// the grace after the overlay went: swallowed
		if( !overlay_shown )
		{
			s->role = ROLE_IGNORE;
			continue;
		}
		s->start = s->last = p;
		s->t0 = CACurrentMediaTime();

		// the button editor: a drag moves a button, DONE and RESET work, nothing else does
		if( edit_mode )
		{
			int eb = [self buttonAt:p];

			if( eb >= 0 && Draggable( eb ))
			{
				s->role = ROLE_EDIT;
				s->button = eb;
				s->off0 = btn_off[eb];
				edit_sel = eb; // picked: the + and - buttons size it
				[self updateLabels];
			}
			else if( eb < 0 && aim_on && Dist( p, aim_view.center ) < IOSTOUCH_AIM_SIZE )
			{
				// the crosshair: dragged to where the shots land
				s->role = ROLE_EDIT_AIM;
				s->off0 = aim_off;
			}
			else if( eb >= 0 && buttons[eb].row == ROW_EDIT )
			{
				s->role = ROLE_BUTTON;
				s->button = eb;
				[self setPressed:eb on:1];
			}
			else
				s->role = ROLE_IGNORE;
			continue;
		}

		// LEVEL's list open: a touch off it closes it, and does nothing else
		// (touches on it stay on it)
		if( levels_open )
		{
			[self closeLevels];
			s->role = ROLE_IGNORE;
			continue;
		}

		// the cheat menu open: the same (its rows are buttons of their own)
		if( cheatmenu_open )
		{
			[self closeCheatMenu];
			s->role = ROLE_IGNORE;
			continue;
		}

		b = [self buttonAt:p];

		// the wheel opened to tap: a slice picks, anywhere else closes it
		if( wheel_open && !wheel_slide )
		{
			int i = [self wheelSliceUnder:p];
			if( i >= 0 )
				wheel_pick = i;
			[self closeWheel:i >= 0];
			s->role = ROLE_IGNORE;
			continue;
		}

		// a camera sequence takes no touches; Action Freeze takes them all
		if( seq != SEQ_NONE )
		{
			s->role = ROLE_IGNORE;
			continue;
		}

		if( freezing && b < 0 )
		{
			s->role = ROLE_LOOK;
			continue;
		}

		// a touch off the open tray closes it, and does nothing else
		if( tray_open && ( b < 0 || buttons[b].row == ROW_MAIN ) && b != BTN_MENU )
		{
			[self closeTray];
			s->role = ROLE_IGNORE;
			continue;
		}

		if( b >= 0 )
		{
			s->role = ROLE_BUTTON;
			s->button = b;
			[self setPressed:b on:1];

			if( buttons[b].kind == KIND_HOLD )
				held_cmds |= BIT_CMD( buttons[b].arg );
		}
		else if( [self inStickZone:p] && ![self stickTaken] )
		{
			s->role = ROLE_STICK;
			[self placeStick:p];
		}
		else
		{
			s->role = ROLE_LOOK;
		}
	}
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	if( freezing )
		[self freezeMoved:touches];

	for( UITouch *t in touches )
	{
		slot_t *s = [self slotFor:t];
		CGPoint p = [t locationInView:self];

		if( !s )
			continue;

		s->moved = MAX( s->moved, Dist( p, s->start ));

		switch( s->role )
		{
		case ROLE_EDIT_AIM:
		{
			CGSize sz = self.bounds.size;
			CGFloat dx = s->off0.x + ( p.x - s->start.x );
			CGFloat dy = s->off0.y + ( p.y - s->start.y );

			aim_off.x = MIN( MAX( dx, -sz.width * 0.45 ), sz.width * 0.45 );
			aim_off.y = MIN( MAX( dy, -sz.height * 0.45 ), sz.height * 0.45 );
			[self updateAim];
			break;
		}
		case ROLE_EDIT:
		{
			int b = s->button;
			CGSize sz = self.bounds.size;
			CGFloat r = BtnRadius( b );
			CGFloat x = btn_base[b].x + s->off0.x + ( p.x - s->start.x );
			CGFloat y = btn_base[b].y + s->off0.y + ( p.y - s->start.y );

			// kept on the screen
			x = MIN( MAX( x, r ), sz.width - r );
			y = MIN( MAX( y, r ), sz.height - r );
			btn_off[b] = CGPointMake( x - btn_base[b].x, y - btn_base[b].y );
			[self place:b at:btn_base[b]];
			break;
		}
		case ROLE_STICK:
			[self moveStick:p];
			break;
		case ROLE_LOOK:
			if( !freezing )
				[self look:s->last to:p];
			break;
		case ROLE_BUTTON:
			if( buttons[s->button].kind == KIND_WHEEL )
			{
				if( wheel_open && wheel_slide )
					[self slideWheel:p];
				else if( !wheel_open && !s->done && Dist( p, s->start ) >= IOSTOUCH_WHEEL_OPEN_SLIDE )
				{
					s->done = 1;
					[self setPressed:s->button on:0];
					[self openWheel:1 from:s->start];
					[self slideWheel:p];
				}
			}
			else if( buttons[s->button].kind == KIND_CAMERA && !freezing )
			{
				CGFloat dx = p.x - s->start.x, dy = p.y - s->start.y;

				if( s->done || burst_on )
					break;

				// sideways: a burst while held; down: Action Freeze; up: the cinematic burst
				if( fabs( dx ) >= IOSTOUCH_CAM_SLIDE && fabs( dx ) > fabs( dy ))
				{
					s->done = 1;
					burst_on = 1;
					burst_count = 0;
					burst_next = 0;
					IOSPhotos_SetBatch( 1 );
				}
				else if( dy >= IOSTOUCH_CAM_FAR && freeze_on )
				{
					s->done = 1;
					[self setPressed:s->button on:0];
					[self startFreeze:s];
				}
				else if( dy <= -IOSTOUCH_CAM_FAR )
				{
					s->done = 1;
					[self setPressed:s->button on:0];
					[self startSequence:SEQ_CINEMA];
				}
			}
			else if( buttons[s->button].look )
				[self look:s->last to:p];
			// (a held button that does not look, like FIRE, ignores the finger moving: it stays held)
			else if( buttons[s->button].kind != KIND_HOLD && !s->off && Dist( p, btn_pos[s->button] ) > BtnRadius( s->button ) + IOSTOUCH_TOUCH_SLOP * 2 )
			{
				// slid off: cancels a tap or a hold
				s->off = 1;
				[self setPressed:s->button on:0];
				if( buttons[s->button].kind == KIND_LEVEL && level_counting )
				{
					level_counting = 0;
					toast_until = 0;
				}
			}
			break;
		default:
			break;
		}

		s->last = p;
	}
}

- (void)endTouch:(UITouch *)t cancelled:(int)cancelled
{
	slot_t *s = [self slotFor:t];
	int open_levels = 0, open_cheats = 0;

	if( !s )
		return;

	if( s->role == ROLE_STICK )
		[self endStick];
	else if( s->role == ROLE_EDIT )
		SaveOffsets( );
	else if( s->role == ROLE_EDIT_AIM )
		SaveAim( );
	else if( s->role == ROLE_BUTTON )
	{
		int b = s->button;
		const button_def_t *def = &buttons[b];
		int tap = !cancelled && !s->off && !s->done;

		[self setPressed:b on:0];

		switch( def->kind )
		{
		case KIND_HOLD:
			held_cmds &= ~BIT_CMD( def->arg );
			break;
		case KIND_TAP:
			if( tap && b == BTN_CS_NUMS )
			{
				cs_nums_open = !cs_nums_open;
				[self updateShown];
				[self updateLabels];
			}
			else if( tap && b == BTN_CS_SCORE )
			{
				cs_scores_on = !cs_scores_on;
				QueueAction( cs_scores_on ? IOSTOUCH_ACT_CS_SCORE_ON : IOSTOUCH_ACT_CS_SCORE_OFF );
				[self updateLabels];
			}
			else if( tap && buttons[b].row == ROW_CSNUM )
			{
				// a menu digit: pick it; the row stays open (123 folds it away)
				QueueAction( def->arg );
			}
			else if( tap && b == BTN_FREEZE_X )
				[self endCamera];
			else if( tap && IsUserButton( b ))
				[self runUser:b];
			else if( tap )
				QueueAction( def->arg );
			break;
		case KIND_MENU:
			if( tap )
			{
				if( tray_open )
					[self closeTray];
				else
					QueueAction( def->arg );
			}
			break;
		case KIND_TRAY:
			if( tap )
				[self tapTray:b];
			break;
		case KIND_WHEEL:
			if( wheel_open && wheel_slide )
				[self closeWheel:!cancelled];
			else if( tap )
				QueueAction( def->arg );
			break;
		case KIND_CAMERA:
			if( burst_on )
			{
				burst_on = 0;
				IOSPhotos_SetBatch( 0 );
			}
			else if( tap )
				[self takePhoto:0];
			break;
		case KIND_HOLDACT:
			// a tap: the game's Save / Load Game menu (held, the quick one)
			if( tap && !( b == BTN_QLOAD && [self savePending] ))
				QueueAction( b == BTN_QSAVE ? IOSTOUCH_ACT_SAVEMENU : IOSTOUCH_ACT_LOADMENU );
			break;
		case KIND_LEVEL:
			if( level_counting && !cancelled && !s->off && btn_shown[b] )
			{
				IOS_GoToLevel( level_index );
				[self closeTray];
			}
			else if( tap && btn_shown[b] )
				open_levels = 1;
			level_counting = 0;
			toast_until = 0;
			break;
		case KIND_CHEAT:
			// a tap (a hold switches the cheat): its menu, the cheat on or not
			if( tap && IOS_CheatAllowed( ))
				open_cheats = 1;
			else if( tap )
				[self showToast:@"Cheats are for single player games"];
			break;
		default:
			break;
		}
	}

	memset( s, 0, sizeof( *s ));

	// (once this touch is let go: opening lets go of the others)
	if( open_levels )
		[self openLevels];
	if( open_cheats )
		[self openCheatMenu];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
		[self endTouch:t cancelled:0];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for( UITouch *t in touches )
		[self endTouch:t cancelled:1];
}

- (void)releaseAll
{
	[self closeWheel:0];
	[self closeLevels];
	[self closeCheatMenu];

	for( int i = 0; i < IOSTOUCH_MAX_TOUCHES; i++ )
	{
		if( slots[i].touch )
			[self endTouch:slots[i].touch cancelled:1];
	}

	held_cmds = 0;
	look_yaw = look_pitch = 0;
	level_counting = 0;
	toast.hidden = YES;
	if( freezing || seq != SEQ_NONE || burst_on )
		[self endCamera];
	[self endStick];
	edit_mode = 0;
	[self closeTray];
}

// once a frame: the hold rings, and what a finished hold does
- (void)updateHolds
{
	CFTimeInterval now = CACurrentMediaTime();

	[self cameraFrame];

	// the list closes itself once the cheat or single player is over
	if( levels_open && ( !cheat_on || IOS_LevelCount( ) <= 0 ))
		[self closeLevels];
	if( cheatmenu_open && ( !IOS_CheatAllowed( ) || !btn_shown[BTN_CHEAT] ))
		[self closeCheatMenu];

	if( level_counting )
	{
		int count = IOS_LevelCount( );

		if( count <= 0 )
			level_counting = 0;
		else
		{
			if( now >= level_next )
			{
				level_index = ( level_index + 1 ) % count;
				level_next = now + IOSTOUCH_LEVEL_STEP;
				Haptic( 1 );
			}

			toast.text = [NSString stringWithFormat:@"Chapter %d of %d: %s", level_index + 1, count, IOS_LevelTitle( level_index )];
			toast.hidden = NO;
			toast_until = now + IOSTOUCH_LEVEL_STEP;
		}
	}

	if( !toast.hidden && now > toast_until )
		toast.hidden = YES;

	for( int i = 0; i < IOSTOUCH_MAX_TOUCHES; i++ )
	{
		slot_t *s = &slots[i];
		const button_def_t *def;
		CGFloat f;

		if( !s->touch || s->role != ROLE_BUTTON || s->off || s->done )
			continue;

		def = &buttons[s->button];

		if( def->hold <= 0 )
			continue;

		f = ( now - s->t0 ) / def->hold;
		[CATransaction begin];
		[CATransaction setDisableActions:YES];
		btn_rings[s->button].strokeEnd = fmin( f, 1.0 );
		[CATransaction commit];

		if( f < 1.0 )
			continue;

		s->done = 1;
		Haptic( 0 );

		switch( s->button )
		{
		case BTN_MENU:
			tray_open = 1;
			gyro_row_open = 0;
			[self updateShown];
			[self updateLabels];
			break;
		case BTN_TRAY_OPACITY:
			// held: back to full strength
			[self setOpacity:1.0f];
			[[NSUserDefaults standardUserDefaults] setFloat:ctrl_opacity forKey:KEY_OPACITY];
			[self showToast:@"Controls back to full strength"];
			[self updateLabels];
			break;
		case BTN_TRAY_FPS:
			// held: 60 or 120 frames a second (the lift then does nothing)
			max_fps = max_fps == 120 ? 60 : 120;
			[[NSUserDefaults standardUserDefaults] setInteger:max_fps forKey:KEY_MAX_FPS];
			ApplyMaxFps( );
			[self showToast:max_fps == 120 ? @"120 FPS: smoother, uses more battery" : @"60 FPS: cooler, uses less battery"];
			[self updateLabels];
			break;
		case BTN_TRAY_SENS:
			// held: back to the default
			look_sens_i = LOOK_SENS_DEFAULT;
			[[NSUserDefaults standardUserDefaults] setFloat:look_sens[look_sens_i] forKey:KEY_LOOK_SENS];
			[self showToast:[NSString stringWithFormat:@"Look sensitivity back to the default, %gx", look_sens[look_sens_i]]];
			[self updateLabels];
			break;
		case BTN_TRAY_GYRO:
			gyro_row_open = 1;
			cam_row_open = opacity_open = 0;
			[self updateShown];
			[self updateLabels];
			break;
		case BTN_CHEAT:
			[self setCheat:!cheat_on];
			break;
		case BTN_NEXTWPN:
			[self setPressed:BTN_NEXTWPN on:0];
			if( !wheel_open )
				[self openWheel:0 from:s->start];
			break;
		case BTN_CAMERA:
			if( freezing )
				break;
			[self setPressed:BTN_CAMERA on:0];
			if( s->moved < IOSTOUCH_CAM_SLIDE )
				[self startSequence:SEQ_SELFIE];
			break;
		case BTN_TRAY_CAM:
			cam_row_open = 1;
			opacity_open = 0;
			gyro_row_open = 0;
			[self updateShown];
			[self updateLabels];
			break;
		case BTN_TRAY_LEVEL:
			level_counting = 1;
			level_index = 0;
			level_next = now + IOSTOUCH_LEVEL_STEP;
			break;
		case BTN_QLOAD:
			// SAVE wins a tie: no quick load while SAVE is held too
			if( ![self savePending] )
				QueueAction( def->arg );
			break;
		default:
			QueueAction( def->arg );
			break;
		}
	}
}

// SAVE held (not slid off, not fired yet): LOAD gives way to it
- (int)savePending
{
	for( int i = 0; i < IOSTOUCH_MAX_TOUCHES; i++ )
	{
		slot_t *s = &slots[i];

		if( s->touch && s->role == ROLE_BUTTON && s->button == BTN_QSAVE && !s->off && !s->done )
			return 1;
	}

	return 0;
}

// Once per engine frame while the overlay shows: the FPS readout counts the
// frames drawn over IOSTOUCH_FPS_PERIOD; time out of the game (menus,
// loading) doesn't count, it starts afresh (restart)
- (void)countFrame:(CFTimeInterval)now restart:(int)restart
{
	static CFTimeInterval t0;
	static int frames, shown = -1;

	if( !show_fps || restart || t0 <= 0 )
	{
		t0 = show_fps && !restart ? now : 0;
		frames = 0;
		if( restart )
			shown = -1;
	}
	else
	{
		frames++;
		if( now - t0 >= IOSTOUCH_FPS_PERIOD )
		{
			shown = (int)lround( frames / ( now - t0 ));
			t0 = now;
			frames = 0;
		}
	}

	if( shown != fps_label_shown )
	{
		fps_label_shown = shown;
		fps_label.text = shown < 0 ? @"-- FPS" : [NSString stringWithFormat:@"%d FPS", shown];
	}
}

// for the gyro's TOUCH mode: a thumb on the stick, on the look area, or on
// a button a drag looks through
- (int)gyroThumbDown
{
	for( int i = 0; i < IOSTOUCH_MAX_TOUCHES; i++ )
	{
		slot_t *s = &slots[i];

		if( !s->touch )
			continue;

		if( s->role == ROLE_STICK || s->role == ROLE_LOOK || ( s->role == ROLE_BUTTON && buttons[s->button].look ))
			return 1;
	}

	return 0;
}

@end

// ---------------------------------------------------------------- per frame

static IOSTouchOverlay *overlay;

// Just after the overlay goes (MENU opened the game menu), it keeps taking
// touches for a moment, so a second tap on MENU can't land on the menu's
// own buttons under it (its quit X sits right there)
#define IOSTOUCH_HIDE_GRACE 0.5
#define IOSTOUCH_SHOW_TIME  0.35
static CFTimeInterval hide_grace_until;

// TAPS: where each touch really went down (a white ring, here) next to
// where the game got it (a red cross, drawn by the engine), to check that
// taps land where they should, in the menus above all. A recognizer on
// the window sees every touch without taking any from SDL or the buttons.
static UIView *taps_view;
static UIButton *console_close; // CLOSE, while the console is open

@interface IOSTapProbe : UIGestureRecognizer <UIGestureRecognizerDelegate>
@end

@implementation IOSTapProbe
- (instancetype)init
{
	if(( self = [super initWithTarget:nil action:NULL] ))
	{
		self.cancelsTouchesInView = NO;
		self.delaysTouchesBegan = NO;
		self.delaysTouchesEnded = NO;
		self.delegate = self;
	}
	return self;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other
{
	return YES;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	[super touchesBegan:touches withEvent:event];

	if( !show_taps || !taps_view )
		return;

	for( UITouch *t in touches )
	{
		CGPoint p = [t locationInView:taps_view];
		CAShapeLayer *ring = [CAShapeLayer layer];
		CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];

		ring.frame = CGRectMake( p.x - 22, p.y - 22, 44, 44 );
		ring.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake( 2, 2, 40, 40 )].CGPath;
		ring.fillColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
		ring.strokeColor = [UIColor whiteColor].CGColor;
		ring.lineWidth = 2.5;
		ring.opacity = 0.0;

		fade.fromValue = @1.0;
		fade.toValue = @0.0;
		fade.duration = 1.5;

		[CATransaction begin];
		[CATransaction setCompletionBlock:^{ [ring removeFromSuperlayer]; }];
		[taps_view.layer addSublayer:ring];
		[ring addAnimation:fade forKey:@"fade"];
		[CATransaction commit];
	}
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	[super touchesEnded:touches withEvent:event];
	[self allUp:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	[super touchesCancelled:touches withEvent:event];
	[self allUp:event];
}

// never a gesture: once every finger is up it gives up, to start again
- (void)allUp:(UIEvent *)event
{
	for( UITouch *t in [event allTouches] )
	{
		if( t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled )
			return;
	}
	self.state = UIGestureRecognizerStateFailed;
}
@end

int IOSTouch_ShowTaps( void )
{
	return show_taps;
}

// TAPS is off the tray now that the menus take taps right; the console
// command ios_taps (ios_touch_glue.c) still switches it
void IOSTouch_SetShowTaps( int on )
{
	show_taps = on;
	[[NSUserDefaults standardUserDefaults] setBool:show_taps forKey:KEY_SHOW_TAPS];
}

static UIWindow *probed; // the window IOSTapProbe watches

void Sys_PrintLog( const char *msg ); // engine.log (common/system.h)

// The screen's refresh rate asked for: 60, or 120 on ProMotion screens
// (Info.plist's CADisableMinimumFrameDurationOnPhone lets an iPhone ask
// more than 60). The engine's fps_max follows it (IOSTouch_MaxFps), and
// with vsync the frames follow the screen.
@interface IOSFrameRate : NSObject
{
@public
	CADisplayLink *link;
	CFTimeInterval start;
	int ticks;
}
- (void)tick:(CADisplayLink *)l;
@end

@implementation IOSFrameRate
// (for the log: the rate the screen really runs at, once after each change)
- (void)tick:(CADisplayLink *)l
{
	if( start == 0.0 )
	{
		start = l.timestamp;
		return;
	}
	if( ticks < 0 )
		return;
	ticks++;
	if( l.timestamp - start >= 5.0 )
	{
		char line[128];
		snprintf( line, sizeof( line ), "iOS: the screen runs at %.0f Hz\n", ticks / ( l.timestamp - start ));
		Sys_PrintLog( line );
		ticks = -1;
	}
}
@end

static IOSFrameRate *frame_rate;

static void ApplyMaxFps( void )
{
	char line[160];

	if( !frame_rate )
	{
		frame_rate = [[IOSFrameRate alloc] init];
		frame_rate->link = [[CADisplayLink displayLinkWithTarget:frame_rate selector:@selector(tick:)] retain];
		[frame_rate->link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
	}

	if( @available( iOS 15.0, * ))
		frame_rate->link.preferredFrameRateRange = CAFrameRateRangeMake( max_fps == 120 ? 80.0f : 60.0f, max_fps, max_fps );
	else
		frame_rate->link.preferredFramesPerSecond = max_fps;

	snprintf( line, sizeof( line ), "iOS: asked the screen for %d Hz (it can do %ld; Low Power Mode %s)\n", max_fps,
		(long)[UIScreen mainScreen].maximumFramesPerSecond, [NSProcessInfo processInfo].lowPowerModeEnabled ? "on: 60 at most" : "off" );
	Sys_PrintLog( line );
	frame_rate->start = 0.0;
	frame_rate->ticks = 0;
}

int IOSTouch_ShowFps( void )
{
	return show_fps;
}

int IOSTouch_MaxFps( void )
{
	static int loaded;

	// (before the overlay's first frame too: the engine asks from the start)
	if( !loaded )
	{
		max_fps = [[NSUserDefaults standardUserDefaults] integerForKey:KEY_MAX_FPS] == 120 ? 120 : 60;
		loaded = 1;
	}
	return max_fps;
}

static UIView *HostView( void *window )
{
	SDL_SysWMinfo info;

	SDL_VERSION( &info.version );
	if( !window || !SDL_GetWindowWMInfo( window, &info ) || info.subsystem != SDL_SYSWM_UIKIT )
		return nil;

	return info.info.uikit.window.rootViewController.view;
}

static void GyroFrame( void )
{
	UIInterfaceOrientation o = UIInterfaceOrientationUnknown;
	CFTimeInterval now = CACurrentMediaTime();
	int active = [UIApplication sharedApplication].applicationState == UIApplicationStateActive;
	int side, ok, use;
	double yaw, pitch;

	if( @available( iOS 13.0, * ))
	{
		UIWindowScene *scene = overlay.window.windowScene;
		o = scene ? scene.interfaceOrientation : UIInterfaceOrientationUnknown;
	}
	else
	{
		o = [UIApplication sharedApplication].statusBarOrientation;
	}

	side = o == UIInterfaceOrientationLandscapeLeft ? 1 : ( o == UIInterfaceOrientationLandscapeRight ? -1 : 0 );
	if( side != 0 && gyro_last_side != 0 && side != gyro_last_side )
		gyro_turned_round = now;
	if( side != 0 )
		gyro_last_side = side;

	GyroRun( overlay_shown && active && side != 0 && gyro_mode != GYRO_OFF && motion.deviceMotionAvailable );

	os_unfair_lock_lock( &gyro_lock );
	gyro_side_q = side;
	yaw = gyro_yaw;
	pitch = gyro_pitch;
	gyro_yaw = gyro_pitch = 0.0;
	os_unfair_lock_unlock( &gyro_lock );

	ok = gyro_running && ( gyro_mode == GYRO_ALWAYS || [overlay gyroThumbDown] ) && !tray_open && !levels_open && !cheatmenu_open && !freezing && seq == SEQ_NONE
		&& now - gyro_turned_round >= IOSTOUCH_GYRO_TURN_HOLD;
	use = ok && gyro_was_ok && now - gyro_last_frame <= IOSTOUCH_GYRO_MAX_FRAME;
	gyro_was_ok = ok;
	gyro_last_frame = now;

	if( !use )
		return;

	// 1.0x turns the view exactly as far as the phone turned
	look_yaw += yaw * gyro_sens[gyro_sens_i];
	look_pitch -= pitch * gyro_sens[gyro_sens_i];
}

void IOSTouch_Frame( void *window, int ingame, int console )
{
	@autoreleasepool
	{
		UIView *host = HostView( window );

		if( !host )
			return;

		if( !overlay )
		{
			LoadSettings();
			ApplyMaxFps( );
			motion = [[CMMotionManager alloc] init];
			motion_queue = [[NSOperationQueue alloc] init];
			motion_queue.maxConcurrentOperationCount = 1;
			motion_queue.qualityOfService = NSQualityOfServiceUserInteractive;

			overlay = [[IOSTouchOverlay alloc] initWithFrame:host.bounds];
			overlay.hidden = YES;
		}

		// SDL may make its view again
		if( overlay.superview != host )
		{
			[overlay removeFromSuperview];
			overlay.frame = host.bounds;
			[host addSubview:overlay];
		}
		[host bringSubviewToFront:overlay];

		if( !taps_view )
		{
			taps_view = [[UIView alloc] initWithFrame:host.bounds];
			taps_view.userInteractionEnabled = NO;
			taps_view.backgroundColor = [UIColor clearColor];
		}
		if( taps_view.superview != host )
		{
			[taps_view removeFromSuperview];
			[host addSubview:taps_view];
		}
		taps_view.frame = host.bounds;
		[host bringSubviewToFront:taps_view];

		// the console's way out: the system keyboard has no Escape
		if( !console_close )
		{
			console_close = [[UIButton buttonWithType:UIButtonTypeSystem] retain];
			[console_close setTitle:@"CLOSE" forState:UIControlStateNormal];
			[console_close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
			console_close.titleLabel.font = [UIFont boldSystemFontOfSize:15];
			console_close.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
			console_close.layer.cornerRadius = 10;
			console_close.layer.borderWidth = 1;
			console_close.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.45].CGColor;
			[console_close addTarget:overlay action:@selector( closeConsole ) forControlEvents:UIControlEventTouchUpInside];
		}
		if( console_close.superview != host )
		{
			[console_close removeFromSuperview];
			[host addSubview:console_close];
		}
		console_close.hidden = !console;
		if( console )
		{
			UIEdgeInsets in = [overlay insets];
			console_close.frame = CGRectMake( host.bounds.size.width - in.right - 96, in.top + 8, 84, 40 );
			[host bringSubviewToFront:console_close];
		}

		if( host.window && probed != host.window )
		{
			IOSTapProbe *probe = [[IOSTapProbe alloc] init];
			[host.window addGestureRecognizer:probe];
			[probe release];
			probed = host.window;
		}

		if( ingame != overlay_shown )
		{
			overlay_shown = ingame;

			if( !ingame )
			{
				[overlay releaseAll];
				hide_grace_until = CACurrentMediaTime() + IOSTOUCH_HIDE_GRACE;
				overlay.alpha = 0.02; // (still takes touches, all ignored)
			}
			else
			{
				// back in: the buttons fade in (after a fade-in from black,
				// a chapter's start, they come up as the scene does)
				hide_grace_until = 0;
				if( cs_scores_on )
					QueueAction( IOSTOUCH_ACT_CS_SCORE_OFF ); // left on over a menu: off
				cs_nums_open = cs_scores_on = 0;
				edit_mode = 0;
				[overlay updateShown];
				[overlay updateLabels];
				if( overlay.hidden )
					overlay.alpha = 0.0;
				overlay.hidden = NO;

				// once, the first time in game: the crash guard chose the old graphics
				{
					static int fallback_told;

					if( !fallback_told && IOS_Angle_FellBack( ))
					{
						fallback_told = 1;
						[overlay showToast:@"New graphics failed last time: using the old ones"];
					}
				}
				[UIView animateWithDuration:IOSTOUCH_SHOW_TIME delay:0 options:UIViewAnimationOptionBeginFromCurrentState
					animations:^{ overlay.alpha = 1.0; } completion:nil];
			}
		}

		if( !overlay_shown && !overlay.hidden && CACurrentMediaTime() >= hide_grace_until )
		{
			overlay.hidden = YES;
			overlay.alpha = 1.0;
		}

		if( !CGRectEqualToRect( overlay.bounds, overlay->laid_out_for )
			|| !UIEdgeInsetsEqualToEdgeInsets( [overlay insets], overlay->laid_out_insets ))
			[overlay layoutButtons];

		if( overlay_shown )
		{
			[overlay updateHolds];
			[overlay updateFlashlight];
		}
		[overlay countFrame:CACurrentMediaTime() restart:!overlay_shown];

		GyroFrame();
	}
}

void IOSTouch_KeepAwake( int on )
{
	static int awake = -1;

	if( on == awake )
		return;

	awake = on;
	[UIApplication sharedApplication].idleTimerDisabled = on ? YES : NO;
}

int IOS_TouchShown( void )
{
	return overlay_shown;
}

int IOSTouch_PopCustom( char *buf, int size )
{
	NSString *c;

	if( !custom_q.count || size < 2 )
		return 0;

	c = [[custom_q.firstObject retain] autorelease]; // (it goes out of the queue next)
	[custom_q removeObjectAtIndex:0];
	strlcpy( buf, c.UTF8String, size );
	return 1;
}

int IOSTouch_BunnyHop( void )
{
	return bhop;
}

unsigned int IOSTouch_HeldCommands( void )
{
	return overlay_shown ? held_cmds : 0;
}

int IOSTouch_PopAction( void )
{
	int action;

	if( actions_head == actions_tail )
		return IOSTOUCH_ACT_NONE;

	action = actions[actions_head];
	actions_head = ( actions_head + 1 ) % IOSTOUCH_MAX_ACTIONS;
	return action;
}

void IOSTouch_ShowMessage( const char *text )
{
	if( overlay )
		[overlay showToast:@( text )];
}

void IOSTouch_CameraFeedback( int burst )
{
	if( !overlay )
		return;

	[overlay flash:burst];
	AudioServicesPlaySystemSound( burst ? 1104 : 1108 );
	Haptic( 0 );
}

UIView *IOSTouch_OverlayView( void )
{
	return overlay;
}

void IOSTouch_ToggleCheat( void )
{
	if( !overlay )
		return;

	if( !cheat_on && !show_cheat )
	{
		show_cheat = 1;
		[[NSUserDefaults standardUserDefaults] setBool:YES forKey:KEY_SHOW_CHEAT];
	}

	[overlay setCheat:!cheat_on];
}

void IOSTouch_TakeLook( float *yaw, float *pitch )
{
	*yaw = look_yaw;
	*pitch = look_pitch;
	look_yaw = look_pitch = 0.0f;
}

/*
IOSTouch_Detach

The engine is about to close its window (a game switch, or Quit back to
Choose a game). Our overlay lives inside SDL's view and our tap probe on its
window: take them out first. Left there, the next change to them (the next
game's IOSTouch_Frame moving the overlay over, a box closing) lays out SDL's
dead view controller, which reads its freed SDL_Window and crashes.
*/
void IOSTouch_Detach( void )
{
	@autoreleasepool
	{
		if( !overlay )
			return;

		// a box we put up over the game (GAMES' question) goes with it
		UIViewController *vc = overlay.window.rootViewController;
		if( vc.presentedViewController )
			[vc dismissViewControllerAnimated:NO completion:nil];

		[overlay closeTray];
		overlay.hidden = YES;
		overlay_shown = 0;
		[overlay removeFromSuperview];
		[taps_view removeFromSuperview];
		[console_close removeFromSuperview];

		for( UIGestureRecognizer *g in [[probed.gestureRecognizers copy] autorelease] )
		{
			if( [g isKindOfClass:[IOSTapProbe class]] )
				[probed removeGestureRecognizer:g];
		}
		probed = nil;
	}
}



























