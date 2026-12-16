#include "core.h"
#include "images.h"
#include "settings.h"
#include "waystep.h"
#include <adwaita.h>
#include <glib-unix.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pty.h>
#include <signal.h>
#include <spawn.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static Settings settings;
static char *settings_warning;

typedef struct {
    GtkWindow *window;
    AdwTabView *tabs;
    AdwToastOverlay *toasts;
    GMenu *profile_menu;
    GMenu *tab_menu; /* Open tabs, rebuilt each time the context menu opens. */
    GMenuModel *menu; /* Terminal context menu: open tabs, then the main menu. */
    GtkWidget *header; /* Set only under window manager decorations, where one tab hides it. */
    gboolean closing, close_confirmed;
    guint pane_keys[16];
} Window;

typedef struct {
    PaneLayout *tree;
    GtkWidget *content;
    GPtrArray *panes;
    Profile profile; /* Snapshot: splits retain this tab's launch choices. */
    gboolean rebuilding;
} Layout;

/* A colour span in the top or bottom padding; right < 0 reaches the pane edge. */
typedef struct { double left, right; uint32_t colour; } Edge;

/* One terminal/PTY session. A tab's Layout owns one or more sessions. */
typedef struct {
    Layout *owner;
    uint64_t id;
    uint64_t serial; /* Unique in the process; notifications name their pane by it. */
    gint64 last_bell, progress_time;
    gboolean progress_active;
    uint8_t progress_state, progress_value, status;
    uint64_t status_generation;
    char *status_label;
    char *title; /* The program's own title (OSC 0/2), or NULL. */
    char *process; /* Foreground process name, the fallback title. */
    const char *status_title; /* "Shell exited" or "Shell failed" overrides both. */
    pid_t process_group;
    guint title_source;
    /* A pane closes once its output has ended and its shell exited cleanly. */
    gboolean output_ended, child_done, child_succeeded;
    Window *window;
    GApplication *application;
    GtkWidget *area, *content;
    GtkSearchBar *search_bar;
    GtkWidget *menu; /* Context menu, created on first use. */
    GtkWidget *search_entry, *search_count, *search_previous, *search_next;
    AdwTabPage *page;
    GtkIMContext *im;
    GdkEvent *key_event;
    PangoLayout *layout;
    PangoFontDescription *font;
    GHashTable *text_layouts;
    /* Colour spans the first and last rows extend into the top and bottom
     * padding. They are drawn when compositing, outside the retained scene. */
    GArray *edges[2];
    guint text_context_serial;
    TerminalCore *core;
    cairo_t *cr; /* Owned with the retained scene surface. */
    cairo_surface_t *scene;
    int scene_width, scene_height, scene_scale;
    uint32_t background;
    double scroll_offset, wheel_x, wheel_y;
    ImageCache images;
    GByteArray *pending;
    GCancellable *clipboard_read;
    int master, columns, rows, cell_width, cell_height, font_size;
    int left, top; /* Grid origin: padding plus any centring. */
    uint16_t tint; /* Background tint seed, kept while tinting is off. */
    int text_offset; /* Centres the font's natural line in the cell, as on Windows. */
    gboolean copy_flash, repaint, hint_copies;
    size_t hint_count;
    guint copy_flash_source;
    pid_t child;
    guint read_source, write_source, child_source, search_source, synchronized_source;
    guint prompt_keys[2];
    double pointer_x, pointer_y;
    guint reported_buttons;
    gboolean pointer_inside, selecting, rectangle, selection_moved;
    int selection_column, selection_row; /* Cell where the current drag began. */
    uint8_t selection_unit;
    guint click_count, autoscroll_source;
    gint64 last_click_time;
    gboolean hover_present;
    int hover_column, hover_row;
    GtkWidget *handle; /* Shown on hover when the tab has several panes. */
    int drop_edge; /* Edge a dragged pane would land on, or -1. */
} Tab;
static Tab *dragging_pane; /* The pane whose handle is being dragged. */

static void new_tab(Window *window);
static void new_profile_tab(Window *window, const Profile *profile, const char *directory);
static Window *new_window(GtkApplication *app);
static void update_translucency(Window *window);
static void schedule_search(Tab *tab);
static void rebuild_layout(Layout *layout);
static void focus_layout(Layout *layout);
static void clear_hover(Tab *tab);
static void update_hover(Tab *tab, GdkModifierType state);
static void cancel_pointer(GtkWidget *widget, gpointer data);
static void show_menu(Tab *tab, double x, double y);
static char *reported_directory(Tab *pane);

static Tab *pane_by_id(Layout *layout, uint64_t id) {
    for (guint i = 0; i < layout->panes->len; i++) {
        Tab *pane = g_ptr_array_index(layout->panes, i);
        if (pane->id == id) return pane;
    }
    return NULL;
}

static Layout *page_layout(AdwTabPage *page) {
    return g_object_get_data(G_OBJECT(adw_tab_page_get_child(page)), "layout");
}

static Tab *selected_pane(Window *window) {
    AdwTabPage *page = adw_tab_view_get_selected_page(window->tabs);
    if (!page) return NULL;
    Layout *layout = page_layout(page);
    return pane_by_id(layout, zgtk_layout_focused(layout->tree));
}

static void colour(cairo_t *cr, uint32_t rgb, double alpha) {
    cairo_set_source_rgba(cr, ((rgb >> 16) & 255) / 255.,
                          ((rgb >> 8) & 255) / 255., (rgb & 255) / 255., alpha);
}

/* As on Windows, opacity applies to the default background, and to coloured
 * cells only when the user asks. Backgrounds replace pixels rather than
 * blending, so translucent layers never accumulate in the retained scene. */
static double background_alpha(uint32_t background) {
    return (background & ZGTK_DEFAULT_BACKGROUND) || settings.opacity_cells ? settings.opacity / 100. : 1;
}

static void fill_background(cairo_t *cr, uint32_t background) {
    colour(cr, background, background_alpha(background));
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_fill(cr);
    cairo_set_operator(cr, CAIRO_OPERATOR_OVER);
}

void zgtk_begin_frame(void *host, uint32_t background, float scroll_offset, bool clear) {
    Tab *tab = host;
    tab->background = background;
    /* Pointer/IME coordinates use the same physical-pixel translation as draw. */
    double pixels_per_row = tab->cell_height * tab->scene_scale;
    tab->scroll_offset = round(scroll_offset * pixels_per_row) / pixels_per_row;
    if (clear) {
        cairo_rectangle(tab->cr, 0, 0, tab->scene_width, tab->scene_height);
        fill_background(tab->cr, background | ZGTK_DEFAULT_BACKGROUND);
    }
}

bool zgtk_shift_scene(void *host, int32_t delta, uint16_t columns, uint32_t rows) {
    Tab *tab = host;
    int64_t scale = tab->scene_scale;
    int64_t left = tab->left * scale, top = tab->top * scale;
    /* Moving rows would leave their padding extensions behind. */
    if (settings.padding_colour) return false;
    int64_t width = columns * (int64_t)tab->cell_width * scale;
    int64_t height = rows * (int64_t)tab->cell_height * scale;
    int64_t shift = delta * (int64_t)tab->cell_height * scale;
    int64_t amount = llabs(shift);
    if (!tab->scene || !shift || amount >= height || left < 0 || top < 0 ||
        left + width > cairo_image_surface_get_width(tab->scene) ||
        top + height > cairo_image_surface_get_height(tab->scene)) return false;
    cairo_surface_flush(tab->scene);
    unsigned char *pixels = cairo_image_surface_get_data(tab->scene);
    int stride = cairo_image_surface_get_stride(tab->scene);
    int64_t source = top + (shift < 0 ? amount : 0);
    int64_t destination = top + (shift > 0 ? amount : 0);
    int64_t retained = height - amount;
    /* Row order matters even though each individual copy permits overlap. */
    for (int64_t i = 0; i < retained; i++) {
        int64_t row = shift > 0 ? retained - i - 1 : i;
        memmove(pixels + (destination + row) * stride + left * 4,
                pixels + (source + row) * stride + left * 4, (size_t)width * 4);
    }
    cairo_surface_mark_dirty_rectangle(tab->scene, (int)left, (int)top, (int)width, (int)height);
    return true;
}

void zgtk_draw_background(void *host, uint16_t x, uint16_t y, uint16_t columns,
                          uint32_t background, bool extends) {
    Tab *tab = host;
    double left = tab->left + x * tab->cell_width, right = left + columns * tab->cell_width;
    double top = tab->top + y * tab->cell_height;
    /* Extend edge cells sideways into the padding, and the first and last
     * rows upward and downward unless they hold a prompt or default colours. */
    gboolean first = x == 0, last = x + columns >= tab->columns;
    if (settings.padding_colour && y < tab->rows) {
        if (first) left = 0;
        if (last) right = tab->scene_width;
        GArray *edge = y == 0 ? tab->edges[0] : y + 1 == tab->rows ? tab->edges[1] : NULL;
        if (edge && first) g_array_set_size(edge, 0);
        if (edge && (extends || settings.padding_colour == 2))
            g_array_append_val(edge, ((Edge){ left, last ? -1 : right, background }));
    }
    cairo_rectangle(tab->cr, left, top, right - left, tab->cell_height);
    fill_background(tab->cr, background);
}

/* Pango weights for the settings' Windows weight names, Thin to Black. */
static PangoWeight font_weight(int index) {
    static const PangoWeight weights[] = {
        PANGO_WEIGHT_THIN, PANGO_WEIGHT_ULTRALIGHT, PANGO_WEIGHT_LIGHT, PANGO_WEIGHT_SEMILIGHT,
        PANGO_WEIGHT_NORMAL, PANGO_WEIGHT_MEDIUM, PANGO_WEIGHT_SEMIBOLD, PANGO_WEIGHT_BOLD,
        PANGO_WEIGHT_ULTRABOLD, PANGO_WEIGHT_HEAVY };
    return weights[CLAMP(index, 0, (int)G_N_ELEMENTS(weights) - 1)];
}

static PangoLayout *cell_layout(Tab *tab, const char *text, size_t length, uint16_t flags) {
    /* The core encodes at most 16 Unicode scalars per cell. Colours and
     * decorations do not affect shaping, so they deliberately stay out. */
    char key[66];
    g_assert(length <= 64);
    key[0] = '0' + (flags & 3);
    memcpy(key + 1, text, length);
    key[length + 1] = '\0';
    PangoContext *context = pango_layout_get_context(tab->layout);
    guint serial = pango_context_get_serial(context);
    if (serial != tab->text_context_serial) {
        g_hash_table_remove_all(tab->text_layouts);
        tab->text_context_serial = serial;
    }
    PangoLayout *layout = g_hash_table_lookup(tab->text_layouts, key);
    if (layout) return layout;
    /* Bound retained shaping resources even for streams of unique graphemes. */
    if (g_hash_table_size(tab->text_layouts) >= 1024) g_hash_table_remove_all(tab->text_layouts);
    layout = pango_layout_new(context);
    pango_layout_set_single_paragraph_mode(layout, TRUE);
    pango_font_description_set_weight(tab->font, font_weight(flags & 1 ? settings.intense_weight : settings.font_weight));
    pango_font_description_set_style(tab->font, flags & 2 ? PANGO_STYLE_ITALIC : PANGO_STYLE_NORMAL);
    pango_layout_set_font_description(layout, tab->font);
    pango_layout_set_text(layout, text, (int)length);
    g_hash_table_insert(tab->text_layouts, g_strdup(key), layout);
    return layout;
}

/* Box Drawing and Block Elements fill their cells exactly, at the scene's
 * device pixels, in the current source colour, instead of the font's glyphs,
 * which leave seams between rows. False for any other text. */
static gboolean draw_pseudographics(Tab *tab, cairo_t *cr, const char *text, size_t length,
                                    double left, double top, int width) {
    /* U+2500 to U+259F are E2 94..96 xx in UTF-8; anything else is text. */
    if (length != 3 || (uint8_t)text[0] != 0xe2 || (uint8_t)text[1] < 0x94 || (uint8_t)text[1] > 0x96) return FALSE;
    int scale = tab->scene_scale > 0 ? tab->scene_scale : 1;
    int w = width * scale, h = tab->cell_height * scale;
    if (w <= 0 || h <= 0 || w > 4096 || h > 4096) return FALSE;
    cairo_surface_t *mask = cairo_image_surface_create(CAIRO_FORMAT_A8, w, h);
    if (cairo_surface_status(mask) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(mask);
        return FALSE;
    }
    cairo_surface_flush(mask);
    int stride = cairo_image_surface_get_stride(mask);
    gboolean drawn = zgtk_pseudographics(text, length, (uint16_t)w, (uint16_t)h, (size_t)stride,
                                         cairo_image_surface_get_data(mask), (size_t)stride * (size_t)h);
    if (drawn) {
        cairo_surface_mark_dirty(mask);
        cairo_surface_set_device_scale(mask, scale, scale);
        cairo_mask_surface(cr, mask, left, top);
    }
    cairo_surface_destroy(mask);
    return drawn;
}

void zgtk_draw_cell(void *host, uint16_t x, uint16_t y, uint8_t columns,
                    const char *text, size_t length, uint32_t foreground,
                    uint32_t background, uint32_t underline, uint16_t flags) {
    /* Ordinary spans were painted before this row's glyphs; the background
     * colour is only needed for a copy flash. */
    Tab *tab = host;
    double left = tab->left + x * tab->cell_width, top = tab->top + y * tab->cell_height;
    double width = columns * tab->cell_width;
    cairo_t *cr = tab->cr;
    cairo_save(cr);
    cairo_rectangle(cr, left, top, width, tab->cell_height);
    cairo_clip(cr);
    /* A copied selection briefly swaps its colours, as on Windows and macOS. */
    gboolean flash = (flags & 32) && tab->copy_flash;
    if (flash) {
        colour(cr, foreground, 1);
        cairo_paint(cr);
    } else if (flags & (32 | 256 | 128)) {
        colour(cr, flags & 32 ? 0x365880 : flags & 256 ? 0xc8a15a : 0x625022, 1);
        cairo_paint(cr);
    }
    if (length) {
        colour(cr, flash ? background : (flags & 256) && !(flags & 32) ? 0x141414 : foreground, flags & 16 ? 0.5 : 1);
        if (!draw_pseudographics(tab, cr, text, length, left, top, columns * tab->cell_width)) {
            cairo_move_to(cr, left, top + tab->text_offset);
            pango_cairo_show_layout(cr, cell_layout(tab, text, length, flags));
        }
    }
    colour(cr, underline, 1);
    if (flags & 4) cairo_rectangle(cr, left, top + tab->cell_height - 2, width, 1);
    if (flags & 8) cairo_rectangle(cr, left, top + tab->cell_height / 2., width, 1);
    if (flags & 64) cairo_rectangle(cr, left, top, width, 1);
    cairo_fill(cr);
    cairo_restore(cr);
}

void zgtk_draw_image(void *host, const TerminalImage *image) {
    Tab *tab = host;
    zgtk_images_draw(&tab->images, tab->cr, image, tab->left, tab->top,
                     tab->columns, tab->rows + 1, tab->cell_width, tab->cell_height);
}

void zgtk_draw_cursor(void *host, uint16_t x, uint16_t y, uint8_t columns,
                      uint8_t style, uint32_t rgb) {
    Tab *tab = host;
    double left = tab->left + x * tab->cell_width, top = tab->top + y * tab->cell_height;
    double width = columns * tab->cell_width, height = tab->cell_height;
    GdkRectangle location = { (int)left, (int)(top - tab->scroll_offset * tab->cell_height), (int)width, (int)height };
    gtk_im_context_set_cursor_location(tab->im, &location);
    if (!gtk_widget_has_focus(tab->area)) style = 3;
    colour(tab->cr, rgb, style == 1 ? 0.45 : 1);
    if (style == 0) width = 2;
    if (style == 2) { top += height - 2; height = 2; }
    cairo_rectangle(tab->cr, left + 0.5, top + 0.5, width - 1, height - 1);
    if (style == 3) cairo_stroke(tab->cr); else cairo_fill(tab->cr);
}

/* As on macOS: the program's own title, else the foreground process name. */
static const char *pane_title(Tab *tab) {
    return tab->status_title ? tab->status_title : tab->title ? tab->title :
           tab->process ? tab->process : "Terminal";
}

static void show_title(Tab *tab) {
    if (!tab->page || tab->id != zgtk_layout_focused(tab->owner->tree)) return;
    const char *text = pane_title(tab);
    /* Tab titles are plain text; the tooltip property, unlike the title,
     * accepts markup and must be escaped. */
    adw_tab_page_set_title(tab->page, text);
    char *escaped = g_markup_escape_text(text, -1);
    adw_tab_page_set_tooltip(tab->page, escaped);
    g_free(escaped);
    if (adw_tab_page_get_selected(tab->page)) gtk_window_set_title(tab->window->window, text);
}

void zgtk_title(void *host, const char *bytes, size_t length) {
    Tab *tab = host;
    g_free(tab->title);
    /* An empty title hands the tab back to the process name. */
    tab->title = length ? g_utf8_make_valid(bytes, (gssize)MIN(length, 1024)) : NULL;
    show_title(tab);
}

/* The PTY's foreground process group leader names the running program. Its
 * name is reread when the group changes, or on force after Enter, which
 * also catches a program that execs another in place. */
static void refresh_process(Tab *tab, gboolean force) {
    pid_t group = tab->master >= 0 ? tcgetpgrp(tab->master) : -1;
    if (group == tab->process_group && !force) return;
    tab->process_group = group;
    char *name = NULL;
    if (group > 0) {
        char path[64];
        g_snprintf(path, sizeof path, "/proc/%d/comm", (int)group);
        if (g_file_get_contents(path, &name, NULL, NULL)) {
            g_strchomp(name);
            if (!*name || !g_utf8_validate(name, -1, NULL)) g_clear_pointer(&name, g_free);
        }
    }
    if (!g_strcmp0(name, tab->process)) { g_free(name); return; }
    g_free(tab->process);
    tab->process = name;
    show_title(tab);
}

/* A command started with Enter takes the foreground shortly afterwards. */
static gboolean refresh_process_later(gpointer data) {
    Tab *tab = data;
    tab->title_source = 0;
    refresh_process(tab, TRUE);
    return G_SOURCE_REMOVE;
}

void zgtk_clipboard(void *host, const char *bytes, size_t length) {
    Tab *tab = host;
    char *text = g_strndup(bytes, length);
    gdk_clipboard_set_text(gtk_widget_get_clipboard(tab->area), text);
    g_free(text);
}

static gboolean pane_visible(Tab *tab) {
    return gtk_window_is_active(tab->window->window) && adw_tab_page_get_selected(tab->page);
}

/* Like Windows, a bell sounds at most every 100 ms. A tab the user cannot
 * see, including the selected tab of an inactive window, is marked as
 * needing attention until it is selected or its window is activated. */
void zgtk_bell(void *host) {
    Tab *tab = host;
    gint64 now = g_get_monotonic_time();
    if (now - tab->last_bell < 100000) return;
    tab->last_bell = now;
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(tab->window->window));
    if (surface) gdk_surface_beep(surface);
    if (!pane_visible(tab)) adw_tab_page_set_needs_attention(tab->page, TRUE);
}

/* As on macOS, notifications appear only while no Zigonaut window is active;
 * the focused window is already in view. Activating one focuses its pane. */
void zgtk_notify(void *host, const char *title, size_t title_length, const char *body, size_t body_length) {
    Tab *tab = host;
    for (GList *it = gtk_application_get_windows(GTK_APPLICATION(tab->application)); it; it = it->next)
        if (gtk_window_is_active(it->data)) return;
    char *heading = title_length ? g_utf8_make_valid(title, (gssize)title_length) : g_strdup(pane_title(tab));
    char *text = g_utf8_make_valid(body, (gssize)body_length);
    GNotification *notification = g_notification_new(*heading ? heading : "Zigonaut");
    g_notification_set_body(notification, text);
    g_notification_set_default_action_and_target(notification, "app.activate-pane", "t", tab->serial);
    g_application_send_notification(tab->application, NULL, notification);
    g_object_unref(notification);
    g_free(heading);
    g_free(text);
}

/* Windows shows a tab's most urgent OSC 7501 status in place of its close
 * button. libadwaita's tab indicator and loading spinner are the native slot. */
static void show_tab_status(Layout *layout, AdwTabPage *page) {
    static const char *const icons[] = {
        [STATUS_IDLE] = "list-remove-symbolic", [STATUS_DONE] = "object-select-symbolic",
        [STATUS_BLOCKED] = "dialog-warning-symbolic", [STATUS_FAILED] = "dialog-error-symbolic",
    };
    Tab *best = NULL;
    for (guint i = 0; i < layout->panes->len; i++) {
        Tab *pane = g_ptr_array_index(layout->panes, i);
        if (!best || pane->status > best->status) best = pane;
    }
    uint8_t status = best ? best->status : STATUS_NONE;
    const char *name = status < G_N_ELEMENTS(icons) ? icons[status] : NULL;
    GIcon *icon = name ? g_themed_icon_new(name) : NULL;
    adw_tab_page_set_loading(page, status == STATUS_WORKING);
    adw_tab_page_set_indicator_icon(page, icon);
    adw_tab_page_set_indicator_tooltip(page, status ? best->status_label : "");
    if (icon) g_object_unref(icon);
}

static void update_status(Tab *tab) {
    char label[512];
    uint64_t generation;
    uint8_t status = zgtk_program_status(tab->core, label, sizeof label, &generation);
    if (generation == tab->status_generation) return;
    tab->status_generation = generation;
    tab->status = status;
    g_free(tab->status_label);
    tab->status_label = g_strdup(label);
    show_tab_status(tab->owner, tab->page);
}

/* Windows and macOS show the focused terminal's OSC 9;4 progress on the
 * taskbar or Dock. The Unity launcher API is the Linux desktop equivalent,
 * shown by KDE Plasma and common GNOME docks. As on macOS, a report expires
 * after 15 seconds without an update. */
static struct { gboolean sent, visible, urgent; double value; guint expiry; } launcher;
static void sync_progress(GApplication *app);
static gboolean expire_progress(gpointer data) {
    launcher.expiry = 0;
    sync_progress(data);
    return G_SOURCE_REMOVE;
}

static void sync_progress(GApplication *app) {
    const gint64 lifetime = 15 * G_USEC_PER_SEC;
    g_clear_handle_id(&launcher.expiry, g_source_remove);
    GtkWindow *active = gtk_application_get_active_window(GTK_APPLICATION(app));
    Window *window = active ? g_object_get_data(G_OBJECT(active), "window") : NULL;
    Tab *tab = window ? selected_pane(window) : NULL;
    gint64 age = tab ? g_get_monotonic_time() - tab->progress_time : 0;
    gboolean visible = tab && tab->progress_active && age < lifetime;
    double value = visible && tab->progress_state != 2 ? tab->progress_value / 100.0 : 0;
    gboolean urgent = visible && tab->progress_state == 1;
    if (visible) launcher.expiry = g_timeout_add((guint)((lifetime - age) / 1000) + 1, expire_progress, app);
    if (launcher.sent && launcher.visible == visible && launcher.urgent == urgent && launcher.value == value) return;
    GDBusConnection *bus = g_application_get_dbus_connection(app);
    if (!bus) return;
    GVariantBuilder properties;
    g_variant_builder_init(&properties, G_VARIANT_TYPE("a{sv}"));
    g_variant_builder_add(&properties, "{sv}", "progress", g_variant_new_double(value));
    g_variant_builder_add(&properties, "{sv}", "progress-visible", g_variant_new_boolean(visible));
    g_variant_builder_add(&properties, "{sv}", "urgent", g_variant_new_boolean(urgent));
    g_dbus_connection_emit_signal(bus, NULL, "/com/spiralpoint/zigonaut/LauncherEntry",
        "com.canonical.Unity.LauncherEntry", "Update",
        g_variant_new("(sa{sv})", "application://com.spiralpoint.zigonaut.desktop", &properties), NULL);
    launcher.sent = TRUE;
    launcher.visible = visible;
    launcher.urgent = urgent;
    launcher.value = value;
}

void zgtk_progress(void *host, bool active, uint8_t state, uint8_t value) {
    Tab *tab = host;
    tab->progress_active = active;
    tab->progress_state = state;
    tab->progress_value = value;
    tab->progress_time = g_get_monotonic_time();
    sync_progress(tab->application);
}

static gboolean flush_output(gint fd, GIOCondition condition, gpointer data) {
    Tab *tab = data;
    if (condition & (G_IO_HUP | G_IO_ERR)) {
        g_byte_array_set_size(tab->pending, 0);
        tab->write_source = 0;
        return G_SOURCE_REMOVE;
    }
    while (tab->pending->len) {
        ssize_t count = write(fd, tab->pending->data, tab->pending->len);
        if (count > 0) g_byte_array_remove_range(tab->pending, 0, (guint)count);
        else if (count < 0 && errno == EINTR) continue;
        else if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return G_SOURCE_CONTINUE;
        else { g_byte_array_set_size(tab->pending, 0); break; }
    }
    tab->write_source = 0;
    return G_SOURCE_REMOVE;
}

void zgtk_write(void *host, const char *bytes, size_t length) {
    Tab *tab = host;
    if (tab->master < 0 || !length) return;
    /* Bound queued paste while a foreground program is not reading. */
    if (length > 16 * 1024 * 1024 - tab->pending->len) {
        adw_toast_overlay_add_toast(tab->window->toasts, adw_toast_new("Paste exceeds the 16 MiB input queue limit"));
        return;
    }
    g_byte_array_append(tab->pending, (const guint8 *)bytes, (guint)length);
    if (!tab->write_source && flush_output(tab->master, G_IO_OUT, tab))
        tab->write_source = g_unix_fd_add(tab->master, G_IO_OUT | G_IO_HUP | G_IO_ERR, flush_output, tab);
}

/* Mode 2026 holds the last complete frame. A watchdog releases a hold that
 * a program never ends, so one stuck program cannot freeze its pane. */
static void watch_synchronized_output(Tab *tab);
static gboolean synchronized_timeout(gpointer data) {
    Tab *tab = data;
    tab->synchronized_source = 0;
    watch_synchronized_output(tab);
    gtk_widget_queue_draw(tab->area);
    return G_SOURCE_REMOVE;
}

static void watch_synchronized_output(Tab *tab) {
    g_clear_handle_id(&tab->synchronized_source, g_source_remove);
    int32_t delay = zgtk_synchronized_delay(tab->core);
    if (delay > 0) tab->synchronized_source = g_timeout_add((guint)delay, synchronized_timeout, tab);
}

static void close_pane(Window *window, Tab *pane);

/* Closing runs from idle, outside the PTY and child-watch callbacks. The
 * pane may have moved to another window, or closed, in between. */
static gboolean close_exited_later(gpointer data) {
    uint64_t serial = *(uint64_t *)data;
    g_free(data);
    for (GList *it = gtk_application_get_windows(GTK_APPLICATION(g_application_get_default())); it; it = it->next) {
        Window *window = g_object_get_data(G_OBJECT(it->data), "window");
        for (int i = 0; window && i < adw_tab_view_get_n_pages(window->tabs); i++) {
            Layout *layout = page_layout(adw_tab_view_get_nth_page(window->tabs, i));
            for (guint j = 0; j < layout->panes->len; j++) {
                Tab *pane = g_ptr_array_index(layout->panes, j);
                if (pane->serial == serial) { close_pane(window, pane); return G_SOURCE_REMOVE; }
            }
        }
    }
    return G_SOURCE_REMOVE;
}

/* As on Windows, a pane whose shell exits closes unless the user keeps it.
 * A failed shell stays open so its last output, often an error, is readable. */
static void close_exited(Tab *tab) {
    if (!tab->output_ended || !tab->child_done || !tab->child_succeeded || settings.hold_on_exit) return;
    g_idle_add(close_exited_later, g_memdup2(&tab->serial, sizeof tab->serial));
}

static gboolean read_output(gint fd, GIOCondition condition, gpointer data) {
    Tab *tab = data;
    char buffer[16384];
    gboolean ended = FALSE;
    /* Yield to GTK even when a process continuously floods the PTY. */
    for (int iteration = 0; iteration < 16; iteration++) {
        ssize_t count = read(fd, buffer, sizeof buffer);
        if (count > 0) {
            clear_hover(tab);
            zgtk_feed(tab->core, buffer, (size_t)count);
        } else if (count < 0 && errno == EINTR) continue;
        else if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            ended = (condition & (G_IO_HUP | G_IO_ERR)) != 0;
            break;
        } else { ended = TRUE; break; } /* Linux PTYs return EIO at EOF. */
    }
    /* OSC 22 may change the pointer while it is still; a link keeps its own. */
    if (!tab->hover_present) gtk_widget_set_cursor_from_name(tab->area, zgtk_mouse_shape(tab->core));
    gtk_widget_queue_draw(tab->area);
    schedule_search(tab);
    if (ended) zgtk_program_ended(tab->core);
    /* As on Windows, a background tab that prints stays marked until selected. */
    if (tab->page && !adw_tab_page_get_selected(tab->page)) adw_tab_page_set_needs_attention(tab->page, TRUE);
    watch_synchronized_output(tab);
    update_status(tab);
    refresh_process(tab, FALSE);
    if (!ended) return G_SOURCE_CONTINUE;
    tab->read_source = 0;
    if (tab->write_source) { g_source_remove(tab->write_source); tab->write_source = 0; }
    close(tab->master);
    tab->master = -1;
    tab->status_title = "Shell exited";
    show_title(tab);
    tab->output_ended = TRUE;
    close_exited(tab);
    return G_SOURCE_REMOVE;
}

static void child_exited(GPid pid, gint status, gpointer data) {
    Tab *tab = data;
    tab->child = 0;
    tab->child_source = 0;
    g_spawn_close_pid(pid);
    tab->child_done = TRUE;
    tab->child_succeeded = g_spawn_check_wait_status(status, NULL);
    close_exited(tab);
}

/* Once its tab is gone, a child still needs reaping. A bounded grace period
 * prevents a shell ignoring SIGHUP from leaking after its window closes. */
typedef struct { pid_t pid; guint timer; GApplication *application; } Reaper;
static gboolean kill_child(gpointer data) {
    Reaper *reaper = data;
    kill(reaper->pid, SIGKILL);
    reaper->timer = 0;
    return G_SOURCE_REMOVE;
}
static void reap_child(GPid pid, gint status, gpointer data) {
    (void)status;
    Reaper *reaper = data;
    if (reaper->timer) g_source_remove(reaper->timer);
    g_spawn_close_pid(pid);
    g_application_release(reaper->application);
    g_free(reaper);
}

static void stop_session(Tab *tab) {
    g_cancellable_cancel(tab->clipboard_read);
    if (tab->read_source) g_source_remove(tab->read_source);
    if (tab->write_source) g_source_remove(tab->write_source);
    if (tab->search_source) g_source_remove(tab->search_source);
    g_clear_handle_id(&tab->synchronized_source, g_source_remove);
    if (tab->master >= 0) close(tab->master);
    tab->read_source = tab->write_source = tab->search_source = 0;
    tab->master = -1;
    if (tab->child) {
        g_source_remove(tab->child_source);
        kill(-tab->child, SIGHUP);
        kill(tab->child, SIGHUP);
        Reaper *reaper = g_new0(Reaper, 1);
        reaper->pid = tab->child;
        reaper->application = tab->application;
        g_application_hold(reaper->application);
        reaper->timer = g_timeout_add(1000, kill_child, reaper);
        g_child_watch_add(tab->child, reap_child, reaper);
        tab->child = 0;
        tab->child_source = 0;
    }
}

static void destroy_tab(gpointer data) {
    Tab *tab = data;
    if (dragging_pane == tab) dragging_pane = NULL;
    stop_session(tab);
    g_clear_handle_id(&tab->autoscroll_source, g_source_remove);
    g_clear_handle_id(&tab->title_source, g_source_remove);
    g_clear_handle_id(&tab->copy_flash_source, g_source_remove);
    g_object_unref(tab->clipboard_read);
    zgtk_destroy(tab->core);
    zgtk_images_clear(&tab->images);
    if (tab->cr) cairo_destroy(tab->cr);
    if (tab->scene) cairo_surface_destroy(tab->scene);
    g_byte_array_unref(tab->pending);
    g_object_unref(tab->im);
    g_hash_table_unref(tab->text_layouts);
    g_array_unref(tab->edges[0]);
    g_array_unref(tab->edges[1]);
    g_object_unref(tab->layout);
    pango_font_description_free(tab->font);
    g_free(tab->title);
    g_free(tab->process);
    g_free(tab->status_label);
    g_free(tab);
}

static void show_search_status(Tab *tab, SearchStatus status) {
    clear_hover(tab);
    char text[64];
    const char *query = gtk_editable_get_text(GTK_EDITABLE(tab->search_entry));
    if (status.failed) g_strlcpy(text, strlen(query) > 256 ? "Query too long" : "Search failed", sizeof text);
    else if (!*query) text[0] = 0;
    else if (!status.matches && !status.scanning) g_strlcpy(text, "No matches", sizeof text);
    else g_snprintf(text, sizeof text, "%d / %u%s", status.active + 1, status.matches, status.scanning ? "+" : "");
    gtk_label_set_text(GTK_LABEL(tab->search_count), text);
    gtk_widget_set_sensitive(tab->search_previous, status.matches > 0 && !status.failed);
    gtk_widget_set_sensitive(tab->search_next, status.matches > 0 && !status.failed);
    if (status.failed) gtk_widget_add_css_class(tab->search_entry, "error");
    else gtk_widget_remove_css_class(tab->search_entry, "error");
    gtk_widget_queue_draw(tab->area);
}

static gboolean search_tick(gpointer data) {
    Tab *tab = data;
    SearchStatus status = zgtk_search_tick(tab->core);
    show_search_status(tab, status);
    if (status.scanning) return G_SOURCE_CONTINUE;
    tab->search_source = 0;
    return G_SOURCE_REMOVE;
}

static void schedule_search(Tab *tab) {
    if (gtk_search_bar_get_search_mode(tab->search_bar) && !tab->search_source)
        tab->search_source = g_idle_add(search_tick, tab);
}

static void search_changed(GtkSearchEntry *entry, gpointer data) {
    Tab *tab = data;
    if (!gtk_search_bar_get_search_mode(tab->search_bar)) return;
    const char *query = gtk_editable_get_text(GTK_EDITABLE(entry));
    zgtk_search_set(tab->core, query, strlen(query));
    schedule_search(tab);
}

static void search_mode_changed(GtkSearchBar *bar, GParamSpec *property, gpointer data) {
    (void)property;
    Tab *tab = data;
    clear_hover(tab);
    if (gtk_search_bar_get_search_mode(bar)) search_changed(GTK_SEARCH_ENTRY(tab->search_entry), tab);
    else {
        if (tab->search_source) { g_source_remove(tab->search_source); tab->search_source = 0; }
        zgtk_search_clear(tab->core);
        gtk_widget_queue_draw(tab->area);
        gtk_widget_grab_focus(tab->area);
    }
}

static void search_stop(GtkSearchEntry *entry, gpointer data) {
    (void)entry;
    gtk_search_bar_set_search_mode(((Tab *)data)->search_bar, FALSE);
}
static void search_next(GtkWidget *widget, gpointer data) {
    (void)widget;
    Tab *tab = data;
    show_search_status(tab, zgtk_search_navigate(tab->core, TRUE));
}
static void search_previous(GtkWidget *widget, gpointer data) {
    (void)widget;
    Tab *tab = data;
    show_search_status(tab, zgtk_search_navigate(tab->core, FALSE));
}
static gboolean search_key(GtkEventControllerKey *controller, guint keyval,
                           guint keycode, GdkModifierType state, gpointer data) {
    (void)controller; (void)keycode;
    if ((state & GDK_SHIFT_MASK) && (keyval == GDK_KEY_Return || keyval == GDK_KEY_KP_Enter)) {
        search_previous(NULL, data);
        return TRUE;
    }
    return FALSE;
}

static void resize(GtkDrawingArea *area, int width, int height, gpointer data) {
    (void)area;
    Tab *tab = data;
    clear_hover(tab);
    int columns = CLAMP((width - 2 * settings.padding_x) / tab->cell_width, 1, 65535);
    int rows = CLAMP((height - 2 * settings.padding_y) / tab->cell_height, 1, 65535);
    /* Centred content splits the leftover space evenly, as on macOS and Windows. */
    int left = settings.centred ? MAX(settings.padding_x, (width - columns * tab->cell_width) / 2) : settings.padding_x;
    int top = settings.centred ? MAX(settings.padding_y, (height - rows * tab->cell_height) / 2) : settings.padding_y;
    if (left != tab->left || top != tab->top) {
        tab->left = left;
        tab->top = top;
        tab->repaint = TRUE; /* The retained scene is drawn at the old origin. */
        gtk_widget_queue_draw(tab->area);
    }
    if (columns == tab->columns && rows == tab->rows) return;
    if (!zgtk_resize(tab->core, (uint16_t)columns, (uint16_t)rows,
                       (uint32_t)tab->cell_width, (uint32_t)tab->cell_height)) return;
    tab->columns = columns;
    tab->rows = rows;
    schedule_search(tab);
    struct winsize size = { .ws_row = (unsigned short)rows, .ws_col = (unsigned short)columns };
    if (tab->master >= 0) ioctl(tab->master, TIOCSWINSZ, &size);
}

static void draw(GtkDrawingArea *area, cairo_t *cr, int width, int height, gpointer data) {
    (void)area;
    Tab *tab = data;
    int scale = gtk_widget_get_scale_factor(tab->area);
    int scene_height = height + tab->cell_height;
    gboolean force = !tab->scene || tab->scene_width != width || tab->repaint ||
        tab->scene_height != scene_height || tab->scene_scale != scale;
    tab->repaint = FALSE;
    if (force) {
        if (tab->cr) cairo_destroy(tab->cr);
        if (tab->scene) cairo_surface_destroy(tab->scene);
        tab->scene = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width * scale, scene_height * scale);
        cairo_surface_set_device_scale(tab->scene, scale, scale);
        tab->cr = cairo_create(tab->scene);
        tab->scene_width = width;
        tab->scene_height = scene_height;
        tab->scene_scale = scale;
    }
    if (!zgtk_render_retained(tab->core, force)) g_warning("Unable to render terminal");
    cairo_rectangle(cr, 0, 0, width, height);
    fill_background(cr, tab->background | ZGTK_DEFAULT_BACKGROUND);
    cairo_save(cr);
    double grid_bottom = tab->top + tab->rows * tab->cell_height;
    if (settings.padding_colour) {
        for (int i = 0; i < 2; i++) for (guint j = 0; j < tab->edges[i]->len; j++) {
            Edge *e = &g_array_index(tab->edges[i], Edge, j);
            cairo_rectangle(cr, e->left, i ? grid_bottom : 0, (e->right < 0 ? width : e->right) - e->left,
                            i ? height - grid_bottom : tab->top);
            fill_background(cr, e->colour);
        }
        cairo_rectangle(cr, 0, tab->top, width, tab->rows * tab->cell_height);
    } else {
        cairo_rectangle(cr, tab->left, tab->top,
                        tab->columns * tab->cell_width, tab->rows * tab->cell_height);
    }
    cairo_clip(cr);
    /* Snap to physical pixels. Fraction-only events reuse the stationary scene:
     * no Pango shaping, cell drawing, image decoding or surface allocation. */
    double offset = round(tab->scroll_offset * tab->cell_height * scale) / scale;
    cairo_set_source_surface(cr, tab->scene, 0, -offset);
    cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_NEAREST);
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE); /* The scene carries its own alpha. */
    cairo_paint(cr);
    cairo_set_operator(cr, CAIRO_OPERATOR_OVER);
    /* Link hint badges sit above the retained scene, black on amber as on Windows. */
    for (size_t i = 0; zgtk_hints_active(tab->core) && i < tab->hint_count; i++) {
        uint16_t column, row;
        const char *label;
        size_t length;
        if (!zgtk_hint_label(tab->core, i, &column, &row, &label, &length)) continue;
        double left = tab->left + column * tab->cell_width;
        double top = tab->top + row * tab->cell_height - offset;
        colour(cr, 0xffc400, 1);
        cairo_rectangle(cr, left, top, (double)length * tab->cell_width, tab->cell_height);
        cairo_fill(cr);
        colour(cr, 0x000000, 1);
        pango_layout_set_text(tab->layout, label, (int)length);
        cairo_move_to(cr, left, top + tab->text_offset);
        pango_cairo_show_layout(cr, tab->layout);
    }
    cairo_restore(cr);
    if (tab->owner->panes->len > 1 && tab->id == zgtk_layout_focused(tab->owner->tree)) {
        GdkRGBA *accent = adw_style_manager_get_accent_color_rgba(
            adw_style_manager_get_for_display(gtk_widget_get_display(tab->area)));
        gdk_cairo_set_source_rgba(cr, accent);
        gdk_rgba_free(accent);
        cairo_set_line_width(cr, 2);
        cairo_rectangle(cr, 1, 1, width - 2, height - 2);
        cairo_stroke(cr);
    }
    if (tab->drop_edge >= 0) { /* Shade the half the dragged pane would take. */
        GdkRGBA *accent = adw_style_manager_get_accent_color_rgba(
            adw_style_manager_get_for_display(gtk_widget_get_display(tab->area)));
        cairo_set_source_rgba(cr, accent->red, accent->green, accent->blue, 0.3);
        gdk_rgba_free(accent);
        cairo_rectangle(cr, tab->drop_edge == 1 ? width / 2. : 0, tab->drop_edge == 3 ? height / 2. : 0,
                        tab->drop_edge < 2 ? width / 2. : width, tab->drop_edge < 2 ? height : height / 2.);
        cairo_fill(cr);
    }
}

static uint16_t modifiers(GdkModifierType state) {
    return (state & GDK_SHIFT_MASK ? 1 : 0) | (state & GDK_CONTROL_MASK ? 2 : 0) |
           (state & GDK_ALT_MASK ? 4 : 0) | (state & GDK_SUPER_MASK ? 8 : 0);
}

static void paste_ready(GObject *object, GAsyncResult *result, gpointer data) {
    /* The weak reference avoids keeping a closed tab alive during a slow
     * clipboard transfer. Cancellation alone does not prevent its callback. */
    GWeakRef *weak = data;
    GtkWidget *area = g_weak_ref_get(weak);
    GError *error = NULL;
    char *text = gdk_clipboard_read_text_finish(GDK_CLIPBOARD(object), result, &error);
    if (area) {
        Tab *tab = g_object_get_data(G_OBJECT(area), "terminal");
        if (tab && !g_cancellable_is_cancelled(tab->clipboard_read)) {
            if (text) zgtk_paste(tab->core, text, strlen(text));
            if (error && !g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED))
                adw_toast_overlay_add_toast(tab->window->toasts, adw_toast_new("Clipboard does not contain readable text"));
        }
        g_object_unref(area);
    }
    g_clear_error(&error);
    g_free(text);
    g_weak_ref_clear(weak);
    g_free(weak);
}

/* Dropped files paste as POSIX shell-quoted paths separated by spaces, the
 * same text macOS produces. Files without a local path are skipped. */
static gboolean files_dropped(GtkDropTarget *target, const GValue *value, double x, double y, gpointer data) {
    (void)target; (void)x; (void)y;
    Tab *tab = data;
    GString *command = g_string_new(NULL);
    for (GSList *it = gdk_file_list_get_files(g_value_get_boxed(value)); it; it = it->next) {
        char *path = g_file_get_path(it->data);
        if (!path) continue;
        char *quoted = g_shell_quote(path);
        if (command->len) g_string_append_c(command, ' ');
        g_string_append(command, quoted);
        g_free(quoted);
        g_free(path);
    }
    gboolean pasted = command->len != 0;
    if (pasted) {
        gtk_widget_grab_focus(tab->area);
        zgtk_paste(tab->core, command->str, command->len);
        gtk_widget_queue_draw(tab->area);
    }
    g_string_free(command, TRUE);
    return pasted;
}

static gboolean end_copy_flash(gpointer data) {
    Tab *tab = data;
    tab->copy_flash_source = 0;
    tab->copy_flash = FALSE;
    tab->repaint = TRUE;
    gtk_widget_queue_draw(tab->area);
    return G_SOURCE_REMOVE;
}

/* Every copy of a selection flashes it for 150 ms, as on Windows and macOS. */
static void copy_selection(Tab *tab) {
    if (!zgtk_copy(tab->core)) return;
    g_clear_handle_id(&tab->copy_flash_source, g_source_remove);
    tab->copy_flash = TRUE;
    tab->repaint = TRUE;
    tab->copy_flash_source = g_timeout_add(150, end_copy_flash, tab);
    gtk_widget_queue_draw(tab->area);
}

static void paste(Tab *tab) {
    GWeakRef *weak = g_new0(GWeakRef, 1);
    g_weak_ref_init(weak, tab->area);
    gdk_clipboard_read_text_async(gtk_widget_get_clipboard(tab->area), tab->clipboard_read, paste_ready, weak);
}

static void set_font(Tab *tab, int size) {
    clear_hover(tab);
    g_hash_table_remove_all(tab->text_layouts);
    tab->font_size = CLAMP(size, 6, 40);
    pango_font_description_set_size(tab->font, tab->font_size * PANGO_SCALE);
    pango_font_description_set_weight(tab->font, font_weight(settings.font_weight));
    pango_font_description_set_style(tab->font, PANGO_STYLE_NORMAL);
    pango_layout_set_font_description(tab->layout, tab->font);
    pango_layout_set_text(tab->layout, "M", 1);
    int natural;
    pango_layout_get_pixel_size(tab->layout, &tab->cell_width, &natural);
    tab->cell_height = (natural * settings.line_height + 99) / 100;
    tab->text_offset = (tab->cell_height - natural) / 2;
    if (gtk_widget_get_width(tab->area) > 0) {
        tab->columns = 0; /* Refresh pixel metrics even if the grid size is unchanged. */
        resize(GTK_DRAWING_AREA(tab->area), gtk_widget_get_width(tab->area), gtk_widget_get_height(tab->area), tab);
    } else if (!zgtk_resize(tab->core, (uint16_t)tab->columns, (uint16_t)tab->rows,
                            (uint32_t)tab->cell_width, (uint32_t)tab->cell_height)) {
        g_warning("Unable to initialize terminal pixel metrics");
    }
    gtk_widget_queue_draw(tab->area);
}

static void uri_opened(GObject *object, GAsyncResult *result, gpointer data);

static void end_hints(Tab *tab) {
    if (!zgtk_hints_active(tab->core)) return;
    zgtk_hints_end(tab->core);
    gtk_widget_queue_draw(tab->area);
}

/* While hints show, every key goes to them: letters narrow the labels,
 * Backspace undoes one, and Escape or a mismatch dismisses them. */
static void hint_key(Tab *tab, guint keyval) {
    guint lower = gdk_keyval_to_lower(keyval);
    uint8_t value = keyval == GDK_KEY_Escape ? 27 : keyval == GDK_KEY_BackSpace ? 8 :
                    lower >= GDK_KEY_a && lower <= GDK_KEY_z ? (uint8_t)('a' + (lower - GDK_KEY_a)) : 0;
    const char *target;
    size_t length;
    switch (zgtk_hints_key(tab->core, value, &target, &length)) {
    case 1: gtk_widget_queue_draw(tab->area); break;
    case 2: end_hints(tab); break;
    case 3:
        gdk_surface_beep(gtk_native_get_surface(GTK_NATIVE(tab->window->window)));
        end_hints(tab);
        break;
    case 4: {
        char *uri = g_strndup(target, length);
        if (tab->hint_copies) {
            gdk_clipboard_set_text(gtk_widget_get_clipboard(tab->area), uri);
        } else {
            GtkUriLauncher *launcher = gtk_uri_launcher_new(uri);
            gtk_uri_launcher_launch(launcher, tab->window->window, NULL, uri_opened, NULL);
            g_object_unref(launcher);
        }
        g_free(uri);
        end_hints(tab);
        break;
    }
    default: break;
    }
}

static gboolean key_pressed(GtkEventControllerKey *controller, guint keyval,
                            guint keycode, GdkModifierType state, gpointer data) {
    (void)keycode;
    Tab *tab = data;
    guint lower = gdk_keyval_to_lower(keyval);
    if (keyval == GDK_KEY_Return || keyval == GDK_KEY_KP_Enter) {
        g_clear_handle_id(&tab->title_source, g_source_remove);
        tab->title_source = g_timeout_add(250, refresh_process_later, tab);
    }
    if (zgtk_hints_active(tab->core)) {
        if (!gdk_key_event_is_modifier(gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(controller))))
            hint_key(tab, keyval);
        return TRUE;
    }
    if (keyval == GDK_KEY_Control_L || keyval == GDK_KEY_Control_R) {
        update_hover(tab, state | GDK_CONTROL_MASK);
        return TRUE;
    }
    clear_hover(tab);
    if ((state & (GDK_CONTROL_MASK | GDK_SHIFT_MASK)) == (GDK_CONTROL_MASK | GDK_SHIFT_MASK)) {
        if (lower == GDK_KEY_c) { copy_selection(tab); return TRUE; }
        if (lower == GDK_KEY_u) {
            /* Alt copies the chosen link instead of opening it. */
            tab->hint_copies = (state & GDK_ALT_MASK) != 0;
            tab->hint_count = zgtk_hints_begin(tab->core);
            gtk_widget_queue_draw(tab->area);
            return TRUE;
        }
        if (lower == GDK_KEY_v) { paste(tab); return TRUE; }
        if (keyval == GDK_KEY_Up || keyval == GDK_KEY_Down) {
            tab->prompt_keys[keyval == GDK_KEY_Down] = keycode;
            zgtk_navigate_prompt(tab->core, keyval == GDK_KEY_Down);
            gtk_widget_queue_draw(tab->area);
            return TRUE;
        }
    }
    if ((state & GDK_SHIFT_MASK) && keyval == GDK_KEY_Insert) { paste(tab); return TRUE; }
    if ((state & GDK_CONTROL_MASK) && keyval == GDK_KEY_Insert) { copy_selection(tab); return TRUE; }
    if (keyval == GDK_KEY_Menu || ((state & GDK_SHIFT_MASK) && keyval == GDK_KEY_F10)) {
        show_menu(tab, tab->left, tab->top);
        return TRUE;
    }
    /* Ctrl+1 to Ctrl+9 select a tab by position, as on Windows. */
    if ((state & (GDK_CONTROL_MASK | GDK_SHIFT_MASK | GDK_ALT_MASK)) == GDK_CONTROL_MASK &&
        keyval >= GDK_KEY_1 && keyval <= GDK_KEY_9) {
        int index = (int)(keyval - GDK_KEY_1);
        if (index < adw_tab_view_get_n_pages(tab->window->tabs)) {
            adw_tab_view_set_selected_page(tab->window->tabs, adw_tab_view_get_nth_page(tab->window->tabs, index));
            return TRUE;
        }
    }
    if (state & GDK_CONTROL_MASK) {
        if (keyval == GDK_KEY_plus || keyval == GDK_KEY_equal) { set_font(tab, tab->font_size + 1); return TRUE; }
        if (keyval == GDK_KEY_minus) { set_font(tab, tab->font_size - 1); return TRUE; }
        if (keyval == GDK_KEY_0) { set_font(tab, settings.font_size); return TRUE; }
    }
    GdkEvent *event = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(controller));
    GdkModifierType consumed = gdk_key_event_get_consumed_modifiers(event);
    if (!((state & ~consumed) & (GDK_CONTROL_MASK | GDK_ALT_MASK | GDK_SUPER_MASK))) {
        tab->key_event = event;
        gboolean handled = gtk_im_context_filter_keypress(tab->im, event);
        tab->key_event = NULL;
        if (handled) return TRUE;
    }
    char text[8] = {0};
    gunichar unicode = gdk_keyval_to_unicode(keyval);
    int length = unicode >= 32 && unicode != 127 ? g_unichar_to_utf8(unicode, text) : 0;
    const char *name = gdk_keyval_name(keyval);
    zgtk_key(tab->core, name ? name : "", modifiers(state),
             modifiers(gdk_key_event_get_consumed_modifiers(event)), text, (size_t)length, false);
    gtk_widget_queue_draw(tab->area);
    return TRUE;
}

static void key_released(GtkEventControllerKey *controller, guint keyval,
                         guint keycode, GdkModifierType state, gpointer data) {
    (void)controller; (void)keycode;
    Tab *tab = data;
    for (int i = 0; i < 2; i++) if (tab->prompt_keys[i] == keycode && keycode) {
        tab->prompt_keys[i] = 0;
        return;
    }
    const char *name = gdk_keyval_name(keyval);
    zgtk_key(tab->core, name ? name : "", modifiers(state), 0, "", 0, true);
    if (keyval == GDK_KEY_Control_L || keyval == GDK_KEY_Control_R) state &= ~GDK_CONTROL_MASK;
    update_hover(tab, state);
}

static void commit(GtkIMContext *im, const char *text, gpointer data) {
    (void)im;
    Tab *tab = data;
    /* IME commits are typed text, not bracketed paste. */
    GdkEvent *event = tab->key_event;
    const char *name = event ? gdk_keyval_name(gdk_key_event_get_keyval(event)) : "";
    zgtk_key(tab->core, name ? name : "", event ? modifiers(gdk_event_get_modifier_state(event)) : 0,
             event ? modifiers(gdk_key_event_get_consumed_modifiers(event)) : 0, text, strlen(text), false);
    gtk_widget_queue_draw(tab->area);
}

static void pane_enter(GtkEventControllerFocus *controller, gpointer data) {
    (void)controller;
    Tab *tab = data;
    if (!tab->owner->rebuilding) {
        zgtk_layout_focus(tab->owner->tree, tab->id);
        show_title(tab);
        for (guint i = 0; i < tab->owner->panes->len; i++)
            gtk_widget_queue_draw(((Tab *)g_ptr_array_index(tab->owner->panes, i))->area);
    }
}
static void focus_enter(GtkEventControllerFocus *controller, gpointer data) {
    (void)controller;
    Tab *tab = data;
    gtk_im_context_focus_in(tab->im);
    zgtk_focus(tab->core, true);
    update_status(tab); /* Focus acknowledges finished results. */
    sync_progress(tab->application);
    gtk_widget_queue_draw(tab->area);
}
static void focus_leave(GtkEventControllerFocus *controller, gpointer data) {
    (void)controller;
    Tab *tab = data;
    cancel_pointer(tab->area, tab);
    end_hints(tab);
    gtk_im_context_focus_out(tab->im);
    zgtk_focus(tab->core, false);
    gtk_widget_queue_draw(tab->area);
}

static void pointer_cell(Tab *tab, double x, double y, int *column, int *row) {
    *column = (int)CLAMP((x - tab->left) / tab->cell_width, 0, tab->columns - 1);
    *row = (int)CLAMP((y - tab->top) / tab->cell_height + tab->scroll_offset,
                      0, tab->rows - (tab->scroll_offset > 0 ? 0 : 1));
}

static void select_at(Tab *tab, double x, double y, bool begin) {
    int column, row;
    pointer_cell(tab, x, y, &column, &row);
    if (begin) {
        tab->selection_column = column;
        tab->selection_row = row;
        tab->selection_moved = FALSE;
    } else if (column != tab->selection_column || row != tab->selection_row) {
        tab->selection_moved = TRUE;
    }
    zgtk_select(tab->core, (uint16_t)column, (uint16_t)row, begin, tab->selection_unit, tab->rectangle);
    gtk_widget_queue_draw(tab->area);
}

static void stop_selection(Tab *tab) {
    tab->selecting = FALSE;
    g_clear_handle_id(&tab->autoscroll_source, g_source_remove);
}

/* While a drag selection is above or below the grid, scroll toward the
 * pointer, faster the further away it is, and extend the selection. */
static gboolean autoscroll(gpointer data) {
    Tab *tab = data;
    double top = tab->top, bottom = tab->top + tab->rows * tab->cell_height;
    double distance = tab->pointer_y < top ? tab->pointer_y - top :
                      tab->pointer_y >= bottom ? tab->pointer_y - bottom + 1 : 0;
    if (distance == 0) return G_SOURCE_CONTINUE;
    int rows = MIN((int)(fabs(distance) / tab->cell_height) + 1, 8);
    zgtk_scroll(tab->core, distance < 0 ? -rows : rows);
    select_at(tab, tab->pointer_x, CLAMP(tab->pointer_y, top, bottom - 1), false);
    return G_SOURCE_CONTINUE;
}

/* Repeated clicks on one cell widen the selection, as on Windows: word
 * (whitespace-delimited with Shift), then quoted text, then logical line. */
static uint8_t click_unit(Tab *tab, double x, double y, GdkModifierType state) {
    int column, row, interval;
    pointer_cell(tab, x, y, &column, &row);
    g_object_get(gtk_widget_get_settings(tab->area), "gtk-double-click-time", &interval, NULL);
    gint64 now = g_get_monotonic_time();
    gboolean repeat = tab->click_count && column == tab->selection_column && row == tab->selection_row &&
                      now - tab->last_click_time <= (gint64)interval * 1000;
    tab->click_count = repeat ? MIN(tab->click_count + 1, 4) : 1;
    tab->last_click_time = now;
    switch (tab->click_count) {
    case 1: return SELECT_CELL;
    case 2: return state & GDK_SHIFT_MASK ? SELECT_WHITESPACE : SELECT_WORD;
    case 3: return SELECT_QUOTE;
    default: return SELECT_LOGICAL_LINE;
    }
}
static void clear_hover(Tab *tab) {
    zgtk_clear_hover(tab->core);
    if (!tab->hover_present) return;
    tab->hover_present = FALSE;
    gtk_widget_set_cursor_from_name(tab->area, zgtk_mouse_shape(tab->core));
    gtk_widget_set_tooltip_text(tab->area, NULL);
    gtk_widget_queue_draw(tab->area);
}

static const char *link_at_pointer(Tab *tab, GdkModifierType state) {
    if (!tab->pointer_inside || !(state & GDK_CONTROL_MASK) || (state & GDK_SHIFT_MASK)) return NULL;
    double x = tab->pointer_x - tab->left, y = tab->pointer_y - tab->top;
    if (x < 0 || y < 0 || x >= tab->columns * tab->cell_width || y >= tab->rows * tab->cell_height) return NULL;
    size_t length = 0;
    const char *bytes = zgtk_link_at(tab->core, (uint16_t)(x / tab->cell_width),
                                    (uint16_t)(y / tab->cell_height + tab->scroll_offset), &length);
    return bytes;
}

static void update_hover(Tab *tab, GdkModifierType state) {
    const char *uri = link_at_pointer(tab, state);
    if (uri) {
        const int column = (int)((tab->pointer_x - tab->left) / tab->cell_width);
        const int row = (int)((tab->pointer_y - tab->top) / tab->cell_height + tab->scroll_offset);
        if (!tab->hover_present || tab->hover_column != column || tab->hover_row != row ||
            g_strcmp0(gtk_widget_get_tooltip_text(tab->area), uri) != 0) {
            tab->hover_present = TRUE;
            tab->hover_column = column;
            tab->hover_row = row;
            gtk_widget_set_cursor_from_name(tab->area, "pointer");
            gtk_widget_set_tooltip_text(tab->area, uri);
            gtk_widget_queue_draw(tab->area);
        }
    } else if (tab->hover_present || !tab->pointer_inside ||
               !(state & GDK_CONTROL_MASK) || (state & GDK_SHIFT_MASK)) clear_hover(tab);
}

static gboolean report_mouse(Tab *tab, uint8_t action, uint8_t button, GdkModifierType state) {
    return zgtk_mouse(tab->core, action, button, (int32_t)tab->pointer_x, (int32_t)tab->pointer_y,
        (uint32_t)gtk_widget_get_width(tab->area), (uint32_t)gtk_widget_get_height(tab->area),
        (uint32_t)tab->cell_width, (uint32_t)tab->cell_height, (uint32_t)tab->left, (uint32_t)tab->top,
        modifiers(state), tab->reported_buttons != 0);
}

static void cancel_pointer(GtkWidget *widget, gpointer data) {
    (void)widget;
    Tab *tab = data;
    /* Close presses on their original PTY now. Later physical releases must
     * not reach a newly focused pane, a reparented tab, or a new gesture. */
    for (guint button = 1; button <= 3; button++) if (tab->reported_buttons & (1u << button)) {
        tab->reported_buttons &= ~(1u << button);
        report_mouse(tab, 1, (uint8_t)button, 0);
    }
    stop_selection(tab);
    tab->pointer_inside = FALSE;
    clear_hover(tab);
}

static void uri_opened(GObject *object, GAsyncResult *result, gpointer data) {
    (void)data;
    GError *error = NULL;
    if (!gtk_uri_launcher_launch_finish(GTK_URI_LAUNCHER(object), result, &error)) {
        g_message("Unable to open terminal link: %s", error->message);
        g_error_free(error);
    }
}

static void destroy_menu(GtkWidget *area, gpointer data) {
    (void)area;
    Tab *tab = data;
    g_clear_pointer(&tab->menu, gtk_widget_unparent);
}

/* Menu labels treat underscores as mnemonics, so double them in tab titles. */
static void update_tab_menu(Window *window) {
    g_menu_remove_all(window->tab_menu);
    int selected = 0;
    for (int i = 0; i < adw_tab_view_get_n_pages(window->tabs); i++) {
        AdwTabPage *page = adw_tab_view_get_nth_page(window->tabs, i);
        if (adw_tab_page_get_selected(page)) selected = i;
        char **parts = g_strsplit(adw_tab_page_get_title(page), "_", -1);
        char *label = g_strjoinv("__", parts);
        GMenuItem *item = g_menu_item_new(label, NULL);
        g_menu_item_set_action_and_target(item, "win.select-tab", "i", i);
        g_menu_append_item(window->tab_menu, item);
        g_object_unref(item);
        g_free(label);
        g_strfreev(parts);
    }
    GAction *action = g_action_map_lookup_action(G_ACTION_MAP(window->window), "select-tab");
    g_simple_action_set_state(G_SIMPLE_ACTION(action), g_variant_new_int32(selected));
}

static void show_menu(Tab *tab, double x, double y) {
    update_tab_menu(tab->window);
    GAction *copy = g_action_map_lookup_action(G_ACTION_MAP(tab->window->window), "copy");
    g_simple_action_set_enabled(G_SIMPLE_ACTION(copy), zgtk_has_selection(tab->core));
    if (!tab->menu) {
        tab->menu = gtk_popover_menu_new_from_model(NULL);
        gtk_popover_set_has_arrow(GTK_POPOVER(tab->menu), FALSE);
        gtk_widget_set_halign(tab->menu, GTK_ALIGN_START);
        gtk_widget_set_parent(tab->menu, tab->area);
        g_signal_connect(tab->area, "destroy", G_CALLBACK(destroy_menu), tab);
    }
    /* Set on every use: a pane moved to another window takes that window's menu. */
    gtk_popover_menu_set_menu_model(GTK_POPOVER_MENU(tab->menu), tab->window->menu);
    gtk_popover_set_pointing_to(GTK_POPOVER(tab->menu), &(GdkRectangle){ (int)x, (int)y, 1, 1 });
    gtk_popover_popup(GTK_POPOVER(tab->menu));
}

static gboolean pointer_button(GtkEventControllerLegacy *controller, GdkEvent *event, gpointer data) {
    (void)controller;
    Tab *tab = data;
    GdkEventType type = gdk_event_get_event_type(event);
    if (type == GDK_GRAB_BROKEN) { cancel_pointer(tab->area, tab); return FALSE; }
    if (type != GDK_BUTTON_PRESS && type != GDK_BUTTON_RELEASE) return FALSE;
    guint button = gdk_button_event_get_button(event);
    if (button < 1 || button > 3) return FALSE;
    double x, y, tx, ty;
    if (!gdk_event_get_position(event, &x, &y)) return FALSE;
    GtkNative *native = gtk_widget_get_native(tab->area);
    gtk_native_get_surface_transform(native, &tx, &ty);
    graphene_point_t from = GRAPHENE_POINT_INIT((float)(x - tx), (float)(y - ty)), to;
    if (!gtk_widget_compute_point(GTK_WIDGET(native), tab->area, &from, &to)) return FALSE;
    tab->pointer_x = to.x; tab->pointer_y = to.y;
    GdkModifierType state = gdk_event_get_modifier_state(event);
    guint mask = 1u << button;
    if (type == GDK_BUTTON_RELEASE) {
        if (tab->reported_buttons & mask) {
            tab->reported_buttons &= ~mask;
            report_mouse(tab, 1, (uint8_t)button, state);
        } else if (button == 1 && tab->selecting) {
            select_at(tab, to.x, to.y, false);
            stop_selection(tab);
            /* Copy on select. A plain click selects nothing, so it neither
             * leaves a highlighted cell nor replaces the clipboard. */
            if (tab->selection_moved || tab->selection_unit != SELECT_CELL) copy_selection(tab);
            else zgtk_select_clear(tab->core);
            gtk_widget_queue_draw(tab->area);
        }
        return TRUE;
    }
    gtk_widget_grab_focus(tab->area);
    tab->pointer_inside = TRUE;
    clear_hover(tab);
    const char *uri = button == 1 ? link_at_pointer(tab, state) : NULL;
    if (uri) {
        /* Native URI dispatch, never a command line or shell interpolation. */
        GtkUriLauncher *launcher = gtk_uri_launcher_new(uri);
        gtk_uri_launcher_launch(launcher, tab->window->window, NULL, uri_opened, NULL);
        g_object_unref(launcher);
        return TRUE;
    }
    if (!(state & GDK_SHIFT_MASK)) {
        tab->reported_buttons |= mask;
        if (report_mouse(tab, 0, (uint8_t)button, state)) return TRUE;
        tab->reported_buttons &= ~mask;
    }
    if (button == 3) {
        show_menu(tab, to.x, to.y);
        return TRUE;
    }
    if (button == 1) {
        tab->selection_unit = click_unit(tab, to.x, to.y, state);
        tab->selecting = TRUE;
        tab->rectangle = (state & GDK_ALT_MASK) != 0;
        select_at(tab, to.x, to.y, true);
        if (!tab->autoscroll_source) tab->autoscroll_source = g_timeout_add(33, autoscroll, tab);
    }
    return TRUE;
}

static void pointer_motion(GtkEventControllerMotion *controller, double x, double y, gpointer data) {
    Tab *tab = data;
    tab->pointer_x = x; tab->pointer_y = y;
    tab->pointer_inside = TRUE;
    GdkModifierType state = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(controller));
    if (tab->selecting) select_at(tab, x, y, false);
    else if (!(state & GDK_SHIFT_MASK)) {
        uint8_t button = 0;
        for (uint8_t i = 1; i <= 3; i++) if (tab->reported_buttons & (1u << i)) { button = i; break; }
        /* A local/overridden press must never become a protocol drag. */
        if (button || !(state & (GDK_BUTTON1_MASK | GDK_BUTTON2_MASK | GDK_BUTTON3_MASK)))
            report_mouse(tab, 2, button, state);
    }
    update_hover(tab, state);
}

static void pointer_leave(GtkEventControllerMotion *controller, gpointer data) {
    (void)controller;
    Tab *tab = data;
    tab->pointer_inside = FALSE;
    clear_hover(tab);
}

static gboolean scroll(GtkEventControllerScroll *controller, double dx, double dy, gpointer data) {
    Tab *tab = data;
    GdkModifierType state = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(controller));
    clear_hover(tab);
    gboolean pixels = gtk_event_controller_scroll_get_unit(controller) == GDK_SCROLL_UNIT_SURFACE;
    if (!(state & GDK_SHIFT_MASK) && zgtk_mouse_tracking(tab->core)) {
        tab->wheel_y += pixels ? dy / tab->cell_height : dy;
        tab->wheel_x += pixels ? dx / tab->cell_width : dx;
        int vertical = (int)tab->wheel_y, horizontal = (int)tab->wheel_x;
        tab->wheel_y -= vertical;
        tab->wheel_x -= horizontal;
        for (int i = 0; i < ABS(vertical); i++) report_mouse(tab, 0, vertical < 0 ? 4 : 5, state);
        for (int i = 0; i < ABS(horizontal); i++) report_mouse(tab, 0, horizontal < 0 ? 6 : 7, state);
    } else {
        tab->wheel_x = tab->wheel_y = 0;
        if (dy) zgtk_scroll_fractional(tab->core, pixels ? dy / tab->cell_height : dy * 3);
    }
    gtk_widget_queue_draw(tab->area);
    return TRUE;
}

static void new_tab_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    new_tab(data);
}
static void new_window_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Window *window = data;
    g_application_activate(G_APPLICATION(gtk_window_get_application(window->window)));
}
static void output_piped(GObject *object, GAsyncResult *result, gpointer data) {
    (void)data;
    GError *error = NULL;
    if (!g_subprocess_communicate_finish(G_SUBPROCESS(object), result, NULL, NULL, &error)) {
        g_message("Unable to send command output: %s", error->message);
        g_error_free(error);
    }
}

/* Like macOS, a configured output command receives the latest command's
 * output on standard input and starts in the pane's reported directory.
 * Output over 4 MiB is not sent. */
static void pipe_command_output(Tab *tab) {
    size_t length;
    char *output = zgtk_last_command_output(tab->core, &length);
    const char *problem = !output ? "No command output available" :
                          length > 4194304 ? "Command output is too large to send" : NULL;
    if (problem) {
        free(output);
        adw_toast_overlay_add_toast(tab->window->toasts, adw_toast_new(problem));
        return;
    }
    GSubprocessLauncher *launcher = g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_STDIN_PIPE);
    char *directory = reported_directory(tab);
    if (directory) g_subprocess_launcher_set_cwd(launcher, directory);
    GError *error = NULL;
    GSubprocess *process = g_subprocess_launcher_spawn(launcher, &error, "/bin/sh", "-c", settings.pipe_command, NULL);
    GBytes *bytes = g_bytes_new_with_free_func(output, length, free, output);
    if (process) {
        g_subprocess_communicate_async(process, bytes, NULL, output_piped, NULL);
        g_object_unref(process);
    } else {
        adw_toast_overlay_add_toast(tab->window->toasts, adw_toast_new("Unable to run the output command"));
        g_error_free(error);
    }
    g_bytes_unref(bytes);
    g_free(directory);
    g_object_unref(launcher);
}

static void copy_command_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Window *window = data;
    Tab *tab = selected_pane(window);
    if (!tab) return;
    if (*settings.pipe_command) pipe_command_output(tab);
    else if (!zgtk_copy_last_command(tab->core))
        adw_toast_overlay_add_toast(window->toasts, adw_toast_new("No command output available"));
}
static void select_tab_action(GSimpleAction *action, GVariant *value, gpointer data) {
    Window *window = data;
    int index = g_variant_get_int32(value);
    if (index < 0 || index >= adw_tab_view_get_n_pages(window->tabs)) return;
    g_simple_action_set_state(action, value);
    adw_tab_view_set_selected_page(window->tabs, adw_tab_view_get_nth_page(window->tabs, index));
}
static void profile_tab_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action;
    int index = g_variant_get_int32(parameter);
    if (index >= 0 && index < settings.profile_count) new_profile_tab(data, &settings.profiles[index], NULL);
}

static void apply_tab_settings(Tab *tab) {
    pango_font_description_set_family(tab->font, settings.font);
    tab->repaint = TRUE; /* Padding colours live in the retained scene. */
    set_font(tab, settings.font_size);
    int theme = adw_style_manager_get_dark(adw_style_manager_get_default()) ? settings.dark_theme : settings.light_theme;
    if (!zgtk_configure(tab->core, theme, settings.palette, settings.tint_panes ? tab->tint : -1, settings.scrollback, settings.intense,
                        settings.clipboard, settings.clipboard_limit))
        adw_toast_overlay_add_toast(tab->window->toasts, adw_toast_new("Unable to apply terminal settings"));
    zgtk_set_command_notifications(tab->core, settings.command_notifications);
    schedule_search(tab);
    gtk_widget_queue_draw(tab->area);
}

static void update_profile_menu(Window *window) {
    g_menu_remove_all(window->profile_menu);
    for (int i = 0; i < settings.profile_count; i++) {
        GMenuItem *item = g_menu_item_new(settings.profiles[i].name, NULL);
        g_menu_item_set_action_and_target(item, "win.profile-tab", "i", i);
        g_menu_append_item(window->profile_menu, item);
        g_object_unref(item);
    }
}

static void apply_settings(gpointer data) {
    GtkApplication *app = data;
    adw_style_manager_set_color_scheme(adw_style_manager_get_default(), settings.scheme == 1 ?
        ADW_COLOR_SCHEME_FORCE_LIGHT : settings.scheme == 2 ? ADW_COLOR_SCHEME_FORCE_DARK : ADW_COLOR_SCHEME_DEFAULT);
    for (GList *it = gtk_application_get_windows(app); it; it = it->next) {
        Window *window = g_object_get_data(G_OBJECT(it->data), "window");
        if (!window) continue;
        update_profile_menu(window);
        update_translucency(window);
        for (int i = 0; i < adw_tab_view_get_n_pages(window->tabs); i++) {
            Layout *layout = page_layout(adw_tab_view_get_nth_page(window->tabs, i));
            for (guint j = 0; j < layout->panes->len; j++)
                apply_tab_settings(g_ptr_array_index(layout->panes, j));
        }
    }
}

static void appearance_changed(AdwStyleManager *manager, GParamSpec *property, gpointer data) {
    (void)manager; (void)property;
    apply_settings(data);
}

static void settings_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Window *window = data;
    settings_present(window->window, &settings, apply_settings, gtk_window_get_application(window->window));
}

static void close_tab_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Window *window = data;
    AdwTabPage *page = adw_tab_view_get_selected_page(window->tabs);
    if (page) adw_tab_view_close_page(window->tabs, page);
}
/* As on macOS, closing asks first only when it would end a foreground job:
 * a process group other than the pane's shell, which leads its own group. */
static gboolean has_foreground_job(Tab *tab) {
    if (tab->master < 0 || tab->child <= 0) return FALSE;
    pid_t group = tcgetpgrp(tab->master);
    return group > 0 && group != tab->child;
}

static guint layout_jobs(Layout *layout) {
    guint jobs = 0;
    for (guint i = 0; i < layout->panes->len; i++) jobs += has_foreground_job(g_ptr_array_index(layout->panes, i));
    return jobs;
}

typedef struct {
    GWeakRef window;
    uint64_t serial; /* The pane to close, or 0. */
    AdwTabPage *page; /* The page whose close is pending, or NULL. */
} CloseRequest;

static void close_pane(Window *window, Tab *pane);
static void close_confirmed(GObject *object, GAsyncResult *result, gpointer data) {
    CloseRequest *request = data;
    gboolean confirmed = !g_strcmp0(adw_alert_dialog_choose_finish(ADW_ALERT_DIALOG(object), result), "close");
    GtkWindow *gtk_window = g_weak_ref_get(&request->window);
    Window *window = gtk_window ? g_object_get_data(G_OBJECT(gtk_window), "window") : NULL;
    if (window && request->page) {
        if (confirmed) {
            Layout *layout = page_layout(request->page);
            for (guint i = 0; i < layout->panes->len; i++) stop_session(g_ptr_array_index(layout->panes, i));
        }
        adw_tab_view_close_page_finish(window->tabs, request->page, confirmed);
    } else if (window && confirmed && request->serial) {
        /* Focus may have moved, or the pane closed, while the dialog was open. */
        Tab *pane = NULL;
        for (int i = 0; !pane && i < adw_tab_view_get_n_pages(window->tabs); i++) {
            Layout *layout = page_layout(adw_tab_view_get_nth_page(window->tabs, i));
            for (guint j = 0; !pane && j < layout->panes->len; j++) {
                Tab *candidate = g_ptr_array_index(layout->panes, j);
                if (candidate->serial == request->serial) pane = candidate;
            }
        }
        if (pane) close_pane(window, pane);
    } else if (window && confirmed) {
        window->close_confirmed = TRUE;
        gtk_window_close(window->window);
    }
    if (request->page) g_object_unref(request->page);
    g_clear_object(&gtk_window);
    g_weak_ref_clear(&request->window);
    g_free(request);
}

static void confirm_close(Window *window, guint jobs, uint64_t serial, AdwTabPage *page) {
    CloseRequest *request = g_new0(CloseRequest, 1);
    g_weak_ref_init(&request->window, window->window);
    request->serial = serial;
    request->page = page ? g_object_ref(page) : NULL;
    char *body = jobs == 1 ?
        g_strdup("A foreground job is still running. Closing the terminal will terminate it.") :
        g_strdup_printf("%u foreground jobs are still running. Closing these terminals will terminate them.", jobs);
    AdwDialog *dialog = adw_alert_dialog_new(serial || page ? "Close Terminal?" : "Close Window?", body);
    adw_alert_dialog_add_responses(ADW_ALERT_DIALOG(dialog), "cancel", "Cancel", "close", "Close", NULL);
    adw_alert_dialog_set_response_appearance(ADW_ALERT_DIALOG(dialog), "close", ADW_RESPONSE_DESTRUCTIVE);
    adw_alert_dialog_set_default_response(ADW_ALERT_DIALOG(dialog), "cancel");
    adw_alert_dialog_set_close_response(ADW_ALERT_DIALOG(dialog), "cancel");
    adw_alert_dialog_choose(ADW_ALERT_DIALOG(dialog), GTK_WIDGET(window->window), NULL, close_confirmed, request);
    g_free(body);
}

static void close_pane_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    Tab *pane = selected_pane(data);
    if (!pane) return;
    /* The last pane closes its tab, which asks through close-page. */
    if (pane->owner->panes->len == 1) { close_tab_action(action, parameter, data); return; }
    if (has_foreground_job(pane)) confirm_close(data, 1, pane->serial, NULL);
    else close_pane(data, pane);
}

static void close_pane(Window *window, Tab *pane) {
    Layout *layout = pane->owner;
    if (layout->panes->len == 1) {
        adw_tab_view_close_page(window->tabs, pane->page);
        return;
    }
    zgtk_layout_close(layout->tree, pane->id);
    stop_session(pane);
    /* Remove from the tree before releasing the widget-owned session. */
    g_ptr_array_remove(layout->panes, pane);
    rebuild_layout(layout);
    show_tab_status(layout, pane->page);
    g_object_unref(pane->content);
}
static void copy_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Tab *tab = selected_pane(data);
    if (tab) copy_selection(tab);
}
static void paste_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Tab *tab = selected_pane(data);
    if (tab) paste(tab);
}
static void find_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Window *window = data;
    Tab *tab = selected_pane(window);
    if (!tab) return;
    gtk_search_bar_set_search_mode(tab->search_bar, TRUE);
    gtk_widget_grab_focus(tab->search_entry);
    gtk_editable_select_region(GTK_EDITABLE(tab->search_entry), 0, -1);
}
static void switched(AdwTabView *view, GParamSpec *property, gpointer data) {
    (void)property;
    Window *window = data;
    AdwTabPage *page = adw_tab_view_get_selected_page(view);
    if (page) {
        adw_tab_page_set_needs_attention(page, FALSE);
        focus_layout(page_layout(page));
        sync_progress(G_APPLICATION(gtk_window_get_application(window->window)));
        gtk_window_set_title(window->window, adw_tab_page_get_title(page));
    }
}

/* The terminal context menu offers everything the header does, so a lone tab
 * under the window manager's title bar does not need it. */
static void update_header(Window *window) {
    if (window->header)
        gtk_widget_set_visible(window->header, adw_tab_view_get_n_pages(window->tabs) > 1);
}

static void page_attached(AdwTabView *view, AdwTabPage *page, int position, gpointer data) {
    (void)view; (void)position;
    update_header(data);
    Layout *layout = page_layout(page);
    for (guint i = 0; i < layout->panes->len; i++) {
        Tab *tab = g_ptr_array_index(layout->panes, i);
        tab->window = data;
        tab->page = page;
    }
    show_tab_status(layout, page);
}

static void page_detached(AdwTabView *view, AdwTabPage *page, int position, gpointer data) {
    (void)page; (void)position;
    Window *window = data;
    /* Transfers retain the child and its live PTY. */
    if (window->closing) return;
    update_header(window);
    if (!adw_tab_view_get_n_pages(view)) gtk_window_close(window->window);
    else switched(view, NULL, window);
}

static gboolean close_page(AdwTabView *view, AdwTabPage *page, gpointer data) {
    (void)view;
    Window *window = data;
    Layout *layout = page_layout(page);
    guint jobs = window->closing ? 0 : layout_jobs(layout);
    if (jobs) {
        confirm_close(window, jobs, 0, page);
        return GDK_EVENT_STOP;
    }
    /* Stop callbacks now: Adwaita can retain a closing page for animation. */
    for (guint i = 0; i < layout->panes->len; i++) stop_session(g_ptr_array_index(layout->panes, i));
    return FALSE;
}

static gboolean close_window(GtkWindow *widget, gpointer data) {
    (void)widget;
    Window *window = data;
    guint jobs = 0;
    for (int i = 0; !window->close_confirmed && i < adw_tab_view_get_n_pages(window->tabs); i++)
        jobs += layout_jobs(page_layout(adw_tab_view_get_nth_page(window->tabs, i)));
    if (jobs) {
        confirm_close(window, jobs, 0, NULL);
        return TRUE;
    }
    window->closing = TRUE;
    for (int i = 0; i < adw_tab_view_get_n_pages(window->tabs); i++) {
        AdwTabPage *page = adw_tab_view_get_nth_page(window->tabs, i);
        Layout *layout = page_layout(page);
        for (guint j = 0; j < layout->panes->len; j++) stop_session(g_ptr_array_index(layout->panes, j));
    }
    return FALSE;
}

static AdwTabView *create_window(AdwTabView *view, gpointer data) {
    (void)view;
    Window *source = data;
    Window *destination = new_window(gtk_window_get_application(source->window));
    gtk_window_present(destination->window);
    return destination->tabs;
}

static void move_tab_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Window *source = data;
    AdwTabPage *page = adw_tab_view_get_selected_page(source->tabs);
    if (!page) return;
    Window *destination = new_window(gtk_window_get_application(source->window));
    adw_tab_view_transfer_page(source->tabs, page, destination->tabs, 0);
    gtk_window_present(destination->window);
}

static gboolean spawn_shell(Tab *tab, const Profile *profile, GError **error) {
    int slave;
    struct winsize size = { .ws_row = (unsigned short)tab->rows, .ws_col = (unsigned short)tab->columns };
    if (openpty(&tab->master, &slave, NULL, NULL, &size) < 0) goto fail;
    fcntl(tab->master, F_SETFD, FD_CLOEXEC);
    fcntl(slave, F_SETFD, FD_CLOEXEC);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    for (int fd = 0; fd < 3; fd++) posix_spawn_file_actions_adddup2(&actions, slave, fd);
    posix_spawnattr_t attributes;
    posix_spawnattr_init(&attributes);
    sigset_t signals;
    sigfillset(&signals);
    posix_spawnattr_setsigdefault(&attributes, &signals);
    sigemptyset(&signals);
    posix_spawnattr_setsigmask(&attributes, &signals);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
    /* Re-exec before setting up the child: no GTK or GLib code after fork. */
    char *argv[] = { (char *)"zigonaut", (char *)"--pty-child", (char *)profile->shell,
                     (char *)profile->directory, (char *)profile->command, NULL };
    char **env = g_get_environ();
    env = g_environ_setenv(env, "TERM", "xterm-256color", TRUE);
    env = g_environ_setenv(env, "COLORTERM", "truecolor", TRUE);
    int result = posix_spawn(&tab->child, "/proc/self/exe", &actions, &attributes, argv, env);
    g_strfreev(env);
    posix_spawnattr_destroy(&attributes);
    posix_spawn_file_actions_destroy(&actions);
    close(slave);
    if (result) { close(tab->master); tab->master = -1; errno = result; goto fail; }
    fcntl(tab->master, F_SETFL, O_NONBLOCK);
    tab->read_source = g_unix_fd_add(tab->master, G_IO_IN | G_IO_HUP | G_IO_ERR, read_output, tab);
    tab->child_source = g_child_watch_add(tab->child, child_exited, tab);
    return TRUE;
fail:
    g_set_error(error, G_FILE_ERROR, g_file_error_from_errno(errno), "Unable to start shell: %s", g_strerror(errno));
    return FALSE;
}

/* Dragging a pane's handle onto another pane of the same tab re-splits it
 * beside that pane's nearest edge, as on macOS. Terminals keep running. */
static void show_handle(Tab *tab, gboolean hovered) {
    gtk_widget_set_visible(tab->handle, (hovered || dragging_pane == tab) && tab->owner->panes->len > 1 &&
                                        !zgtk_layout_zoomed(tab->owner->tree));
}

static void handle_enter(GtkEventControllerMotion *motion, double x, double y, gpointer data) {
    (void)motion; (void)x; (void)y;
    show_handle(data, TRUE);
}

static void handle_leave(GtkEventControllerMotion *motion, gpointer data) {
    (void)motion;
    show_handle(data, FALSE);
}

static void set_drop_edge(Tab *tab, int edge) {
    if (tab->drop_edge == edge) return;
    tab->drop_edge = edge;
    gtk_widget_queue_draw(tab->area);
}

/* The drag stays inside the window, so track it with a gesture rather than
 * Wayland drag-and-drop, which some compositors (such as waystep) never start. */
static void pane_drag_begin(GtkGestureDrag *gesture, double x, double y, gpointer data) {
    (void)x; (void)y;
    Tab *tab = data;
    if (tab->owner->panes->len < 2) {
        gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_DENIED);
        return;
    }
    gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED);
    dragging_pane = tab;
    gtk_widget_set_cursor_from_name(tab->handle, "grabbing");
}

/* Shade the target pane under the pointer; returns it, or NULL. */
static Tab *pane_drag_target(GtkGestureDrag *gesture, Tab *source, double dx, double dy) {
    double x, y;
    gtk_gesture_drag_get_start_point(gesture, &x, &y);
    graphene_point_t point = GRAPHENE_POINT_INIT((float)(x + dx), (float)(y + dy)), local;
    Tab *target = NULL;
    for (guint i = 0; i < source->owner->panes->len; i++) {
        Tab *pane = g_ptr_array_index(source->owner->panes, i);
        int edge = -1;
        if (pane != source && gtk_widget_get_mapped(pane->area) &&
            gtk_widget_compute_point(source->handle, pane->area, &point, &local))
            edge = zgtk_layout_drop_edge(local.x, local.y, gtk_widget_get_width(pane->area),
                                         gtk_widget_get_height(pane->area));
        set_drop_edge(pane, edge);
        if (edge >= 0) target = pane;
    }
    return target;
}

static void pane_drag_update(GtkGestureDrag *gesture, double dx, double dy, gpointer data) {
    if (dragging_pane == data) pane_drag_target(gesture, data, dx, dy);
}

static void pane_drag_stop(Tab *tab) {
    dragging_pane = NULL;
    for (guint i = 0; i < tab->owner->panes->len; i++) set_drop_edge(g_ptr_array_index(tab->owner->panes, i), -1);
    gtk_widget_set_cursor_from_name(tab->handle, "grab");
    show_handle(tab, FALSE);
}

/* Rebuild after the drop finishes, rather than reparenting the drop widget
 * inside its own signal. The tab may have closed in between. */
static gboolean rebuild_later(gpointer data) {
    GtkWidget *content = data;
    Layout *layout = g_object_get_data(G_OBJECT(content), "layout");
    if (gtk_widget_get_parent(content)) rebuild_layout(layout);
    g_object_unref(content);
    return G_SOURCE_REMOVE;
}

static void pane_drag_end(GtkGestureDrag *gesture, double dx, double dy, gpointer data) {
    Tab *tab = data;
    if (dragging_pane != tab) return;
    Tab *target = pane_drag_target(gesture, tab, dx, dy);
    int edge = target ? target->drop_edge : -1;
    pane_drag_stop(tab);
    if (target && zgtk_layout_move(tab->owner->tree, tab->id, target->id, (uint8_t)edge))
        g_idle_add(rebuild_later, g_object_ref(tab->owner->content));
}

static void pane_drag_cancel(GtkGesture *gesture, GdkEventSequence *sequence, gpointer data) {
    (void)gesture; (void)sequence;
    if (dragging_pane == data) pane_drag_stop(data);
}

/* Spread pane tints around the colour wheel, away from those already in use. */
static uint16_t tint_seed(GtkApplication *app, Layout *owner) {
    GArray *used = g_array_new(FALSE, FALSE, sizeof(uint16_t));
    for (guint j = 0; j < owner->panes->len; j++)
        g_array_append_val(used, ((Tab *)g_ptr_array_index(owner->panes, j))->tint);
    for (GList *it = gtk_application_get_windows(app); it; it = it->next) {
        Window *window = g_object_get_data(G_OBJECT(it->data), "window");
        for (int i = 0; window && i < adw_tab_view_get_n_pages(window->tabs); i++) {
            Layout *layout = page_layout(adw_tab_view_get_nth_page(window->tabs, i));
            for (guint j = 0; layout && layout != owner && j < layout->panes->len; j++)
                g_array_append_val(used, ((Tab *)g_ptr_array_index(layout->panes, j))->tint);
        }
    }
    uint16_t seed = zgtk_background_seed((const uint16_t *)used->data, used->len,
                                         ((uint64_t)g_random_int() << 32) | g_random_int());
    g_array_unref(used);
    return seed;
}

static Tab *new_pane(Window *window, Layout *owner, uint64_t id, AdwTabPage *page, const char *directory) {
    static uint64_t next_serial = 1;
    Tab *tab = g_new0(Tab, 1);
    tab->serial = next_serial++;
    tab->owner = owner;
    tab->id = id;
    tab->page = page;
    tab->window = window;
    tab->application = G_APPLICATION(gtk_window_get_application(window->window));
    tab->master = -1;
    tab->tint = tint_seed(gtk_window_get_application(window->window), owner);
    tab->columns = settings.columns; tab->rows = settings.rows;
    tab->area = gtk_drawing_area_new();
    g_object_set(tab->area, "accessible-role", GTK_ACCESSIBLE_ROLE_TERMINAL, NULL);
    tab->content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    g_object_ref_sink(tab->content); /* Retained even when hidden by pane zoom. */
    g_ptr_array_add(owner->panes, tab);
    g_object_set_data(G_OBJECT(tab->content), "terminal", tab);
    tab->search_bar = GTK_SEARCH_BAR(gtk_search_bar_new());
    gtk_search_bar_set_show_close_button(tab->search_bar, TRUE);
    GtkWidget *search_box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6);
    tab->search_entry = gtk_search_entry_new();
    gtk_editable_set_width_chars(GTK_EDITABLE(tab->search_entry), 8);
    gtk_widget_set_hexpand(tab->search_entry, TRUE);
    gtk_widget_set_tooltip_text(tab->search_entry, "Search scrollback (smart case; maximum 256 UTF-8 bytes)");
    gtk_accessible_update_property(GTK_ACCESSIBLE(tab->search_entry), GTK_ACCESSIBLE_PROPERTY_LABEL, "Search scrollback", -1);
    tab->search_count = gtk_label_new("");
    gtk_widget_add_css_class(tab->search_count, "dim-label");
    gtk_accessible_update_property(GTK_ACCESSIBLE(tab->search_count), GTK_ACCESSIBLE_PROPERTY_LABEL, "Search results", -1);
    tab->search_previous = gtk_button_new_from_icon_name("go-up-symbolic");
    tab->search_next = gtk_button_new_from_icon_name("go-down-symbolic");
    gtk_widget_set_tooltip_text(tab->search_previous, "Previous match (Shift+Enter)");
    gtk_widget_set_tooltip_text(tab->search_next, "Next match (Enter)");
    gtk_widget_set_sensitive(tab->search_previous, FALSE);
    gtk_widget_set_sensitive(tab->search_next, FALSE);
    gtk_box_append(GTK_BOX(search_box), tab->search_entry);
    gtk_box_append(GTK_BOX(search_box), tab->search_count);
    gtk_box_append(GTK_BOX(search_box), tab->search_previous);
    gtk_box_append(GTK_BOX(search_box), tab->search_next);
    gtk_search_bar_set_child(tab->search_bar, search_box);
    gtk_search_bar_connect_entry(tab->search_bar, GTK_EDITABLE(tab->search_entry));
    g_signal_connect(tab->search_bar, "notify::search-mode-enabled", G_CALLBACK(search_mode_changed), tab);
    g_signal_connect(tab->search_entry, "search-changed", G_CALLBACK(search_changed), tab);
    g_signal_connect(tab->search_entry, "activate", G_CALLBACK(search_next), tab);
    g_signal_connect(tab->search_entry, "next-match", G_CALLBACK(search_next), tab);
    g_signal_connect(tab->search_entry, "previous-match", G_CALLBACK(search_previous), tab);
    g_signal_connect(tab->search_entry, "stop-search", G_CALLBACK(search_stop), tab);
    g_signal_connect(tab->search_previous, "clicked", G_CALLBACK(search_previous), tab);
    g_signal_connect(tab->search_next, "clicked", G_CALLBACK(search_next), tab);
    GtkEventController *search_keys = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(search_keys, GTK_PHASE_CAPTURE);
    g_signal_connect(search_keys, "key-pressed", G_CALLBACK(search_key), tab);
    gtk_widget_add_controller(tab->search_entry, search_keys);
    gtk_box_append(GTK_BOX(tab->content), GTK_WIDGET(tab->search_bar));
    GtkWidget *overlay = gtk_overlay_new();
    gtk_overlay_set_child(GTK_OVERLAY(overlay), tab->area);
    gtk_widget_set_vexpand(overlay, TRUE);
    tab->drop_edge = -1;
    /* Adwaita and Breeze name the grip differently; fall back to an ellipsis. */
    const char *grips[] = { "list-drag-handle-symbolic", "drag-handle-symbolic", "view-more-horizontal-symbolic", NULL };
    GIcon *grip = g_themed_icon_new_from_names((char **)grips, -1);
    tab->handle = gtk_image_new_from_gicon(grip);
    g_object_unref(grip);
    gtk_widget_add_css_class(tab->handle, "osd");
    gtk_widget_add_css_class(tab->handle, "pane-handle");
    gtk_widget_set_halign(tab->handle, GTK_ALIGN_CENTER);
    gtk_widget_set_valign(tab->handle, GTK_ALIGN_START);
    gtk_widget_set_cursor_from_name(tab->handle, "grab");
    gtk_widget_set_tooltip_text(tab->handle, "Drag to move this pane");
    gtk_widget_set_visible(tab->handle, FALSE);
    gtk_overlay_add_overlay(GTK_OVERLAY(overlay), tab->handle);
    gtk_box_append(GTK_BOX(tab->content), overlay);
    GtkEventController *hover = gtk_event_controller_motion_new();
    g_signal_connect(hover, "enter", G_CALLBACK(handle_enter), tab);
    g_signal_connect(hover, "leave", G_CALLBACK(handle_leave), tab);
    gtk_widget_add_controller(overlay, hover);
    GtkGesture *pane_drag = gtk_gesture_drag_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(pane_drag), GDK_BUTTON_PRIMARY);
    g_signal_connect(pane_drag, "drag-begin", G_CALLBACK(pane_drag_begin), tab);
    g_signal_connect(pane_drag, "drag-update", G_CALLBACK(pane_drag_update), tab);
    g_signal_connect(pane_drag, "drag-end", G_CALLBACK(pane_drag_end), tab);
    g_signal_connect(pane_drag, "cancel", G_CALLBACK(pane_drag_cancel), tab);
    gtk_widget_add_controller(tab->handle, GTK_EVENT_CONTROLLER(pane_drag));
    tab->pending = g_byte_array_new();
    tab->clipboard_read = g_cancellable_new();
    tab->im = gtk_im_multicontext_new();
    gtk_im_context_set_client_widget(tab->im, tab->area);
    g_signal_connect(tab->im, "commit", G_CALLBACK(commit), tab);
    tab->layout = gtk_widget_create_pango_layout(tab->area, NULL);
    pango_layout_set_single_paragraph_mode(tab->layout, TRUE);
    tab->text_layouts = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_object_unref);
    tab->edges[0] = g_array_new(FALSE, FALSE, sizeof(Edge));
    tab->edges[1] = g_array_new(FALSE, FALSE, sizeof(Edge));
    tab->font = pango_font_description_new();
    tab->core = zgtk_create(tab);
    if (!tab->core) g_error("Unable to initialize terminal engine");
    apply_tab_settings(tab);
    g_object_set_data_full(G_OBJECT(tab->area), "terminal", tab, destroy_tab);
    gtk_widget_set_focusable(tab->area, TRUE);
    gtk_widget_set_size_request(tab->area, 80, 48);
    gtk_widget_set_hexpand(tab->area, TRUE);
    gtk_widget_set_vexpand(tab->area, TRUE);
    gtk_widget_set_cursor_from_name(tab->area, "text");
    gtk_widget_set_tooltip_text(tab->area, NULL);
    gtk_accessible_update_property(GTK_ACCESSIBLE(tab->area), GTK_ACCESSIBLE_PROPERTY_LABEL, "Terminal", -1);
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(tab->area), draw, tab, NULL);
    g_signal_connect(tab->area, "resize", G_CALLBACK(resize), tab);
    GtkEventController *keys = gtk_event_controller_key_new();
    g_signal_connect(keys, "key-pressed", G_CALLBACK(key_pressed), tab);
    g_signal_connect(keys, "key-released", G_CALLBACK(key_released), tab);
    gtk_widget_add_controller(tab->area, keys);
    GtkEventController *focus = gtk_event_controller_focus_new();
    g_signal_connect(focus, "enter", G_CALLBACK(focus_enter), tab);
    g_signal_connect(focus, "leave", G_CALLBACK(focus_leave), tab);
    gtk_widget_add_controller(tab->area, focus);
    GtkEventController *pane_focus = gtk_event_controller_focus_new();
    g_signal_connect(pane_focus, "enter", G_CALLBACK(pane_enter), tab);
    gtk_widget_add_controller(tab->content, pane_focus);
    GtkEventController *buttons = gtk_event_controller_legacy_new();
    g_signal_connect(buttons, "event", G_CALLBACK(pointer_button), tab);
    gtk_widget_add_controller(tab->area, buttons);
    GtkEventController *motion = gtk_event_controller_motion_new();
    g_signal_connect(motion, "enter", G_CALLBACK(pointer_motion), tab);
    g_signal_connect(motion, "motion", G_CALLBACK(pointer_motion), tab);
    g_signal_connect(motion, "leave", G_CALLBACK(pointer_leave), tab);
    gtk_widget_add_controller(tab->area, motion);
    g_signal_connect(tab->area, "unmap", G_CALLBACK(cancel_pointer), tab);
    GtkDropTarget *drop = gtk_drop_target_new(GDK_TYPE_FILE_LIST, GDK_ACTION_COPY);
    g_signal_connect(drop, "drop", G_CALLBACK(files_dropped), tab);
    gtk_widget_add_controller(tab->area, GTK_EVENT_CONTROLLER(drop));
    GtkEventController *wheel = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES);
    g_signal_connect(wheel, "scroll", G_CALLBACK(scroll), tab);
    gtk_widget_add_controller(tab->area, wheel);
    GError *error = NULL;
    Profile profile = owner->profile;
    if (directory) g_strlcpy(profile.directory, directory, sizeof profile.directory);
    if (spawn_shell(tab, &profile, &error)) {
        /* A silent command takes the foreground before printing anything. */
        tab->title_source = g_timeout_add(250, refresh_process_later, tab);
    } else {
        tab->status_title = "Shell failed";
        show_title(tab);
        zgtk_feed(tab->core, error->message, strlen(error->message));
        adw_toast_overlay_add_toast(window->toasts, adw_toast_new(error->message));
        g_error_free(error);
    }
    return tab;
}

static void focus_layout(Layout *layout) {
    Tab *pane = pane_by_id(layout, zgtk_layout_focused(layout->tree));
    if (!pane) return;
    gtk_widget_grab_focus(gtk_search_bar_get_search_mode(pane->search_bar) ? pane->search_entry : pane->area);
    show_title(pane);
    for (guint i = 0; i < layout->panes->len; i++)
        gtk_widget_queue_draw(((Tab *)g_ptr_array_index(layout->panes, i))->area);
}

typedef struct {
    Layout *layout;
    uint64_t id;
    uint16_t ratio;
    int extent;
    gboolean vertical, applying;
} Divider;

static int divider_extent(GtkPaned *paned, Divider *divider) {
    return divider->vertical ? gtk_widget_get_height(GTK_WIDGET(paned)) : gtk_widget_get_width(GTK_WIDGET(paned));
}

static void divider_size(GObject *object, GParamSpec *property, gpointer data) {
    (void)property;
    GtkPaned *paned = GTK_PANED(object);
    Divider *divider = data;
    int extent = divider_extent(paned, divider);
    if (extent <= 1 || extent == divider->extent) return;
    divider->extent = extent;
    divider->applying = TRUE;
    gtk_paned_set_position(paned, (int)((int64_t)extent * divider->ratio / 65535));
    divider->applying = FALSE;
}

static gboolean divider_initial(GtkWidget *widget, GdkFrameClock *clock, gpointer data) {
    (void)clock;
    divider_size(G_OBJECT(widget), NULL, data);
    return ((Divider *)data)->extent > 1 ? G_SOURCE_REMOVE : G_SOURCE_CONTINUE;
}

static void divider_position(GObject *object, GParamSpec *property, gpointer data) {
    (void)property;
    GtkPaned *paned = GTK_PANED(object);
    Divider *divider = data;
    int extent = divider_extent(paned, divider);
    if (divider->applying || extent <= 1 || extent != divider->extent) return;
    int position = gtk_paned_get_position(paned);
    /* Snap the terminal interior to its cell grid; GtkPaned keeps native
     * pointer, keyboard and accessibility handling for the divider. */
    Tab *focused = pane_by_id(divider->layout, zgtk_layout_focused(divider->layout->tree));
    int cell = divider->vertical ? focused->cell_height : focused->cell_width;
    int padding = 2 * (divider->vertical ? settings.padding_y : settings.padding_x);
    position = padding + ((MAX(0, position - padding) + cell / 2) / cell) * cell;
    position = CLAMP(position, MAX(1, extent / 10), MAX(1, extent * 9 / 10));
    divider->ratio = (uint16_t)CLAMP((int64_t)position * 65535 / extent, 1, 65534);
    zgtk_layout_ratio(divider->layout->tree, divider->id, divider->ratio);
    divider->applying = TRUE;
    gtk_paned_set_position(paned, position);
    divider->applying = FALSE;
}

static GtkWidget *layout_widget(Layout *layout, PaneNode *nodes, size_t *index) {
    PaneNode node = nodes[(*index)++];
    if (!node.split) return pane_by_id(layout, node.id)->content;
    GtkWidget *paned = gtk_paned_new(node.vertical ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL);
    gtk_paned_set_wide_handle(GTK_PANED(paned), TRUE);
    gtk_paned_set_resize_start_child(GTK_PANED(paned), TRUE);
    gtk_paned_set_resize_end_child(GTK_PANED(paned), TRUE);
    gtk_paned_set_shrink_start_child(GTK_PANED(paned), FALSE);
    gtk_paned_set_shrink_end_child(GTK_PANED(paned), FALSE);
    gtk_paned_set_start_child(GTK_PANED(paned), layout_widget(layout, nodes, index));
    gtk_paned_set_end_child(GTK_PANED(paned), layout_widget(layout, nodes, index));
    Divider *divider = g_new0(Divider, 1);
    *divider = (Divider){ .layout = layout, .id = node.id, .ratio = node.ratio,
        .vertical = node.vertical };
    g_object_set_data_full(G_OBJECT(paned), "divider", divider, g_free);
    g_signal_connect(paned, "notify::max-position", G_CALLBACK(divider_size), divider);
    g_signal_connect(paned, "notify::position", G_CALLBACK(divider_position), divider);
    gtk_widget_add_tick_callback(paned, divider_initial, divider, NULL);
    return paned;
}

static void detach_pane(GtkWidget *content) {
    GtkWidget *parent = gtk_widget_get_parent(content);
    if (GTK_IS_PANED(parent)) {
        if (gtk_paned_get_start_child(GTK_PANED(parent)) == content) gtk_paned_set_start_child(GTK_PANED(parent), NULL);
        else gtk_paned_set_end_child(GTK_PANED(parent), NULL);
    } else if (GTK_IS_BOX(parent)) gtk_box_remove(GTK_BOX(parent), content);
}

static void rebuild_layout(Layout *layout) {
    layout->rebuilding = TRUE;
    for (guint i = 0; i < layout->panes->len; i++)
        detach_pane(((Tab *)g_ptr_array_index(layout->panes, i))->content);
    GtkWidget *old = gtk_widget_get_first_child(layout->content);
    if (old) gtk_box_remove(GTK_BOX(layout->content), old);
    PaneNode nodes[127];
    size_t count = zgtk_layout_nodes(layout->tree, nodes, G_N_ELEMENTS(nodes)), index = 0;
    if (count) gtk_box_append(GTK_BOX(layout->content), layout_widget(layout, nodes, &index));
    layout->rebuilding = FALSE;
    focus_layout(layout);
}

static void destroy_layout(gpointer data) {
    Layout *layout = data;
    for (guint i = 0; i < layout->panes->len; i++)
        g_object_unref(((Tab *)g_ptr_array_index(layout->panes, i))->content);
    g_ptr_array_unref(layout->panes);
    zgtk_layout_destroy(layout->tree);
    g_free(layout);
}

static void new_tab(Window *window) {
    new_profile_tab(window, &settings.profiles[settings.default_profile], NULL);
}

/* A directory, when given, replaces the profile's for this tab's first pane. */
static void new_profile_tab(Window *window, const Profile *profile, const char *directory) {
    Layout *layout = g_new0(Layout, 1);
    layout->profile = *profile;
    layout->tree = zgtk_layout_create();
    if (!layout->tree) g_error("Unable to initialize pane layout");
    layout->panes = g_ptr_array_new();
    layout->content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    g_object_set_data_full(G_OBJECT(layout->content), "layout", layout, destroy_layout);
    new_pane(window, layout, 1, NULL, directory);
    AdwTabPage *page = adw_tab_view_append(window->tabs, layout->content);
    rebuild_layout(layout);
    adw_tab_view_set_selected_page(window->tabs, page);
}

/* As on Windows, splits and duplicated tabs start where the focused pane's
 * shell last reported with OSC 7. Only an existing local directory counts;
 * without one they use the tab's launch directory. */
static char *reported_directory(Tab *pane) {
    char uri[4096], *hostname = NULL;
    if (!zgtk_working_directory(pane->core, uri, sizeof uri)) return NULL;
    char *path = g_filename_from_uri(uri, &hostname, NULL);
    gboolean local = !hostname || !*hostname || !g_ascii_strcasecmp(hostname, "localhost") ||
                     !g_ascii_strcasecmp(hostname, g_get_host_name());
    if (path && (!local || strlen(path) >= sizeof pane->owner->profile.directory ||
                 !g_file_test(path, G_FILE_TEST_IS_DIR)))
        g_clear_pointer(&path, g_free);
    g_free(hostname);
    return path;
}

static void duplicate_tab_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    Tab *pane = selected_pane(data);
    if (!pane) return;
    char *directory = reported_directory(pane);
    new_profile_tab(data, &pane->owner->profile, directory);
    g_free(directory);
}

static void split_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)parameter;
    Tab *pane = selected_pane(data);
    if (!pane) return;
    Layout *layout = pane->owner;
    uint64_t id = zgtk_layout_split(layout->tree, strcmp(g_action_get_name(G_ACTION(action)), "split-down") == 0);
    if (!id) {
        adw_toast_overlay_add_toast(pane->window->toasts, adw_toast_new("Unable to split pane (maximum 64 panes per tab)"));
        return;
    }
    char *directory = reported_directory(pane);
    Tab *created = new_pane(data, layout, id, pane->page, directory);
    g_free(directory);
    set_font(created, pane->font_size);
    rebuild_layout(layout);
}

static void pane_action(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action;
    Tab *pane = selected_pane(data);
    if (!pane) return;
    Layout *layout = pane->owner;
    int operation = g_variant_get_int32(parameter);
    gboolean zoomed = zgtk_layout_zoomed(layout->tree);
    if (!zgtk_layout_action(layout->tree, operation)) return;
    if (operation >= PANE_RESIZE_LEFT || zoomed) rebuild_layout(layout);
    else focus_layout(layout);
}

/* Capture both halves of pane shortcuts at the window. Focus can change (or
 * a pane can disappear) between press and release, including in Kitty mode. */
static gboolean pane_shortcut(GtkEventControllerLegacy *controller, GdkEvent *event, gpointer data) {
    (void)controller;
    Window *window = data;
    GdkEventType type = gdk_event_get_event_type(event);
    if (type != GDK_KEY_PRESS && type != GDK_KEY_RELEASE) return FALSE;
    guint code = gdk_key_event_get_keycode(event);
    for (guint i = 0; i < G_N_ELEMENTS(window->pane_keys); i++) if (window->pane_keys[i] == code && code) {
        if (type == GDK_KEY_RELEASE) { window->pane_keys[i] = 0; return TRUE; }
        break;
    }
    if (type == GDK_KEY_RELEASE) return FALSE;
    guint key = gdk_keyval_to_lower(gdk_key_event_get_keyval(event));
    GdkModifierType state = gdk_event_get_modifier_state(event) & (GDK_CONTROL_MASK | GDK_SHIFT_MASK | GDK_ALT_MASK | GDK_SUPER_MASK);
    const char *action = NULL;
    int operation = -1;
    if (state == (GDK_CONTROL_MASK | GDK_SHIFT_MASK)) {
        if (key == GDK_KEY_o) action = "split-right";
        if (key == GDK_KEY_e) action = "split-down";
        if (key == GDK_KEY_w) action = "close-pane";
        if (key == GDK_KEY_n) action = "new-window";
        if (key == GDK_KEY_g) action = "copy-command";
        if (key == GDK_KEY_Return) operation = PANE_ZOOM;
    }
    if (state == (GDK_CONTROL_MASK | GDK_ALT_MASK) || state == (GDK_CONTROL_MASK | GDK_ALT_MASK | GDK_SHIFT_MASK)) {
        if (key == GDK_KEY_Left) operation = PANE_LEFT;
        if (key == GDK_KEY_Right) operation = PANE_RIGHT;
        if (key == GDK_KEY_Up) operation = PANE_UP;
        if (key == GDK_KEY_Down) operation = PANE_DOWN;
        if (operation >= 0 && (state & GDK_SHIFT_MASK)) operation += PANE_RESIZE_LEFT;
        if (!(state & GDK_SHIFT_MASK)) {
            if (key == GDK_KEY_Page_Up) operation = PANE_PREVIOUS;
            if (key == GDK_KEY_Page_Down) operation = PANE_NEXT;
            if (key == GDK_KEY_equal) operation = PANE_EQUALIZE;
        }
    }
    if (!action && operation < 0) return FALSE;
    for (guint i = 0; i < G_N_ELEMENTS(window->pane_keys); i++) {
        if (window->pane_keys[i] == code) break;
        if (!window->pane_keys[i]) { window->pane_keys[i] = code; break; }
    }
    g_action_group_activate_action(G_ACTION_GROUP(window->window), action ? action : "pane", action ? NULL : g_variant_new_int32(operation));
    return TRUE;
}

/* A notification's pane may have moved windows or closed since it was sent;
 * a closed pane leaves nothing to activate. */
static void activate_pane(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action;
    uint64_t serial = g_variant_get_uint64(parameter);
    for (GList *it = gtk_application_get_windows(GTK_APPLICATION(data)); it; it = it->next) {
        Window *window = g_object_get_data(G_OBJECT(it->data), "window");
        if (!window) continue;
        for (int i = 0; i < adw_tab_view_get_n_pages(window->tabs); i++) {
            AdwTabPage *page = adw_tab_view_get_nth_page(window->tabs, i);
            Layout *layout = page_layout(page);
            for (guint j = 0; j < layout->panes->len; j++) {
                Tab *tab = g_ptr_array_index(layout->panes, j);
                if (tab->serial != serial) continue;
                zgtk_layout_focus(layout->tree, tab->id);
                adw_tab_view_set_selected_page(window->tabs, page);
                rebuild_layout(layout); /* Shows the pane if another one was zoomed. */
                gtk_window_present(window->window);
                return;
            }
        }
    }
}

static void window_active(GtkWindow *gtk_window, GParamSpec *property, gpointer data) {
    (void)property;
    Window *window = data;
    AdwTabPage *page = adw_tab_view_get_selected_page(window->tabs);
    if (page && gtk_window_is_active(gtk_window)) adw_tab_page_set_needs_attention(page, FALSE);
    sync_progress(G_APPLICATION(gtk_window_get_application(gtk_window)));
}

static void about(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)action; (void)parameter;
    GtkWindow *parent = gtk_application_get_active_window(GTK_APPLICATION(data));
    const char *developers[] = { "Iain H", NULL };
    adw_show_about_dialog(GTK_WIDGET(parent),
        "application-name", "Zigonaut",
        "application-icon", "com.spiralpoint.zigonaut",
        "developer-name", "Iain H",
        "developers", developers,
        "version", ZIGONAUT_VERSION,
        "comments", "A native terminal built with Zig",
        "website", "https://github.com/iainh/zigonaut",
        "issue-url", "https://github.com/iainh/zigonaut/issues",
        "license-type", GTK_LICENSE_MIT_X11,
        NULL);
}

/* AdwTabBar has no window handle, so its empty strip cannot move the window.
 * Children such as buttons claim their own presses; a press on a tab is left
 * to the tab bar, which reorders or detaches the tab. */
static gboolean header_press_on_tab(GtkGesture *gesture, double x, double y) {
    GtkWidget *header = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(gesture));
    GtkWidget *target = gtk_widget_pick(header, x, y, GTK_PICK_DEFAULT);
    GType tab = g_type_from_name("AdwTab");
    return target && tab && gtk_widget_get_ancestor(target, tab);
}

static void header_drag_begin(GtkGestureDrag *gesture, double x, double y, gpointer data) {
    (void)data;
    if (header_press_on_tab(GTK_GESTURE(gesture), x, y))
        gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_DENIED);
}

static void header_drag_update(GtkGestureDrag *gesture, double dx, double dy, gpointer data) {
    (void)data;
    GtkWidget *header = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(gesture));
    if (!gtk_drag_check_threshold(header, 0, 0, (int)dx, (int)dy)) return;
    gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED);
    double x, y, surface_x, surface_y;
    gtk_gesture_drag_get_start_point(gesture, &x, &y);
    GtkNative *native = gtk_widget_get_native(header);
    graphene_point_t point;
    if (!gtk_widget_compute_point(header, GTK_WIDGET(native), &GRAPHENE_POINT_INIT(x, y), &point)) return;
    gtk_native_get_surface_transform(native, &surface_x, &surface_y);
    gdk_toplevel_begin_move(GDK_TOPLEVEL(gtk_native_get_surface(native)),
        gtk_gesture_get_device(GTK_GESTURE(gesture)),
        gtk_gesture_single_get_current_button(GTK_GESTURE_SINGLE(gesture)),
        point.x + surface_x, point.y + surface_y,
        gtk_event_controller_get_current_event_time(GTK_EVENT_CONTROLLER(gesture)));
    gtk_event_controller_reset(GTK_EVENT_CONTROLLER(gesture));
}

static void header_pressed(GtkGestureClick *gesture, int n_press, double x, double y, gpointer data) {
    (void)data;
    if (n_press != 2 || header_press_on_tab(GTK_GESTURE(gesture), x, y)) return;
    gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED);
    gtk_widget_activate_action(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(gesture)),
        "window.toggle-maximized", NULL);
}

static void update_translucency(Window *window) {
    if (settings.opacity < 100 || settings.opacity_cells) gtk_widget_add_css_class(GTK_WIDGET(window->window), "translucent");
    else gtk_widget_remove_css_class(GTK_WIDGET(window->window), "translucent");
}

static Window *new_window(GtkApplication *app) {
    Window *window = g_new0(Window, 1);
    /* AdwApplicationWindow always draws its own frame. A plain GTK window lets
     * GTK ask the compositor or window manager for its decorations instead. */
    const gboolean system_decorations = settings.system_decorations;
    window->window = GTK_WINDOW(system_decorations ? gtk_application_window_new(app) :
                                                     adw_application_window_new(app));
    g_object_set_data_full(G_OBJECT(window->window), "window", window, g_free);
    update_translucency(window);
    gtk_window_set_title(window->window, "Zigonaut");
    PangoLayout *measure = gtk_widget_create_pango_layout(GTK_WIDGET(window->window), "M");
    PangoFontDescription *font = pango_font_description_new();
    pango_font_description_set_family(font, settings.font);
    pango_font_description_set_size(font, settings.font_size * PANGO_SCALE);
    pango_layout_set_font_description(measure, font);
    int width, height;
    pango_layout_get_pixel_size(measure, &width, &height);
    pango_font_description_free(font);
    g_object_unref(measure);
    const GActionEntry actions[] = {
        { .name = "new-tab", .activate = new_tab_action },
        { .name = "new-window", .activate = new_window_action },
        { .name = "copy-command", .activate = copy_command_action },
        { .name = "profile-tab", .activate = profile_tab_action, .parameter_type = "i" },
        { .name = "settings", .activate = settings_action },
        { .name = "close-tab", .activate = close_tab_action },
        { .name = "close-pane", .activate = close_pane_action },
        { .name = "split-right", .activate = split_action },
        { .name = "split-down", .activate = split_action },
        { .name = "pane", .activate = pane_action, .parameter_type = "i" },
        { .name = "move-tab", .activate = move_tab_action },
        { .name = "find", .activate = find_action },
        { .name = "copy", .activate = copy_action },
        { .name = "duplicate-tab", .activate = duplicate_tab_action },
        { .name = "paste", .activate = paste_action },
        { .name = "select-tab", .parameter_type = "i", .state = "0", .change_state = select_tab_action },
    };
    g_action_map_add_action_entries(G_ACTION_MAP(window->window), actions, G_N_ELEMENTS(actions), window);
    window->tabs = ADW_TAB_VIEW(adw_tab_view_new());
    adw_tab_view_set_shortcuts(window->tabs,
        ADW_TAB_VIEW_SHORTCUT_CONTROL_PAGE_UP | ADW_TAB_VIEW_SHORTCUT_CONTROL_PAGE_DOWN |
        ADW_TAB_VIEW_SHORTCUT_CONTROL_SHIFT_PAGE_UP | ADW_TAB_VIEW_SHORTCUT_CONTROL_SHIFT_PAGE_DOWN |
        ADW_TAB_VIEW_SHORTCUT_CONTROL_TAB | ADW_TAB_VIEW_SHORTCUT_CONTROL_SHIFT_TAB);
    g_signal_connect(window->tabs, "notify::selected-page", G_CALLBACK(switched), window);
    g_signal_connect(window->tabs, "page-attached", G_CALLBACK(page_attached), window);
    g_signal_connect(window->tabs, "page-detached", G_CALLBACK(page_detached), window);
    g_signal_connect(window->tabs, "close-page", G_CALLBACK(close_page), window);
    g_signal_connect(window->tabs, "create-window", G_CALLBACK(create_window), window);
    g_signal_connect(window->window, "close-request", G_CALLBACK(close_window), window);
    g_signal_connect(window->window, "notify::is-active", G_CALLBACK(window_active), window);
    GtkEventController *pane_keys = gtk_event_controller_legacy_new();
    gtk_event_controller_set_propagation_phase(pane_keys, GTK_PHASE_CAPTURE);
    g_signal_connect(pane_keys, "event", G_CALLBACK(pane_shortcut), window);
    gtk_widget_add_controller(GTK_WIDGET(window->window), pane_keys);
    /* Not a GtkWindowHandle: when the tab reorder gesture is denied to begin
     * DND, a handle would also start a window move. The header's own drag
     * gesture skips tabs instead. */
    GtkWidget *header = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6);
    gtk_widget_add_css_class(header, "toolbar");
    gtk_widget_add_css_class(header, "terminal-header");
    if (!system_decorations) {
        /* The header is the title bar only when the window draws its own. */
        gtk_widget_add_css_class(header, "titlebar");
        GtkGesture *header_drag = gtk_gesture_drag_new();
        gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(header_drag), GDK_BUTTON_PRIMARY);
        g_signal_connect(header_drag, "drag-begin", G_CALLBACK(header_drag_begin), NULL);
        g_signal_connect(header_drag, "drag-update", G_CALLBACK(header_drag_update), NULL);
        gtk_widget_add_controller(header, GTK_EVENT_CONTROLLER(header_drag));
        GtkGesture *header_click = gtk_gesture_click_new();
        gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(header_click), GDK_BUTTON_PRIMARY);
        g_signal_connect(header_click, "pressed", G_CALLBACK(header_pressed), NULL);
        gtk_widget_add_controller(header, GTK_EVENT_CONTROLLER(header_click));
        gtk_box_append(GTK_BOX(header), gtk_window_controls_new(GTK_PACK_START));
    }
    GtkWidget *bar = GTK_WIDGET(adw_tab_bar_new());
    adw_tab_bar_set_view(ADW_TAB_BAR(bar), window->tabs);
    adw_tab_bar_set_autohide(ADW_TAB_BAR(bar), FALSE);
    adw_tab_bar_set_expand_tabs(ADW_TAB_BAR(bar), FALSE);
    gtk_widget_add_css_class(bar, "inline");
    gtk_widget_set_hexpand(bar, TRUE);
    GtkWidget *add = gtk_button_new_from_icon_name("tab-new-symbolic");
    gtk_widget_set_tooltip_text(add, "New tab (Ctrl+Shift+T)");
    gtk_actionable_set_action_name(GTK_ACTIONABLE(add), "win.new-tab");
    gtk_box_append(GTK_BOX(header), add);
    gtk_box_append(GTK_BOX(header), bar);
    GtkWidget *split = gtk_button_new_from_icon_name("view-dual-symbolic");
    gtk_widget_set_tooltip_text(split, "Split right (Ctrl+Shift+O)");
    gtk_actionable_set_action_name(GTK_ACTIONABLE(split), "win.split-right");
    gtk_box_append(GTK_BOX(header), split);
    GMenu *menu = g_menu_new();
    g_menu_append(menu, "New Tab", "win.new-tab");
    g_menu_append(menu, "Duplicate Tab", "win.duplicate-tab");
    g_menu_append(menu, "Move Tab to New Window", "win.move-tab");
    g_menu_append(menu, "Find", "win.find");
    window->profile_menu = g_menu_new();
    update_profile_menu(window);
    g_menu_append_submenu(menu, "New Tab with Profile", G_MENU_MODEL(window->profile_menu));
    g_object_unref(window->profile_menu); /* Retained by the parent menu. */
    g_menu_append(menu, "Settings", "win.settings");
    GMenu *panes = g_menu_new();
    g_menu_append(panes, "Split Right", "win.split-right");
    g_menu_append(panes, "Split Down", "win.split-down");
    g_menu_append(panes, "Focus Previous Pane", "win.pane(4)");
    g_menu_append(panes, "Focus Next Pane", "win.pane(5)");
    g_menu_append(panes, "Equalize Panes", "win.pane(10)");
    g_menu_append(panes, "Zoom / Restore Pane", "win.pane(11)");
    g_menu_append(panes, "Close Pane", "win.close-pane");
    g_menu_append(panes, "Close Tab", "win.close-tab");
    g_menu_append_submenu(menu, "Panes", G_MENU_MODEL(panes));
    g_object_unref(panes);
    g_menu_append(menu, "New Window", "win.new-window");
    g_menu_append(menu, "Copy Last Command Output", "win.copy-command");
    g_menu_append(menu, "About Zigonaut", "app.about");
    GtkWidget *menu_button = gtk_menu_button_new();
    gtk_menu_button_set_icon_name(GTK_MENU_BUTTON(menu_button), "open-menu-symbolic");
    gtk_menu_button_set_primary(GTK_MENU_BUTTON(menu_button), TRUE);
    gtk_menu_button_set_menu_model(GTK_MENU_BUTTON(menu_button), G_MENU_MODEL(menu));
    gtk_widget_set_tooltip_text(menu_button, "Main menu");
    window->tab_menu = g_menu_new();
    GMenu *context = g_menu_new();
    /* The terminal handles its clipboard keys, so these only label the items:
     * application accelerators would also fire while Find has focus. */
    GMenu *clipboard = g_menu_new();
    const char *clipboard_items[][3] = {
        { "Copy", "win.copy", "<Control><Shift>c" }, { "Paste", "win.paste", "<Control><Shift>v" } };
    for (guint i = 0; i < G_N_ELEMENTS(clipboard_items); i++) {
        GMenuItem *item = g_menu_item_new(clipboard_items[i][0], clipboard_items[i][1]);
        g_menu_item_set_attribute(item, "accel", "s", clipboard_items[i][2]);
        g_menu_append_item(clipboard, item);
        g_object_unref(item);
    }
    g_menu_append_section(context, NULL, G_MENU_MODEL(clipboard));
    g_object_unref(clipboard);
    g_menu_append_section(context, NULL, G_MENU_MODEL(window->tab_menu));
    g_object_unref(window->tab_menu); /* Retained by the context menu. */
    g_menu_append_section(context, NULL, G_MENU_MODEL(menu));
    g_object_unref(menu);
    window->menu = G_MENU_MODEL(context);
    g_object_set_data_full(G_OBJECT(window->window), "context-menu", context, g_object_unref);
    gtk_box_append(GTK_BOX(header), menu_button);
    if (!system_decorations) gtk_box_append(GTK_BOX(header), gtk_window_controls_new(GTK_PACK_END));
    window->toasts = ADW_TOAST_OVERLAY(adw_toast_overlay_new());
    adw_toast_overlay_set_child(window->toasts, GTK_WIDGET(window->tabs));
    GtkWidget *content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_box_append(GTK_BOX(content), header);
    if (system_decorations) {
        window->header = header;
        gtk_widget_add_css_class(header, "compact-tabs");
        gtk_widget_set_visible(header, FALSE); /* Until a second tab opens. */
    }
    gtk_box_append(GTK_BOX(content), GTK_WIDGET(window->toasts));
    gtk_widget_set_vexpand(GTK_WIDGET(window->toasts), TRUE);
    if (system_decorations) gtk_window_set_child(window->window, content);
    else adw_application_window_set_content(ADW_APPLICATION_WINDOW(window->window), content);
    /* Measure the requested grid plus chrome, without reading CSS internals.
     * Remove the temporary request so the window can still shrink afterward. */
    int header_height = 0;
    if (gtk_widget_get_visible(header))
        gtk_widget_measure(header, GTK_ORIENTATION_VERTICAL, -1, NULL, &header_height, NULL, NULL);
    gtk_widget_set_size_request(content,
        settings.columns * width + 2 * settings.padding_x,
        settings.rows * ((height * settings.line_height + 99) / 100) + 2 * settings.padding_y +
            header_height);
    int window_width, window_height;
    gtk_widget_measure(GTK_WIDGET(window->window), GTK_ORIENTATION_HORIZONTAL, -1, &window_width, NULL, NULL, NULL);
    gtk_widget_measure(GTK_WIDGET(window->window), GTK_ORIENTATION_VERTICAL, -1, &window_height, NULL, NULL, NULL);
    gtk_widget_set_size_request(content, -1, -1);
    gtk_window_set_default_size(window->window, window_width, window_height);
    return window;
}

static void activate(GtkApplication *app, gpointer data) {
    (void)data;
    Window *window = new_window(app);
    new_tab(window);
    gtk_window_present(window->window);
    if (settings_warning) {
        adw_toast_overlay_add_toast(window->toasts, adw_toast_new(settings_warning));
        g_clear_pointer(&settings_warning, g_free);
    }
}

static gboolean integration_file(const char *path) {
    return g_file_test(path, G_FILE_TEST_IS_REGULAR) && access(path, R_OK) == 0;
}

/* Runs only in the fresh --pty-child process, never in a post-fork GTK child.
 * Resolve relative to the executable so installations remain relocatable. */
static void exec_shell(const char *shell) {
    char *executable = g_file_read_link("/proc/self/exe", NULL);
    char *bin = executable ? g_path_get_dirname(executable) : NULL;
    char *root = bin ? g_build_filename(bin, "..", "share", "zigonaut", "shell-integration", NULL) : NULL;
    const char *name = strrchr(shell, '/');
    name = name ? name + 1 : shell;
    if (root && !getenv("ZIGONAUT_SHELL_INTEGRATION")) {
        if (strcmp(name, "bash") == 0) {
            char *script = g_build_filename(root, "bash", "zigonaut.bash", NULL);
            char *startup = g_build_filename(root, "bash", "linux.bash", NULL);
            if (integration_file(script) && integration_file(startup)) {
                g_setenv("ZIGONAUT_BASH_INTEGRATION", script, TRUE);
                g_setenv("ZIGONAUT_SHELL_INTEGRATION", "1", TRUE);
                execl(shell, shell, "--rcfile", startup, "-i", (char *)NULL);
                goto failed;
            }
            g_free(script);
            g_free(startup);
        } else if (strcmp(name, "zsh") == 0) {
            char *directory = g_build_filename(root, "zsh", NULL);
            char *startup = g_build_filename(directory, ".zshenv", NULL);
            char *script = g_build_filename(directory, "zigonaut.zsh", NULL);
            if (integration_file(startup) && integration_file(script)) {
                const char *original = getenv("ZDOTDIR");
                if (original) g_setenv("ZIGONAUT_ZSH_ORIGINAL_ZDOTDIR", original, TRUE);
                else g_unsetenv("ZIGONAUT_ZSH_ORIGINAL_ZDOTDIR");
                g_setenv("ZDOTDIR", directory, TRUE);
                g_setenv("ZIGONAUT_SHELL_INTEGRATION", "1", TRUE);
            }
            g_free(directory);
            g_free(startup);
            g_free(script);
        } else if (strcmp(name, "fish") == 0) {
            char *script = g_build_filename(root, "fish", "zigonaut.fish", NULL);
            if (integration_file(script)) {
                g_setenv("ZIGONAUT_FISH_INTEGRATION", script, TRUE);
                g_setenv("ZIGONAUT_SHELL_INTEGRATION", "1", TRUE);
                execl(shell, shell, "-i", "--init-command=test -r \"$ZIGONAUT_FISH_INTEGRATION\"; and source \"$ZIGONAUT_FISH_INTEGRATION\" 2>/dev/null", (char *)NULL);
                goto failed;
            }
            g_free(script);
        }
    }
    g_free(root);
    g_free(bin);
    g_free(executable);
    execl(shell, shell, "-i", (char *)NULL);
failed:
    perror("Unable to execute shell");
}

int main(int argc, char **argv) {
    if ((argc == 2 || argc == 5) && strcmp(argv[1], "--pty-child") == 0) {
        if (setsid() < 0 || ioctl(STDIN_FILENO, TIOCSCTTY, 0) < 0) return 126;
        const char *shell = argc == 5 ? argv[2] : getenv("SHELL");
        if (!shell || shell[0] != '/') shell = "/bin/sh";
        if (argc == 5) {
            if (*argv[3] && chdir(argv[3]) < 0) { perror("Unable to change directory"); return 126; }
            if (*argv[4]) {
                execl(shell, shell, "-c", argv[4], (char *)NULL);
                perror("Unable to execute shell");
                return 127;
            }
        }
        exec_shell(shell);
        return 127;
    }
#ifdef ZIGONAUT_WAYSTEP
    if (zws_wanted()) {
        GError *load_error = NULL;
        if (!settings_load(&settings, &load_error)) {
            g_warning("Settings could not be loaded; using defaults: %s", load_error->message);
            g_clear_error(&load_error);
        }
        int result = zws_run(&settings);
        if (result >= 0) return result;
    }
#endif
    adw_init();
    AdwApplication *app = adw_application_new("com.spiralpoint.zigonaut", G_APPLICATION_NON_UNIQUE);
    GError *error = NULL;
    if (!settings_load(&settings, &error)) {
        settings_warning = g_strdup_printf("Settings could not be loaded; using defaults: %s", error->message);
        g_clear_error(&error);
    }
    apply_settings(app);
    g_signal_connect(adw_style_manager_get_default(), "notify::dark", G_CALLBACK(appearance_changed), app);
    g_set_application_name("Zigonaut");
    gtk_window_set_default_icon_name("com.spiralpoint.zigonaut");
    /* Under the window manager's title bar the tab strip is a second bar, so
     * keep it about as tall as one button instead of a full header bar. */
    GtkCssProvider *css = gtk_css_provider_new();
    gtk_css_provider_load_from_string(css,
        ".compact-tabs { padding: 2px 6px; }"
        ".compact-tabs tabbar tabbox { padding-top: 0; padding-bottom: 0; min-height: 28px; }"
        ".compact-tabs tabbar tab { min-height: 24px; padding: 2px; }"
        ".compact-tabs button { min-height: 24px; min-width: 24px; padding: 2px; }"
        ".pane-handle { border-radius: 999px; padding: 1px 10px; margin-top: 3px; }"
        /* Below full opacity the window lets the desktop show through the
         * terminals, while the header keeps its usual solid colour. */
        "window.translucent { background: transparent; }"
        "window.translucent .terminal-header { background: var(--window-bg-color); }");
    gtk_style_context_add_provider_for_display(gdk_display_get_default(), GTK_STYLE_PROVIDER(css),
        GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(css);
    const GActionEntry actions[] = {
        { .name = "about", .activate = about },
        { .name = "activate-pane", .activate = activate_pane, .parameter_type = "t" },
    };
    g_action_map_add_action_entries(G_ACTION_MAP(app), actions, G_N_ELEMENTS(actions), app);
    const char *new_tab_keys[] = { "<Control><Shift>t", NULL };
    const char *new_window_keys[] = { "<Control><Shift>n", NULL };
    const char *copy_command_keys[] = { "<Control><Shift>g", NULL };
    const char *find_keys[] = { "<Control><Shift>f", NULL };
    const char *settings_keys[] = { "<Control>comma", NULL };
    gtk_application_set_accels_for_action(GTK_APPLICATION(app), "win.new-tab", new_tab_keys);
    gtk_application_set_accels_for_action(GTK_APPLICATION(app), "win.new-window", new_window_keys);
    gtk_application_set_accels_for_action(GTK_APPLICATION(app), "win.copy-command", copy_command_keys);
    gtk_application_set_accels_for_action(GTK_APPLICATION(app), "win.find", find_keys);
    gtk_application_set_accels_for_action(GTK_APPLICATION(app), "win.settings", settings_keys);
    g_signal_connect(app, "activate", G_CALLBACK(activate), NULL);
    int result = g_application_run(G_APPLICATION(app), argc, argv);
    g_object_unref(app);
    return result;
}
