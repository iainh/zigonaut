#pragma once
#include <glib.h>

/* GTK-free, so the WayStep frontend (waystep.zig) can share it. */
typedef struct _GtkWindow GtkWindow;

#define ZGTK_MAX_PROFILES 32
/* Colour overrides: foreground, background, cursor, then ANSI 0-15. */
#define ZGTK_PALETTE_SIZE 19
typedef struct {
    char name[128], shell[4096], command[4096], directory[4096];
} Profile;

typedef struct {
    char font[256];
    char pipe_command[4096]; /* Empty copies command output instead of piping it. */
    int font_size, line_height, padding_x, padding_y, scheme, light_theme, dark_theme;
    int scrollback, columns, rows, intense, clipboard, clipboard_limit, system_decorations;
    int command_notifications, font_weight, intense_weight, centred, padding_colour, tint_panes;
    int hold_on_exit; /* Keep a pane open after its shell exits cleanly. */
    int opacity, opacity_cells; /* Background opacity percent, and whether coloured cells share it. */
    int palette[ZGTK_PALETTE_SIZE]; /* 0xRRGGBB, or -1 to use the theme's colour. */
    int profile_count, default_profile;
    Profile profiles[ZGTK_MAX_PROFILES];
} Settings;

/* Failed loads leave defaults and never overwrite the original file. */
void settings_defaults(Settings *settings);
gboolean settings_load(Settings *settings, GError **error);
gboolean settings_save(const Settings *settings, GError **error);
char *settings_path(void);
/* The NULL-terminated names of a choice field's values in their persisted
 * order, such as "lightTheme"'s themes; NULL for other keys. */
const char *const *settings_choices(const char *key);
void settings_present(GtkWindow *parent, Settings *settings,
                      void (*applied)(gpointer), gpointer data);
