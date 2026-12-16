#include "settings.h"
#include "core.h"
#include <adwaita.h>
#include <errno.h>
#include <math.h>
#include <stddef.h>
#include <unistd.h>

/* One table owns the persisted scalar contract and its preferences controls.
 * Platform-specific settings deliberately do not enter the shared engine. */
typedef struct {
    const char *key, *title;
    size_t offset;
    int minimum, maximum;
    const char *const *choices;
    int group;
} Field;
enum { GROUP_TEXT, GROUP_BEHAVIOUR };
static const char *const schemes[] = { "System", "Light", "Dark", NULL };
/* Indexes are persisted, so new themes go at the end. core.zig keeps the same order. */
static const char *const themes[] = {
    "Rasmus", "Fluent Light", "Fluent Dark", "Campbell", "Campbell Light", "Ottosson Light",
    "Ottosson Dark", "Solarized Dark", "Merino Light", "Alpine Milk", "Buttercream Diner",
    "Coastal Linen", "Nocturne Rose", "Oxblood Library", "Petrol Lagoon", "Phosphor Archive",
    "Polar Aurora", NULL };
/* Background, or extend edge cells into the padding, as on Windows and macOS. */
static const char *const padding_colours[] = { "Background", "Extend", "Always extend", NULL };
static const char *const positions[] = { "Top left", "Centred", NULL };
static const char *const intense_styles[] = { "Bold and bright", "Bold", "Bright", NULL };
/* The Windows weight names; gtk.c maps each to its Pango weight. */
static const char *const weights[] = {
    "Thin", "Extra Light", "Light", "Semilight", "Regular", "Medium", "Semibold", "Bold",
    "Extra Bold", "Black", NULL };
#define FIELD(key, title, member, min, max, choices, group) { key, title, offsetof(Settings, member), min, max, choices, group }
#define CHOICE(key, title, member, choices, group) FIELD(key, title, member, 0, G_N_ELEMENTS(choices) - 2, choices, group)
static const Field fields[] = {
    FIELD("fontSize", "Font size (points)", font_size, 6, 40, NULL, GROUP_TEXT),
    CHOICE("fontWeight", "Font weight", font_weight, weights, GROUP_TEXT),
    CHOICE("intenseWeight", "Bold text weight", intense_weight, weights, GROUP_TEXT),
    FIELD("lineHeight", "Line height (%)", line_height, 75, 200, NULL, GROUP_TEXT),
    FIELD("paddingX", "Horizontal padding (pixels)", padding_x, 0, 64, NULL, GROUP_TEXT),
    FIELD("paddingY", "Vertical padding (pixels)", padding_y, 0, 64, NULL, GROUP_TEXT),
    CHOICE("contentPosition", "Content position", centred, positions, GROUP_TEXT),
    CHOICE("paddingColour", "Padding colour", padding_colour, padding_colours, GROUP_TEXT),
    CHOICE("colourScheme", "Colour scheme", scheme, schemes, GROUP_TEXT),
    CHOICE("lightTheme", "Light terminal theme", light_theme, themes, GROUP_TEXT),
    CHOICE("darkTheme", "Dark terminal theme", dark_theme, themes, GROUP_TEXT),
    CHOICE("intenseText", "Intense text", intense, intense_styles, GROUP_TEXT),
    FIELD("backgroundOpacity", "Background opacity (%)", opacity, 0, 100, NULL, GROUP_TEXT),
    FIELD("backgroundOpacityCells", "Transparent cell colours", opacity_cells, 0, 1, NULL, GROUP_TEXT),
    FIELD("randomizeTabBackground", "Tint each pane's background", tint_panes, 0, 1, NULL, GROUP_TEXT),
    FIELD("systemDecorations", "Use window manager title bar (new windows)", system_decorations, 0, 1, NULL, GROUP_TEXT),
    FIELD("scrollback", "Scrollback lines", scrollback, 0, 1000000, NULL, GROUP_BEHAVIOUR),
    FIELD("columns", "Initial columns (new windows)", columns, 20, 500, NULL, GROUP_BEHAVIOUR),
    FIELD("rows", "Initial rows (new windows)", rows, 5, 200, NULL, GROUP_BEHAVIOUR),
    FIELD("terminalClipboardWrites", "Allow terminal clipboard writes", clipboard, 0, 1, NULL, GROUP_BEHAVIOUR),
    FIELD("clipboardLimit", "Clipboard write limit (bytes)", clipboard_limit, 1, 16777216, NULL, GROUP_BEHAVIOUR),
    FIELD("holdOnExit", "Keep panes open after the shell exits", hold_on_exit, 0, 1, NULL, GROUP_BEHAVIOUR),
    FIELD("commandNotifications", "Notify when long commands finish", command_notifications, 0, 1, NULL, GROUP_BEHAVIOUR),
};
/* Keys in the [Palette] group and their labels, in the order of Settings.palette. */
static const char *const palette_keys[ZGTK_PALETTE_SIZE] = {
    "foreground", "background", "cursor", "ansi0", "ansi1", "ansi2", "ansi3", "ansi4", "ansi5",
    "ansi6", "ansi7", "ansi8", "ansi9", "ansi10", "ansi11", "ansi12", "ansi13", "ansi14", "ansi15" };
static const char *const palette_titles[ZGTK_PALETTE_SIZE] = {
    "Foreground", "Background", "Cursor", "Black", "Red", "Green", "Yellow", "Blue", "Magenta",
    "Cyan", "White", "Bright black", "Bright red", "Bright green", "Bright yellow", "Bright blue",
    "Bright magenta", "Bright cyan", "Bright white" };

void settings_defaults(Settings *s) {
    memset(s, 0, sizeof *s);
    g_strlcpy(s->font, "Monospace", sizeof s->font);
    s->font_size = 12; s->line_height = 100; s->padding_x = 8; s->padding_y = 8;
    s->light_theme = 1; s->dark_theme = 2; s->tint_panes = 1; s->opacity = 100;
    s->scrollback = 10000; s->columns = 80; s->rows = 24;
    s->clipboard_limit = 1048576;
    s->font_weight = 4; s->intense_weight = 7; /* Regular and Bold. */
    for (int i = 0; i < ZGTK_PALETTE_SIZE; i++) s->palette[i] = -1;
    s->profile_count = 1;
    g_strlcpy(s->profiles[0].name, "Default", sizeof s->profiles[0].name);
    const char *shell = g_getenv("SHELL");
    if (!shell || !g_path_is_absolute(shell) || access(shell, X_OK) != 0) shell = "/bin/sh";
    g_strlcpy(s->profiles[0].shell, shell, sizeof s->profiles[0].shell);
}

char *settings_path(void) {
    return g_build_filename(g_get_user_config_dir(), "zigonaut", "settings.ini", NULL);
}

static gboolean invalid(GError **error, const char *message) {
    g_set_error_literal(error, G_KEY_FILE_ERROR, G_KEY_FILE_ERROR_INVALID_VALUE, message);
    return FALSE;
}

const char *const *settings_choices(const char *key) {
    for (guint i = 0; i < G_N_ELEMENTS(fields); i++)
        if (!strcmp(fields[i].key, key)) return fields[i].choices;
    return NULL;
}

static gboolean validate(const Settings *s, GError **error) {
    if (!*s->font || !g_utf8_validate(s->font, -1, NULL)) return invalid(error, "Enter a font family.");
    if (!g_utf8_validate(s->pipe_command, -1, NULL)) return invalid(error, "The output command is not UTF-8.");
    for (guint i = 0; i < G_N_ELEMENTS(fields); i++) {
        const Field *f = &fields[i];
        int value = *(const int *)((const char *)s + f->offset);
        if (value < f->minimum || value > f->maximum) return invalid(error, f->title);
    }
    for (int i = 0; i < ZGTK_PALETTE_SIZE; i++)
        if (s->palette[i] < -1 || s->palette[i] > 0xffffff) return invalid(error, "Colour overrides must be #RRGGBB colours.");
    if (s->profile_count < 1 || s->profile_count > ZGTK_MAX_PROFILES ||
        s->default_profile < 0 || s->default_profile >= s->profile_count)
        return invalid(error, "Keep at least one profile and choose a default.");
    for (int i = 0; i < s->profile_count; i++) {
        const Profile *p = &s->profiles[i];
        if (!*p->name || !g_utf8_validate(p->name, -1, NULL)) return invalid(error, "Each profile needs a name.");
        for (int j = 0; j < i; j++) {
            char *a = g_utf8_casefold(p->name, -1), *b = g_utf8_casefold(s->profiles[j].name, -1);
            gboolean equal = !strcmp(a, b);
            g_free(a); g_free(b);
            if (equal) return invalid(error, "Profile names must be unique (ignoring case).");
        }
        if (!g_path_is_absolute(p->shell) || access(p->shell, X_OK) != 0 ||
            !g_file_test(p->shell, G_FILE_TEST_IS_REGULAR))
            return invalid(error, "Each shell must be an absolute path to an executable file.");
        if (*p->directory && (!g_path_is_absolute(p->directory) ||
                             !g_file_test(p->directory, G_FILE_TEST_IS_DIR)))
            return invalid(error, "Working directories must be existing absolute paths, or empty to inherit the launcher directory.");
    }
    return TRUE;
}

static gboolean read_string(GKeyFile *file, const char *group, const char *key,
                            char *buffer, size_t capacity, GError **error) {
    if (!g_key_file_has_key(file, group, key, NULL)) return TRUE;
    char *value = g_key_file_get_string(file, group, key, error);
    if (!value) return FALSE;
    gboolean valid = strlen(value) < capacity && g_utf8_validate(value, -1, NULL);
    if (valid) g_strlcpy(buffer, value, capacity);
    g_free(value);
    return valid || invalid(error, "A settings string is too long or is not UTF-8.");
}

gboolean settings_load(Settings *s, GError **error) {
    settings_defaults(s);
    char *path = settings_path();
    GKeyFile *file = g_key_file_new();
    GError *local = NULL;
    gboolean loaded = g_key_file_load_from_file(file, path, G_KEY_FILE_NONE, &local);
    g_free(path);
    if (!loaded) {
        g_key_file_unref(file);
        if (g_error_matches(local, G_FILE_ERROR, G_FILE_ERROR_NOENT)) { g_clear_error(&local); return TRUE; }
        g_propagate_error(error, local);
        return FALSE;
    }
    Settings *next = g_memdup2(s, sizeof *s);
    int version = g_key_file_get_integer(file, "Settings", "version", &local);
    if (!local && version != 1) invalid(&local, "Unsupported settings version.");
    if (!local) read_string(file, "Settings", "font", next->font, sizeof next->font, &local);
    if (!local) read_string(file, "Settings", "pipeCommandOutput", next->pipe_command, sizeof next->pipe_command, &local);
    /* Files from before separate horizontal and vertical padding. */
    if (!local && g_key_file_has_key(file, "Settings", "padding", NULL))
        next->padding_x = next->padding_y = g_key_file_get_integer(file, "Settings", "padding", &local);
    for (guint i = 0; !local && i < G_N_ELEMENTS(fields); i++) {
        const Field *f = &fields[i];
        if (g_key_file_has_key(file, "Settings", f->key, NULL))
            *(int *)((char *)next + f->offset) = g_key_file_get_integer(file, "Settings", f->key, &local);
    }
    for (int i = 0; !local && i < ZGTK_PALETTE_SIZE; i++) {
        if (!g_key_file_has_key(file, "Palette", palette_keys[i], NULL)) continue;
        char *value = g_key_file_get_string(file, "Palette", palette_keys[i], &local);
        guint64 rgb;
        if (value && (value[0] != '#' || strlen(value) != 7 ||
                      !g_ascii_string_to_unsigned(value + 1, 16, 0, 0xffffff, &rgb, NULL)))
            invalid(&local, "Colour overrides must be #RRGGBB colours.");
        else if (value) next->palette[i] = (int)rgb;
        g_free(value);
    }
    if (!local) next->profile_count = g_key_file_get_integer(file, "Settings", "profileCount", &local);
    if (!local) next->default_profile = g_key_file_get_integer(file, "Settings", "defaultProfile", &local);
    if (!local && (next->profile_count < 1 || next->profile_count > ZGTK_MAX_PROFILES)) invalid(&local, "Invalid profile count.");
    for (int i = 0; !local && i < next->profile_count; i++) {
        char group[32]; g_snprintf(group, sizeof group, "Profile %d", i);
        Profile *p = &next->profiles[i];
        memset(p, 0, sizeof *p);
        if (!read_string(file, group, "name", p->name, sizeof p->name, &local) ||
            !read_string(file, group, "shell", p->shell, sizeof p->shell, &local) ||
            !read_string(file, group, "command", p->command, sizeof p->command, &local) ||
            !read_string(file, group, "directory", p->directory, sizeof p->directory, &local)) break;
    }
    if (!local) validate(next, &local);
    if (!local) *s = *next;
    g_free(next); g_key_file_unref(file);
    if (local) { g_propagate_error(error, local); return FALSE; }
    return TRUE;
}

gboolean settings_save(const Settings *s, GError **error) {
    if (!validate(s, error)) return FALSE;
    GKeyFile *file = g_key_file_new();
    g_key_file_set_integer(file, "Settings", "version", 1);
    g_key_file_set_string(file, "Settings", "font", s->font);
    g_key_file_set_string(file, "Settings", "pipeCommandOutput", s->pipe_command);
    for (guint i = 0; i < G_N_ELEMENTS(fields); i++) {
        const Field *f = &fields[i];
        g_key_file_set_integer(file, "Settings", f->key, *(const int *)((const char *)s + f->offset));
    }
    for (int i = 0; i < ZGTK_PALETTE_SIZE; i++) if (s->palette[i] >= 0) {
        char colour[8];
        g_snprintf(colour, sizeof colour, "#%06x", s->palette[i]);
        g_key_file_set_string(file, "Palette", palette_keys[i], colour);
    }
    g_key_file_set_integer(file, "Settings", "profileCount", s->profile_count);
    g_key_file_set_integer(file, "Settings", "defaultProfile", s->default_profile);
    for (int i = 0; i < s->profile_count; i++) {
        char group[32]; g_snprintf(group, sizeof group, "Profile %d", i);
        const Profile *p = &s->profiles[i];
        g_key_file_set_string(file, group, "name", p->name);
        g_key_file_set_string(file, group, "shell", p->shell);
        g_key_file_set_string(file, group, "command", p->command);
        g_key_file_set_string(file, group, "directory", p->directory);
    }
    gsize length;
    char *contents = g_key_file_to_data(file, &length, NULL), *path = settings_path();
    char *directory = g_path_get_dirname(path);
    gboolean saved = FALSE;
    if (g_mkdir_with_parents(directory, 0700) < 0)
        g_set_error(error, G_FILE_ERROR, g_file_error_from_errno(errno), "Cannot create settings directory: %s", g_strerror(errno));
    else saved = g_file_set_contents_full(path, contents, length,
        G_FILE_SET_CONTENTS_CONSISTENT | G_FILE_SET_CONTENTS_DURABLE, 0600, error);
    g_free(directory); g_free(path); g_free(contents); g_key_file_unref(file);
    return saved;
}

typedef struct {
    Settings *settings;
    void (*applied)(gpointer);
    gpointer data;
    AdwDialog *dialog;
    GtkWidget *font, *pipe_command, *controls[G_N_ELEMENTS(fields)];
    GtkWidget *colours[ZGTK_PALETTE_SIZE], *resets[ZGTK_PALETTE_SIZE];
    int palette[ZGTK_PALETTE_SIZE];
    GtkWidget *names[ZGTK_MAX_PROFILES], *shells[ZGTK_MAX_PROFILES];
    GtkWidget *commands[ZGTK_MAX_PROFILES], *directories[ZGTK_MAX_PROFILES];
    AdwPreferencesGroup *groups[ZGTK_MAX_PROFILES];
    GtkStringList *profile_names;
    AdwComboRow *default_profile;
    AdwPreferencesPage *profiles_page;
    AdwPreferencesGroup *errors[3];
    GtkWidget *add;
    int count;
    gboolean updating;
} Editor;

static void changed(GtkWidget *widget, gpointer data);
static void property_changed(GObject *object, GParamSpec *property, gpointer data) {
    (void)object; (void)property;
    changed(NULL, data);
}

static GtkWidget *entry(AdwPreferencesGroup *group, const char *title, const char *text) {
    GtkWidget *row = adw_entry_row_new();
    adw_preferences_row_set_title(ADW_PREFERENCES_ROW(row), title);
    gtk_editable_set_text(GTK_EDITABLE(row), text);
    adw_preferences_group_add(group, row);
    return row;
}

static void refresh_names(Editor *e) {
    gboolean updating = e->updating;
    e->updating = TRUE;
    guint selected = adw_combo_row_get_selected(e->default_profile);
    while (g_list_model_get_n_items(G_LIST_MODEL(e->profile_names))) gtk_string_list_remove(e->profile_names, 0);
    for (int i = 0; i < e->count; i++) gtk_string_list_append(e->profile_names, gtk_editable_get_text(GTK_EDITABLE(e->names[i])));
    adw_combo_row_set_selected(e->default_profile, MIN(selected, (guint)e->count - 1));
    gtk_widget_set_sensitive(e->add, e->count < ZGTK_MAX_PROFILES);
    e->updating = updating;
}

static void name_changed(GtkEditable *editable, gpointer data) {
    (void)editable;
    Editor *e = data;
    if (e->updating) return;
    refresh_names(e);
    changed(NULL, e);
}

static void remove_profile(GtkButton *button, gpointer data) {
    Editor *e = data;
    if (e->count == 1) {
        adw_preferences_dialog_add_toast(ADW_PREFERENCES_DIALOG(e->dialog), adw_toast_new("Keep at least one profile"));
        return;
    }
    /* Buttons carry their group instead of an index that could become stale. */
    int index;
    for (index = 0; index < e->count; index++)
        if (e->groups[index] == g_object_get_data(G_OBJECT(button), "group")) break;
    guint selected = adw_combo_row_get_selected(e->default_profile);
    e->updating = TRUE;
    adw_preferences_page_remove(e->profiles_page, e->groups[index]);
    for (int i = index; i + 1 < e->count; i++) {
        e->groups[i] = e->groups[i + 1]; e->names[i] = e->names[i + 1];
        e->shells[i] = e->shells[i + 1]; e->commands[i] = e->commands[i + 1];
        e->directories[i] = e->directories[i + 1];
    }
    e->count--;
    refresh_names(e);
    adw_combo_row_set_selected(e->default_profile, selected > (guint)index ? selected - 1 : MIN(selected, (guint)e->count - 1));
    e->updating = FALSE;
    changed(NULL, e);
}

static void append_profile(Editor *e, const Profile *p) {
    int i = e->count++;
    AdwPreferencesGroup *group = ADW_PREFERENCES_GROUP(adw_preferences_group_new());
    e->groups[i] = group;
    adw_preferences_group_set_title(group, "Profile");
    GtkWidget *remove = gtk_button_new_from_icon_name("user-trash-symbolic");
    gtk_widget_add_css_class(remove, "flat");
    gtk_widget_set_tooltip_text(remove, "Remove profile");
    gtk_accessible_update_property(GTK_ACCESSIBLE(remove), GTK_ACCESSIBLE_PROPERTY_LABEL, "Remove profile", -1);
    g_object_set_data(G_OBJECT(remove), "group", group);
    g_signal_connect(remove, "clicked", G_CALLBACK(remove_profile), e);
    adw_preferences_group_set_header_suffix(group, remove);
    e->names[i] = entry(group, "Name", p->name);
    e->shells[i] = entry(group, "Shell executable (absolute path)", p->shell);
    e->commands[i] = entry(group, "Command (empty for an interactive shell)", p->command);
    e->directories[i] = entry(group, "Working directory (empty to inherit)", p->directory);
    adw_preferences_page_add(e->profiles_page, group);
    g_signal_connect(e->names[i], "changed", G_CALLBACK(name_changed), e);
    g_signal_connect(e->shells[i], "changed", G_CALLBACK(changed), e);
    g_signal_connect(e->commands[i], "changed", G_CALLBACK(changed), e);
    g_signal_connect(e->directories[i], "changed", G_CALLBACK(changed), e);
    refresh_names(e);
}

static void add_profile(GtkButton *button, gpointer data) {
    (void)button;
    Editor *e = data;
    if (e->count == ZGTK_MAX_PROFILES) return;
    Profile p = {0};
    for (int suffix = 1; ; suffix++) {
        g_snprintf(p.name, sizeof p.name, "New profile %d", suffix);
        gboolean unique = TRUE;
        for (int i = 0; i < e->count; i++)
            if (!g_ascii_strcasecmp(p.name, gtk_editable_get_text(GTK_EDITABLE(e->names[i])))) unique = FALSE;
        if (unique) break;
    }
    g_strlcpy(p.shell, e->settings->profiles[0].shell, sizeof p.shell);
    append_profile(e, &p);
    changed(NULL, e);
    gtk_widget_grab_focus(e->names[e->count - 1]);
}

static gboolean collect(GtkWidget *widget, char *buffer, size_t capacity, GError **error) {
    const char *text = gtk_editable_get_text(GTK_EDITABLE(widget));
    if (strlen(text) >= capacity) return invalid(error, "A text field is too long.");
    g_strlcpy(buffer, text, capacity);
    return TRUE;
}

static GtkWidget *control(Editor *e, const char *key) {
    for (guint i = 0; i < G_N_ELEMENTS(fields); i++) if (!strcmp(fields[i].key, key)) return e->controls[i];
    g_assert_not_reached();
}

/* Unset colours show what the active theme uses, so the buttons always
 * preview the terminal. Called whenever an override or theme changes. */
static void show_palette(Editor *e) {
    gboolean dark = adw_style_manager_get_dark(adw_style_manager_get_default());
    int theme = (int)adw_combo_row_get_selected(ADW_COMBO_ROW(control(e, dark ? "darkTheme" : "lightTheme")));
    uint32_t base[ZGTK_PALETTE_SIZE] = {0};
    zgtk_theme_colours((uint8_t)theme, base);
    gboolean updating = e->updating;
    e->updating = TRUE;
    for (int i = 0; i < ZGTK_PALETTE_SIZE; i++) {
        uint32_t rgb = e->palette[i] >= 0 ? (uint32_t)e->palette[i] : base[i];
        GdkRGBA colour = { ((rgb >> 16) & 255) / 255.f, ((rgb >> 8) & 255) / 255.f, (rgb & 255) / 255.f, 1 };
        gtk_color_dialog_button_set_rgba(GTK_COLOR_DIALOG_BUTTON(e->colours[i]), &colour);
        gtk_widget_set_visible(e->resets[i], e->palette[i] >= 0);
    }
    e->updating = updating;
}

static void colour_chosen(GObject *button, GParamSpec *property, gpointer data) {
    (void)property;
    Editor *e = data;
    if (e->updating) return;
    const GdkRGBA *colour = gtk_color_dialog_button_get_rgba(GTK_COLOR_DIALOG_BUTTON(button));
    int index = GPOINTER_TO_INT(g_object_get_data(button, "index"));
    e->palette[index] = (int)lround(colour->red * 255) << 16 | (int)lround(colour->green * 255) << 8 |
                        (int)lround(colour->blue * 255);
    changed(NULL, e);
}

static void colour_reset(GtkButton *button, gpointer data) {
    Editor *e = data;
    e->palette[GPOINTER_TO_INT(g_object_get_data(G_OBJECT(button), "index"))] = -1;
    changed(NULL, e);
}

static void changed(GtkWidget *widget, gpointer data) {
    (void)widget;
    Editor *e = data;
    if (e->updating) return;
    Settings *s = g_new0(Settings, 1);
    GError *error = NULL;
    collect(e->font, s->font, sizeof s->font, &error);
    if (!error) collect(e->pipe_command, s->pipe_command, sizeof s->pipe_command, &error);
    for (guint i = 0; i < G_N_ELEMENTS(fields); i++) {
        GtkWidget *control = e->controls[i];
        *(int *)((char *)s + fields[i].offset) = fields[i].choices ? (int)adw_combo_row_get_selected(ADW_COMBO_ROW(control)) :
            GTK_IS_SWITCH(control) ? gtk_switch_get_active(GTK_SWITCH(control)) : gtk_spin_button_get_value_as_int(GTK_SPIN_BUTTON(control));
    }
    memcpy(s->palette, e->palette, sizeof s->palette);
    s->profile_count = e->count;
    s->default_profile = (int)adw_combo_row_get_selected(e->default_profile);
    for (int i = 0; !error && i < e->count; i++) {
        Profile *p = &s->profiles[i];
        if (!collect(e->names[i], p->name, sizeof p->name, &error) ||
            !collect(e->shells[i], p->shell, sizeof p->shell, &error) ||
            !collect(e->commands[i], p->command, sizeof p->command, &error) ||
            !collect(e->directories[i], p->directory, sizeof p->directory, &error)) break;
        g_strstrip(p->name);
    }
    if (!error && settings_save(s, &error)) {
        *e->settings = *s;
        e->applied(e->data);
    }
    show_palette(e);
    for (guint i = 0; i < G_N_ELEMENTS(e->errors); i++) {
        adw_preferences_group_set_description(e->errors[i], error ? error->message : NULL);
        gtk_widget_set_visible(GTK_WIDGET(e->errors[i]), error != NULL);
    }
    g_clear_error(&error); g_free(s);
}

static AdwPreferencesPage *page(AdwPreferencesDialog *dialog, const char *title, const char *icon) {
    AdwPreferencesPage *p = ADW_PREFERENCES_PAGE(adw_preferences_page_new());
    adw_preferences_page_set_title(p, title);
    adw_preferences_page_set_icon_name(p, icon);
    adw_preferences_dialog_add(dialog, p);
    return p;
}

void settings_present(GtkWindow *parent, Settings *settings, void (*applied)(gpointer), gpointer data) {
    Editor *e = g_new0(Editor, 1);
    e->updating = TRUE;
    e->settings = settings; e->applied = applied; e->data = data;
    e->dialog = adw_preferences_dialog_new();
    g_object_set_data_full(G_OBJECT(e->dialog), "editor", e, g_free);
    adw_dialog_set_title(e->dialog, "Settings");
    adw_dialog_set_content_width(e->dialog, 660);
    adw_dialog_set_content_height(e->dialog, 720);
    adw_preferences_dialog_set_search_enabled(ADW_PREFERENCES_DIALOG(e->dialog), FALSE);
    AdwPreferencesPage *appearance = page(ADW_PREFERENCES_DIALOG(e->dialog), "Appearance", "preferences-desktop-appearance-symbolic");
    AdwPreferencesPage *terminal = page(ADW_PREFERENCES_DIALOG(e->dialog), "Terminal", "utilities-terminal-symbolic");
    e->profiles_page = page(ADW_PREFERENCES_DIALOG(e->dialog), "Profiles", "system-users-symbolic");
    AdwPreferencesPage *pages[] = { appearance, terminal, e->profiles_page };
    for (guint i = 0; i < G_N_ELEMENTS(pages); i++) {
        e->errors[i] = ADW_PREFERENCES_GROUP(adw_preferences_group_new());
        adw_preferences_group_set_title(e->errors[i], "Changes not saved; previous settings remain active");
        gtk_widget_set_visible(GTK_WIDGET(e->errors[i]), FALSE);
        adw_preferences_page_add(pages[i], e->errors[i]);
    }
    AdwPreferencesGroup *look = ADW_PREFERENCES_GROUP(adw_preferences_group_new());
    adw_preferences_group_set_title(look, "Text and colours");
    adw_preferences_group_set_description(look, "Changes are saved automatically and update all open terminals. Invalid edits keep the previous settings until corrected.");
    adw_preferences_page_add(appearance, look);
    e->font = entry(look, "Font family", settings->font);
    g_signal_connect(e->font, "changed", G_CALLBACK(changed), e);
    AdwPreferencesGroup *behaviour = ADW_PREFERENCES_GROUP(adw_preferences_group_new());
    adw_preferences_group_set_title(behaviour, "Terminal behaviour");
    adw_preferences_group_set_description(behaviour, "Clipboard writes let terminal programs replace your clipboard. Disabled by default.");
    adw_preferences_page_add(terminal, behaviour);
    for (guint i = 0; i < G_N_ELEMENTS(fields); i++) {
        const Field *f = &fields[i];
        int value = *(int *)((char *)settings + f->offset);
        GtkWidget *row;
        if (f->choices) {
            row = adw_combo_row_new();
            GtkStringList *list = gtk_string_list_new(f->choices);
            adw_combo_row_set_model(ADW_COMBO_ROW(row), G_LIST_MODEL(list));
            g_object_unref(list);
            adw_combo_row_set_selected(ADW_COMBO_ROW(row), value);
            e->controls[i] = row;
            g_signal_connect(row, "notify::selected", G_CALLBACK(property_changed), e);
        } else {
            row = adw_action_row_new();
            GtkWidget *control = f->maximum == 1 ? gtk_switch_new() : gtk_spin_button_new_with_range(f->minimum, f->maximum, 1);
            if (GTK_IS_SWITCH(control)) gtk_switch_set_active(GTK_SWITCH(control), value);
            else gtk_spin_button_set_value(GTK_SPIN_BUTTON(control), value);
            gtk_widget_set_valign(control, GTK_ALIGN_CENTER);
            adw_action_row_add_suffix(ADW_ACTION_ROW(row), control);
            adw_action_row_set_activatable_widget(ADW_ACTION_ROW(row), control);
            gtk_accessible_update_property(GTK_ACCESSIBLE(control), GTK_ACCESSIBLE_PROPERTY_LABEL, f->title, -1);
            e->controls[i] = control;
            if (GTK_IS_SWITCH(control)) g_signal_connect(control, "notify::active", G_CALLBACK(property_changed), e);
            else g_signal_connect(control, "value-changed", G_CALLBACK(changed), e);
        }
        adw_preferences_row_set_title(ADW_PREFERENCES_ROW(row), f->title);
        adw_preferences_group_add(f->group == GROUP_TEXT ? look : behaviour, row);
    }
    AdwPreferencesGroup *palette = ADW_PREFERENCES_GROUP(adw_preferences_group_new());
    adw_preferences_group_set_title(palette, "Palette overrides");
    adw_preferences_page_add(appearance, palette);
    GtkWidget *expander = adw_expander_row_new();
    adw_preferences_row_set_title(ADW_PREFERENCES_ROW(expander), "Foreground, background, cursor and ANSI colours");
    adw_expander_row_set_subtitle(ADW_EXPANDER_ROW(expander), "Overrides apply on top of both terminal themes");
    adw_preferences_group_add(palette, expander);
    memcpy(e->palette, settings->palette, sizeof e->palette);
    GtkColorDialog *dialog = gtk_color_dialog_new();
    gtk_color_dialog_set_with_alpha(dialog, FALSE);
    for (int i = 0; i < ZGTK_PALETTE_SIZE; i++) {
        GtkWidget *row = adw_action_row_new();
        adw_preferences_row_set_title(ADW_PREFERENCES_ROW(row), palette_titles[i]);
        e->resets[i] = gtk_button_new_from_icon_name("edit-undo-symbolic");
        gtk_widget_add_css_class(e->resets[i], "flat");
        gtk_widget_set_valign(e->resets[i], GTK_ALIGN_CENTER);
        gtk_widget_set_tooltip_text(e->resets[i], "Use theme colour");
        gtk_accessible_update_property(GTK_ACCESSIBLE(e->resets[i]), GTK_ACCESSIBLE_PROPERTY_LABEL, "Use theme colour", -1);
        g_object_set_data(G_OBJECT(e->resets[i]), "index", GINT_TO_POINTER(i));
        g_signal_connect(e->resets[i], "clicked", G_CALLBACK(colour_reset), e);
        e->colours[i] = gtk_color_dialog_button_new(g_object_ref(dialog));
        gtk_widget_set_valign(e->colours[i], GTK_ALIGN_CENTER);
        gtk_accessible_update_property(GTK_ACCESSIBLE(e->colours[i]), GTK_ACCESSIBLE_PROPERTY_LABEL, palette_titles[i], -1);
        g_object_set_data(G_OBJECT(e->colours[i]), "index", GINT_TO_POINTER(i));
        g_signal_connect(e->colours[i], "notify::rgba", G_CALLBACK(colour_chosen), e);
        adw_action_row_add_suffix(ADW_ACTION_ROW(row), e->resets[i]);
        adw_action_row_add_suffix(ADW_ACTION_ROW(row), e->colours[i]);
        adw_expander_row_add_row(ADW_EXPANDER_ROW(expander), row);
    }
    g_object_unref(dialog);
    show_palette(e);
    AdwPreferencesGroup *integration = ADW_PREFERENCES_GROUP(adw_preferences_group_new());
    adw_preferences_group_set_title(integration, "Shell integration");
    adw_preferences_group_set_description(integration, "Copy Last Command Output (Ctrl+Shift+G) sends the output to this command on standard input, run with /bin/sh -c in the pane's reported directory. Leave it empty to copy the output.");
    adw_preferences_page_add(terminal, integration);
    e->pipe_command = entry(integration, "Output command", settings->pipe_command);
    g_signal_connect(e->pipe_command, "changed", G_CALLBACK(changed), e);
    AdwPreferencesGroup *profiles = ADW_PREFERENCES_GROUP(adw_preferences_group_new());
    adw_preferences_group_set_title(profiles, "New sessions");
    adw_preferences_group_set_description(profiles, "The default opens at startup and with Ctrl+Shift+T. Choose other profiles from New Tab with Profile in the main menu. Commands run through the selected shell with -c; an empty command starts it with -i. Existing sessions never restart.");
    e->add = gtk_button_new_with_label("Add Profile");
    g_signal_connect(e->add, "clicked", G_CALLBACK(add_profile), e);
    GtkWidget *profile_actions = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6);
    gtk_widget_set_valign(profile_actions, GTK_ALIGN_START);
    gtk_box_append(GTK_BOX(profile_actions), e->add);
    e->profile_names = gtk_string_list_new(NULL);
    e->default_profile = ADW_COMBO_ROW(adw_combo_row_new());
    adw_preferences_row_set_title(ADW_PREFERENCES_ROW(e->default_profile), "Default profile");
    adw_combo_row_set_model(e->default_profile, G_LIST_MODEL(e->profile_names));
    g_object_unref(e->profile_names);
    adw_preferences_group_add(profiles, GTK_WIDGET(e->default_profile));
    adw_preferences_group_add(profiles, profile_actions);
    adw_preferences_page_add(e->profiles_page, profiles);
    for (int i = 0; i < settings->profile_count; i++) append_profile(e, &settings->profiles[i]);
    adw_combo_row_set_selected(e->default_profile, settings->default_profile);
    g_signal_connect(e->default_profile, "notify::selected", G_CALLBACK(property_changed), e);
    e->updating = FALSE;
    adw_dialog_present(e->dialog, GTK_WIDGET(parent));
}
