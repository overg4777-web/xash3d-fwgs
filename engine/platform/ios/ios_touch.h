/*
ios_touch.h - iOS touch controls overlay (UIKit), shared with the engine glue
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
#ifndef IOS_TOUCH_H
#define IOS_TOUCH_H

// Commands held while a button or the stick is down, run as +cmd / -cmd
// so they work whatever keys the player has bound
enum
{
	IOSTOUCH_CMD_ATTACK,
	IOSTOUCH_CMD_ATTACK2,
	IOSTOUCH_CMD_DUCK,
	IOSTOUCH_CMD_USE,
	IOSTOUCH_CMD_JUMP,
	IOSTOUCH_CMD_RELOAD,
	IOSTOUCH_CMD_FORWARD,
	IOSTOUCH_CMD_BACK,
	IOSTOUCH_CMD_MOVELEFT,
	IOSTOUCH_CMD_MOVERIGHT,
	IOSTOUCH_CMD_SPEED, // walk: held while the stick is used off the run marker
	IOSTOUCH_CMD_COUNT
};

// One-shot actions, run once each
enum
{
	IOSTOUCH_ACT_NONE,
	IOSTOUCH_ACT_NEXTWEAPON,
	IOSTOUCH_ACT_FLASHLIGHT,
	IOSTOUCH_ACT_QUICKSAVE,
	IOSTOUCH_ACT_QUICKLOAD,
	IOSTOUCH_ACT_ESCAPE,
	IOSTOUCH_ACT_CONSOLE,
	IOSTOUCH_ACT_SAVEMENU, // SAVE tapped: the game's Save Game menu
	IOSTOUCH_ACT_LOADMENU, // LOAD tapped: its Load Game menu
	IOSTOUCH_ACT_GAMES, // end the game (a next one was picked, see IOS_PresentSwitch)
	IOSTOUCH_ACT_PAUSE, // single player paused while "Switch game" is up...
	IOSTOUCH_ACT_UNPAUSE, // ...and on again after its Cancel
	// Counter-Strike buttons (only shown in the cstrike game)
	IOSTOUCH_ACT_CS_BUY,
	IOSTOUCH_ACT_CS_DROP,
	IOSTOUCH_ACT_CS_TEAM,
	IOSTOUCH_ACT_CS_SCORE_ON, // the scoreboard button: +showscores...
	IOSTOUCH_ACT_CS_SCORE_OFF, // ...and -showscores
	IOSTOUCH_ACT_CS_RADIO1,
	IOSTOUCH_ACT_CS_RADIO2,
	IOSTOUCH_ACT_CS_RADIO3,
	IOSTOUCH_ACT_CS_SLOT1, // menu digits 1..9, then 0 (slot10)
	IOSTOUCH_ACT_CS_SLOT2,
	IOSTOUCH_ACT_CS_SLOT3,
	IOSTOUCH_ACT_CS_SLOT4,
	IOSTOUCH_ACT_CS_SLOT5,
	IOSTOUCH_ACT_CS_SLOT6,
	IOSTOUCH_ACT_CS_SLOT7,
	IOSTOUCH_ACT_CS_SLOT8,
	IOSTOUCH_ACT_CS_SLOT9,
	IOSTOUCH_ACT_CS_SLOT10,
	IOSTOUCH_ACT_CUSTOM, // a button with a command of the player's own: see IOSTouch_PopCustom
};

// Once per engine frame. window is the SDL_Window; ingame says whether the
// player is in a running game with nothing (menu, console) in front of it.
// The overlay shows only then; otherwise touches go to SDL as mouse clicks.
// console: the console is open (a CLOSE button shows, as the system
// keyboard has no Escape).
void IOSTouch_Frame( void *window, int ingame, int console );

// Bits (1 << IOSTOUCH_CMD_*) of the commands held right now
unsigned int IOSTouch_HeldCommands( void );

// MENU's tray BHOP is on: a held JUMP hops again on every landing
int IOSTouch_BunnyHop( void );

// The command line (console commands, ';' between them) a CUSTOM action runs: 1 if there is one
int IOSTouch_PopCustom( char *buf, int size );

// The next queued one-shot action, IOSTOUCH_ACT_NONE when there are none
int IOSTouch_PopAction( void );

// View turn since the last call in degrees, from look drags and the gyro
// (yaw: + turns left, pitch: + looks down)
void IOSTouch_TakeLook( float *yaw, float *pitch );

// Keeps the screen on while a game runs (a multiplayer host freezes for
// everyone if the phone locks)
void IOSTouch_KeepAwake( int on );

// The console word "sithewok": switches the cheat, and shows its button
void IOSTouch_ToggleCheat( void );

// MENU's tray FPS held: 60 or 120 frames a second (remembered, 60 at first);
// the engine's fps_max follows it
int IOSTouch_MaxFps( void );

// MENU's tray FPS tapped: the overlay's FPS readout shows (the engine's
// own, cl_showfps, is kept off meanwhile)
int IOSTouch_ShowFps( void );

// TAPS: the touch debugging marks are on (console: ios_taps 0/1)
int IOSTouch_ShowTaps( void );
void IOSTouch_SetShowTaps( int on );

// engine side (ios_touch_glue.c)
int IOS_IsCounterStrike( void ); // the running game is cstrike
void IOS_TouchFrame( void );
void IOS_TouchGetMove( float *pitch, float *yaw );

// Photo kinds, also the bits of the PHOTO option
enum
{
	IOSTOUCH_PHOTO_CLEAN   = 1, // the scene, no HUD
	IOSTOUCH_PHOTO_HUD     = 2, // as seen, with the HUD
	IOSTOUCH_PHOTO_HUDBTNS = 4, // with the HUD and the touch buttons
};

// overlay side (ios_touch.m), for the photos
void IOSTouch_ShowMessage( const char *text );
void IOSTouch_CameraFeedback( int burst );
#ifdef __OBJC__
@class UIView;
UIView *IOSTouch_OverlayView( void );
#endif

// saving (ios_photos.m): the engine wrote one frame to path
void IOSPhotos_SaveFile( const char *path, int kind, int burst );
void IOSPhotos_SetBatch( int on );
void IOSPhotos_AskAccess( void );

// engine side (ios_photo.c)
int IOS_PhotoCameraAllowed( void );
int IOS_PhotoCameraActive( void );
void IOS_PhotoCameraEnd( void );
int IOS_PhotoSelfieBegin( void );
void IOS_PhotoSelfieShot( int i, int n );
int IOS_PhotoFreezeBegin( void );
void IOS_PhotoFreezeMove( float dx, float dy, float panx, float pany, float zoom );
int IOS_PhotoOrbitBegin( void );
void IOS_PhotoOrbitShot( int i, int n );
void IOS_PhotoCapture( int kind, int burst );
int IOS_PhotoBusy( void );

// the weapon wheel (ios_weapons.c)
typedef struct
{
	int id;
	const char *name;
	int clip;       // -1 unknown or none
	int reserve;    // -1 for weapons without ammo
	int has_ammo;
	int current;
} ios_wheel_item_t;

void IOS_WeaponsUserMsg( const char *name, int size, const void *data );
int IOS_WeaponList( ios_wheel_item_t *out, int max );
void IOS_WeaponSelect( int id );
void IOS_WeaponNext( void );
const char *IOS_WeaponDisplayName( const char *classname );
const unsigned char *IOS_WeaponIcon( int id, int *w, int *h );

// the flashlight's HUD pictures and state, for the LIGHT button
enum { IOSTOUCH_FLASH_EMPTY, IOSTOUCH_FLASH_FULL, IOSTOUCH_FLASH_BEAM, IOSTOUCH_FLASH_PARTS };
const unsigned char *IOS_FlashlightIcon( int part, int *w, int *h );
void IOS_FlashlightState( int *on, int *battery );
int IOS_HudHidesSprite( const char *sprite, int left, int top, int right, int bottom );

// whether the touch controls are up (ios_touch.m)
int IOS_TouchShown( void );

// holds a single player game still (the wheel), ios_photo.c
void IOS_HoldGame( int on );

// before the engine runs again in the same process (launcher.c)
void IOS_WeaponsForget( void );
void IOS_PhotoForget( void );
void IOS_CheatForget( void );

// engine side (ios_cheats.c), single player only
void IOS_CheatInit( void );
void IOS_CheatFrame( void );
int IOS_CheatAllowed( void );
void IOS_CheatSet( int on );
int IOS_CheatNoclip( void );
int IOS_CheatNotarget( void );
void IOS_CheatSetNoclip( int on );
void IOS_CheatSetNotarget( int on );
int IOS_CheatSlowmo( void );
int IOS_CheatLowgrav( void );
void IOS_CheatSetSlowmo( int on );
void IOS_CheatSetLowgrav( int on );
void IOS_CheatExtrasOff( void );
int IOS_LevelCount( void );
const char *IOS_LevelTitle( int i );
const char *IOS_LevelMap( int i );
int IOS_LevelCurrent( void );
void IOS_GoToLevel( int i );

#endif // IOS_TOUCH_H



