#pragma once
#include "settings.h"
#include <stdbool.h>

/* True when the Wayland display is WayStep's, unless ZIGONAUT_UI=gtk. */
bool zws_wanted(void);
/* Runs the WayStep frontend (waystep.zig) on the loaded settings, which its
 * Preferences window edits and saves, until its window closes. Returns the
 * exit status, or a negative value when it could not start and GTK should. */
int zws_run(Settings *settings);
