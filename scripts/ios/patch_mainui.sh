#!/bin/bash
# Phone-sized tweaks to mainui_cpp, the engine's menus (3rdparty/mainui) and
# Counter-Strike's copy of them, applied at build time so both submodules
# stay as upstream has them. Each fails loudly if upstream code moved.

# The top-right minimize and close buttons are for desktop windows: an iOS
# app is closed the iOS way. Neither is shown (Quit stays in the list).
patch_menu_buttons() {
	perl -pi -e 's/^\s*AddItem\( (minimizeBtn|quitButton) \);\s*$//' "$1/menus/Main.cpp"
	if grep -qE 'AddItem\( (minimizeBtn|quitButton) \)' "$1/menus/Main.cpp"; then
		echo "menu buttons patch didn't apply to $1"
		return 1
	fi
}

# The menus are laid out for a 768 pixel tall screen; a phone held sideways
# is about half that, so their text comes out small. Text a quarter bigger.
MENU_TEXT_SCALE=${MENU_TEXT_SCALE:-1.25}
patch_menu_text() {
	local f="$1/font/FontRenderer.h"
	perl -pi -e 'if( /^(#define\s+UI_(CONSOLE|SMALL|SMALLER|TINY|MED|BIG)_CHAR_(WIDTH|HEIGHT)\s+)(\d+)/ ) { $_ = $1 . int( $4 * '"$MENU_TEXT_SCALE"' + 0.5 ) . "\n"; }' "$f"
	if grep -qE 'UI_MED_CHAR_HEIGHT\s+26\b' "$f"; then
		echo "menu text patch didn't apply to $f"
		return 1
	fi
}
