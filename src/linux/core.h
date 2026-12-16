#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Private, synchronous GTK ↔ Zig boundary. All calls run on the GTK thread.
 * Byte spans and draw arguments are borrowed for the duration of the call. */
typedef struct TerminalCore TerminalCore;
TerminalCore *zgtk_create(void *host);
/* Themes: 0 Rasmus, then core.zig's bundled_themes in order (16). Intense: 0 all, 1 bold, 2 bright.
 * overrides: 19 colours (foreground, background, cursor, ANSI 0-15), each
 * 0xRRGGBB or negative to keep the theme's; NULL keeps the whole theme. */
/* tint: a seed from zgtk_background_seed to tint the background, or negative for none. */
bool zgtk_configure(TerminalCore *core, uint8_t theme, const int32_t overrides[19], int32_t tint, uint32_t scrollback,
                    uint8_t intense, bool clipboard, uint32_t clipboard_limit);
bool zgtk_theme_colours(uint8_t theme, uint32_t output[19]);
/* A tint seed in the largest gap between the hues of the panes' seeds in used. */
uint16_t zgtk_background_seed(const uint16_t *used, size_t count, uint64_t entropy);
void zgtk_destroy(TerminalCore *core);
/* Notify through zgtk_notify when an OSC 133 command lasting at least five
 * seconds finishes in an unfocused pane. Off by default. */
void zgtk_set_command_notifications(TerminalCore *core, bool enabled);
/* OSC 7501 program status: 0 absent, then idle, working, done, blocked,
 * failed. Writes a NUL-terminated label; the generation changes with it. */
enum { STATUS_NONE, STATUS_IDLE, STATUS_WORKING, STATUS_DONE, STATUS_BLOCKED, STATUS_FAILED };
uint8_t zgtk_program_status(TerminalCore *core, char *label, size_t capacity, uint64_t *generation);
void zgtk_program_ended(TerminalCore *core);
/* Latest OSC 7 URI, NUL-terminated; false when absent or longer than capacity. */
bool zgtk_working_directory(TerminalCore *core, char *output, size_t capacity);
void zgtk_feed(TerminalCore *core, const char *bytes, size_t length);
/* Milliseconds until a held synchronized-output (mode 2026) frame must be
 * released, or -1 when none is held. Releases it at zero; then redraw. */
int32_t zgtk_synchronized_delay(TerminalCore *core);
bool zgtk_resize(TerminalCore *core, uint16_t columns, uint16_t rows,
                  uint32_t cell_width, uint32_t cell_height);
/* When text is one Box Drawing or Block Elements character, writes its
 * coverage (width x height A8 pixels, stride bytes apart) to out, so it
 * fills the cell exactly instead of drawing the font's glyph. */
bool zgtk_pseudographics(const char *text, size_t length, uint16_t width, uint16_t height,
                         size_t stride, uint8_t *out, size_t out_length);
bool zgtk_render(TerminalCore *core);
bool zgtk_render_retained(TerminalCore *core, bool force);
bool zgtk_key(TerminalCore *core, const char *name, uint16_t modifiers,
              uint16_t consumed, const char *text, size_t length, bool release);
bool zgtk_paste(TerminalCore *core, const char *text, size_t length);
void zgtk_scroll(TerminalCore *core, int lines);
bool zgtk_scroll_fractional(TerminalCore *core, double rows);
bool zgtk_mouse_tracking(TerminalCore *core);
/* Static CSS cursor name for the shape requested with OSC 22, "text" by default. */
const char *zgtk_mouse_shape(TerminalCore *core);
void zgtk_focus(TerminalCore *core, bool focused);
/* action: press=0, release=1, motion=2. button: none=0, left/middle/right=1..3,
 * wheels up/down/left/right=4..7. True consumes the event, even in modes
 * that encode no bytes. GTK owns Shift override and matching press lifetimes. */
bool zgtk_mouse(TerminalCore *core, uint8_t action, uint8_t button,
                int32_t x, int32_t y, uint32_t width, uint32_t height,
                uint32_t cell_width, uint32_t cell_height, uint32_t left, uint32_t top,
                uint16_t modifiers, bool any_pressed);
/* Borrowed NUL-terminated URI bytes, valid until the next hover or terminal mutation. Never
 * shell text. Shared link detection owns OSC8 precedence and scheme policy. */
const char *zgtk_link_at(TerminalCore *core, uint16_t x, uint16_t y, size_t *length);
void zgtk_clear_hover(TerminalCore *core);
/* Units match the shared engine: cell, word, line, whitespace, quote, logical line. */
enum { SELECT_CELL, SELECT_WORD, SELECT_LINE, SELECT_WHITESPACE, SELECT_QUOTE, SELECT_LOGICAL_LINE };
bool zgtk_select(TerminalCore *core, uint16_t x, uint16_t y, bool begin, uint8_t unit, bool rectangle);
void zgtk_select_clear(TerminalCore *core);
bool zgtk_has_selection(TerminalCore *core);
/* Keyboard link hints (Ctrl+Shift+U on Windows). begin returns how many links
 * were labelled; key takes a lowercase letter, 27 (Escape) or 8 (Backspace)
 * and returns 0 ignored, 1 changed, 2 cancelled, 3 no match, 4 selected. */
size_t zgtk_hints_begin(TerminalCore *core);
void zgtk_hints_end(TerminalCore *core);
bool zgtk_hints_active(TerminalCore *core);
uint8_t zgtk_hints_key(TerminalCore *core, uint8_t value, const char **target, size_t *length);
bool zgtk_hint_label(TerminalCore *core, size_t index, uint16_t *column, uint16_t *row,
                     const char **label, size_t *length);
/* True when a selection was copied to the clipboard. */
bool zgtk_copy(TerminalCore *core);
bool zgtk_copy_last_command(TerminalCore *core);
/* The latest command's output, which the caller frees with free(); NULL when none. */
char *zgtk_last_command_output(TerminalCore *core, size_t *length);

/* The same layout model used by Windows. IDs are local to a tab. GTK owns
 * session lifetimes and native widgets; the tree owns topology and focus. */
typedef struct PaneLayout PaneLayout;
typedef struct {
    uint64_t id;
    uint32_t subtree_size; /* Preorder, including this node; leaves are 1. */
    uint16_t ratio;
    bool split, vertical;
} PaneNode;
typedef enum {
    PANE_LEFT, PANE_RIGHT, PANE_UP, PANE_DOWN,
    PANE_PREVIOUS, PANE_NEXT,
    PANE_RESIZE_LEFT, PANE_RESIZE_RIGHT, PANE_RESIZE_UP, PANE_RESIZE_DOWN,
    PANE_EQUALIZE, PANE_ZOOM
} PaneAction;
PaneLayout *zgtk_layout_create(void);
void zgtk_layout_destroy(PaneLayout *layout);
uint64_t zgtk_layout_split(PaneLayout *layout, bool vertical);
/* edge: 0 left, 1 right, 2 above, 3 below the target. The moved pane gains focus. */
bool zgtk_layout_move(PaneLayout *layout, uint64_t source, uint64_t target, uint8_t edge);
/* The nearest edge of a width x height pane to (x, y), or -1 outside it. */
int8_t zgtk_layout_drop_edge(double x, double y, double width, double height);
bool zgtk_layout_close(PaneLayout *layout, uint64_t pane);
bool zgtk_layout_focus(PaneLayout *layout, uint64_t pane);
uint64_t zgtk_layout_focused(PaneLayout *layout);
bool zgtk_layout_zoomed(PaneLayout *layout);
bool zgtk_layout_action(PaneLayout *layout, PaneAction action);
bool zgtk_layout_ratio(PaneLayout *layout, uint64_t split, uint16_t ratio);
size_t zgtk_layout_nodes(PaneLayout *layout, PaneNode *nodes, size_t capacity);

typedef struct {
    uint32_t matches;
    int32_t active; /* Zero-based, or -1 when no match is selected. */
    bool scanning, failed;
} SearchStatus;
bool zgtk_search_set(TerminalCore *core, const char *query, size_t length);
SearchStatus zgtk_search_tick(TerminalCore *core);
SearchStatus zgtk_search_navigate(TerminalCore *core, bool forward);
void zgtk_search_clear(TerminalCore *core);
bool zgtk_navigate_prompt(TerminalCore *core, bool forward);

/* Implemented by the GTK host. Colours are packed 0xRRGGBB. */
void zgtk_write(void *host, const char *bytes, size_t length);
void zgtk_title(void *host, const char *bytes, size_t length);
void zgtk_clipboard(void *host, const char *bytes, size_t length);
void zgtk_bell(void *host);
/* OSC 9;4. state: 0 normal, 1 error, 2 indeterminate, 3 paused; value 0..100. */
void zgtk_progress(void *host, bool active, uint8_t state, uint8_t value);
/* Title and body are borrowed bytes from the terminal, not necessarily UTF-8. */
void zgtk_notify(void *host, const char *title, size_t title_length, const char *body, size_t body_length);
void zgtk_begin_frame(void *host, uint32_t background, float scroll_offset, bool clear);
bool zgtk_shift_scene(void *host, int32_t delta, uint16_t columns, uint32_t rows);
/* Set in a background colour drawn with the theme's default background. */
#define ZGTK_DEFAULT_BACKGROUND 0x1000000u
/* extends: the row may carry its colours into the top or bottom padding.
 * background may include ZGTK_DEFAULT_BACKGROUND. */
void zgtk_draw_background(void *host, uint16_t x, uint16_t y, uint16_t columns, uint32_t background, bool extends);
void zgtk_draw_cell(void *host, uint16_t x, uint16_t y, uint8_t columns,
                    const char *text, size_t length, uint32_t foreground,
                    uint32_t background, uint32_t underline, uint16_t flags);
/* RGBA pixels are snapshot-owned and borrowed only during draw_image. */
typedef struct {
    uint64_t generation;
    const uint8_t *pixels;
    size_t length;
    uint32_t image_id, width, height;
    uint32_t source_x, source_y, source_width, source_height;
    uint32_t pixel_width, pixel_height;
    int32_t viewport_col, viewport_row;
    uint32_t x_offset, y_offset;
} TerminalImage;
void zgtk_draw_image(void *host, const TerminalImage *image);
void zgtk_draw_cursor(void *host, uint16_t x, uint16_t y, uint8_t columns,
                      uint8_t style, uint32_t colour);
