const std = @import("std");
const hint = @import("hint.zig");
const link = @import("link.zig");
const theme = @import("theme.zig");
const CommandNotifications = @import("command_notifications.zig").State;
const SearchMatch = @import("search.zig").Match;

const vt = @import("ghostty-vt");

// Bound both encoded and decoded images. Terminal output is untrusted and can
// otherwise make the process retain an unbounded amount of image data.
const kitty_image_limit: usize = 32 * 1024 * 1024;
const kitty_unicode_placeholder: u32 = 0x10EEEE;
// Indexes in this protocol-defined table encode virtual image rows, columns,
// and the high byte of a 32-bit image ID.
const kitty_diacritics = [_]u32{
    0x0305,  0x030D,  0x030E,  0x0310,  0x0312,  0x033D,  0x033E,  0x033F,
    0x0346,  0x034A,  0x034B,  0x034C,  0x0350,  0x0351,  0x0352,  0x0357,
    0x035B,  0x0363,  0x0364,  0x0365,  0x0366,  0x0367,  0x0368,  0x0369,
    0x036A,  0x036B,  0x036C,  0x036D,  0x036E,  0x036F,  0x0483,  0x0484,
    0x0485,  0x0486,  0x0487,  0x0592,  0x0593,  0x0594,  0x0595,  0x0597,
    0x0598,  0x0599,  0x059C,  0x059D,  0x059E,  0x059F,  0x05A0,  0x05A1,
    0x05A8,  0x05A9,  0x05AB,  0x05AC,  0x05AF,  0x05C4,  0x0610,  0x0611,
    0x0612,  0x0613,  0x0614,  0x0615,  0x0616,  0x0617,  0x0657,  0x0658,
    0x0659,  0x065A,  0x065B,  0x065D,  0x065E,  0x06D6,  0x06D7,  0x06D8,
    0x06D9,  0x06DA,  0x06DB,  0x06DC,  0x06DF,  0x06E0,  0x06E1,  0x06E2,
    0x06E4,  0x06E7,  0x06E8,  0x06EB,  0x06EC,  0x0730,  0x0732,  0x0733,
    0x0735,  0x0736,  0x073A,  0x073D,  0x073F,  0x0740,  0x0741,  0x0743,
    0x0745,  0x0747,  0x0749,  0x074A,  0x07EB,  0x07EC,  0x07ED,  0x07EE,
    0x07EF,  0x07F0,  0x07F1,  0x07F3,  0x0816,  0x0817,  0x0818,  0x0819,
    0x081B,  0x081C,  0x081D,  0x081E,  0x081F,  0x0820,  0x0821,  0x0822,
    0x0823,  0x0825,  0x0826,  0x0827,  0x0829,  0x082A,  0x082B,  0x082C,
    0x082D,  0x0951,  0x0953,  0x0954,  0x0F82,  0x0F83,  0x0F86,  0x0F87,
    0x135D,  0x135E,  0x135F,  0x17DD,  0x193A,  0x1A17,  0x1A75,  0x1A76,
    0x1A77,  0x1A78,  0x1A79,  0x1A7A,  0x1A7B,  0x1A7C,  0x1B6B,  0x1B6D,
    0x1B6E,  0x1B6F,  0x1B70,  0x1B71,  0x1B72,  0x1B73,  0x1CD0,  0x1CD1,
    0x1CD2,  0x1CDA,  0x1CDB,  0x1CE0,  0x1DC0,  0x1DC1,  0x1DC3,  0x1DC4,
    0x1DC5,  0x1DC6,  0x1DC7,  0x1DC8,  0x1DC9,  0x1DCB,  0x1DCC,  0x1DD1,
    0x1DD2,  0x1DD3,  0x1DD4,  0x1DD5,  0x1DD6,  0x1DD7,  0x1DD8,  0x1DD9,
    0x1DDA,  0x1DDB,  0x1DDC,  0x1DDD,  0x1DDE,  0x1DDF,  0x1DE0,  0x1DE1,
    0x1DE2,  0x1DE3,  0x1DE4,  0x1DE5,  0x1DE6,  0x1DFE,  0x20D0,  0x20D1,
    0x20D4,  0x20D5,  0x20D6,  0x20D7,  0x20DB,  0x20DC,  0x20E1,  0x20E7,
    0x20E9,  0x20F0,  0x2CEF,  0x2CF0,  0x2CF1,  0x2DE0,  0x2DE1,  0x2DE2,
    0x2DE3,  0x2DE4,  0x2DE5,  0x2DE6,  0x2DE7,  0x2DE8,  0x2DE9,  0x2DEA,
    0x2DEB,  0x2DEC,  0x2DED,  0x2DEE,  0x2DEF,  0x2DF0,  0x2DF1,  0x2DF2,
    0x2DF3,  0x2DF4,  0x2DF5,  0x2DF6,  0x2DF7,  0x2DF8,  0x2DF9,  0x2DFA,
    0x2DFB,  0x2DFC,  0x2DFD,  0x2DFE,  0x2DFF,  0xA66F,  0xA67C,  0xA67D,
    0xA6F0,  0xA6F1,  0xA8E0,  0xA8E1,  0xA8E2,  0xA8E3,  0xA8E4,  0xA8E5,
    0xA8E6,  0xA8E7,  0xA8E8,  0xA8E9,  0xA8EA,  0xA8EB,  0xA8EC,  0xA8ED,
    0xA8EE,  0xA8EF,  0xA8F0,  0xA8F1,  0xAAB0,  0xAAB2,  0xAAB3,  0xAAB7,
    0xAAB8,  0xAABE,  0xAABF,  0xAAC1,  0xFE20,  0xFE21,  0xFE22,  0xFE23,
    0xFE24,  0xFE25,  0xFE26,  0x10A0F, 0x10A38, 0x1D185, 0x1D186, 0x1D187,
    0x1D188, 0x1D189, 0x1D1AA, 0x1D1AB, 0x1D1AC, 0x1D1AD, 0x1D242, 0x1D243,
    0x1D244,
};

fn kittyDiacriticIndex(codepoint: u32) ?u32 {
    const index = std.sort.binarySearch(u32, &kitty_diacritics, codepoint, (struct {
        fn compare(context: u32, item: u32) std.math.Order {
            return std.math.order(context, item);
        }
    }).compare) orelse return null;
    return @intCast(index);
}
// Keep libghostty's upstream default allocation ceiling alongside Zigonaut's
// user-configurable line limit. A line limit alone does not bound style,
// grapheme, hyperlink, and other page-owned allocations.
const scrollback_byte_limit: usize = 50_000_000;

pub const Terminal = struct {
    terminal: vt.GhosttyTerminal,
    render_state: vt.GhosttyRenderState,
    row_iterator: vt.GhosttyRenderStateRowIterator,
    row_cells: vt.GhosttyRenderStateRowCells,
    key_encoder: vt.GhosttyKeyEncoder,
    key_event: vt.GhosttyKeyEvent,
    mouse_encoder: vt.GhosttyMouseEncoder,
    mouse_event: vt.GhosttyMouseEvent,
    selection_anchor: vt.GhosttyTrackedGridRef = null,
    write_pty: ?WritePty = null,
    write_pty_context: ?*anyopaque = null,
    bell_callback: ?Bell = null,
    bell_context: ?*anyopaque = null,
    title_changed: ?TitleChanged = null,
    title_context: ?*anyopaque = null,
    reset_callback: ?Reset = null,
    reset_context: ?*anyopaque = null,
    clipboard_write: ?ClipboardWrite = null,
    clipboard_context: ?*anyopaque = null,
    desktop_notification: ?DesktopNotification = null,
    desktop_notification_context: ?*anyopaque = null,
    command_notifications: CommandNotifications = .{},
    progress_report: ?ProgressReport = null,
    progress_report_context: ?*anyopaque = null,
    program_status: @import("program_status.zig").Store = .{},
    visible: bool = true,
    focused: bool = false,
    scrollback_keys: [4]bool = @splat(false),
    columns: u16,
    rows: u16,
    intense_text_style: IntenseTextStyle = .all,
    render_hold_registered: bool = false,
    render_held: bool = false,
    render_hold_generation: u64 = 0,
    render_hold_error: ?anyerror = null,
    held_snapshot: RenderSnapshot = .{},
    held_scrollbar: Scrollbar = .{ .total = 0, .offset = 0, .len = 0 },
    mouse_shape: MouseShape = .text,
    fractional_scrolling: bool = false,
    scroll_fraction: f64 = 0,
    image_generation: u64 = 0,

    // Public libghostty values, also used by the native snapshot ABI.
    pub const MouseShape = enum(u8) {
        default = vt.GHOSTTY_MOUSE_SHAPE_DEFAULT,
        context_menu = vt.GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU,
        help = vt.GHOSTTY_MOUSE_SHAPE_HELP,
        pointer = vt.GHOSTTY_MOUSE_SHAPE_POINTER,
        progress = vt.GHOSTTY_MOUSE_SHAPE_PROGRESS,
        wait = vt.GHOSTTY_MOUSE_SHAPE_WAIT,
        cell = vt.GHOSTTY_MOUSE_SHAPE_CELL,
        crosshair = vt.GHOSTTY_MOUSE_SHAPE_CROSSHAIR,
        text = vt.GHOSTTY_MOUSE_SHAPE_TEXT,
        vertical_text = vt.GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT,
        alias = vt.GHOSTTY_MOUSE_SHAPE_ALIAS,
        copy = vt.GHOSTTY_MOUSE_SHAPE_COPY,
        move = vt.GHOSTTY_MOUSE_SHAPE_MOVE,
        no_drop = vt.GHOSTTY_MOUSE_SHAPE_NO_DROP,
        not_allowed = vt.GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED,
        grab = vt.GHOSTTY_MOUSE_SHAPE_GRAB,
        grabbing = vt.GHOSTTY_MOUSE_SHAPE_GRABBING,
        all_scroll = vt.GHOSTTY_MOUSE_SHAPE_ALL_SCROLL,
        col_resize = vt.GHOSTTY_MOUSE_SHAPE_COL_RESIZE,
        row_resize = vt.GHOSTTY_MOUSE_SHAPE_ROW_RESIZE,
        n_resize = vt.GHOSTTY_MOUSE_SHAPE_N_RESIZE,
        e_resize = vt.GHOSTTY_MOUSE_SHAPE_E_RESIZE,
        s_resize = vt.GHOSTTY_MOUSE_SHAPE_S_RESIZE,
        w_resize = vt.GHOSTTY_MOUSE_SHAPE_W_RESIZE,
        ne_resize = vt.GHOSTTY_MOUSE_SHAPE_NE_RESIZE,
        nw_resize = vt.GHOSTTY_MOUSE_SHAPE_NW_RESIZE,
        se_resize = vt.GHOSTTY_MOUSE_SHAPE_SE_RESIZE,
        sw_resize = vt.GHOSTTY_MOUSE_SHAPE_SW_RESIZE,
        ew_resize = vt.GHOSTTY_MOUSE_SHAPE_EW_RESIZE,
        ns_resize = vt.GHOSTTY_MOUSE_SHAPE_NS_RESIZE,
        nesw_resize = vt.GHOSTTY_MOUSE_SHAPE_NESW_RESIZE,
        nwse_resize = vt.GHOSTTY_MOUSE_SHAPE_NWSE_RESIZE,
        zoom_in = vt.GHOSTTY_MOUSE_SHAPE_ZOOM_IN,
        zoom_out = vt.GHOSTTY_MOUSE_SHAPE_ZOOM_OUT,
    };

    pub const WritePty = *const fn (?*anyopaque, []const u8) void;
    pub const Bell = *const fn (?*anyopaque) void;
    pub const TitleChanged = *const fn (?*anyopaque, []const u8) void;
    pub const Reset = *const fn (?*anyopaque) void;
    pub const ClipboardWrite = *const fn (?*anyopaque, ClipboardWriteOperation) ClipboardWriteResult;
    pub const ClipboardWriteOperation = union(enum) { clear, text: []const u8 };
    pub const ClipboardWriteResult = enum { success, denied, unsupported, busy, invalid_data, io_error };

    /// Validates borrowed decoded text only. Adapters retain permission, clear,
    /// delivery and ownership policies, including how a size failure is reported.
    pub fn validateClipboardPayload(bytes: []const u8, max_bytes: usize) error{ TooLarge, InvalidData }!void {
        if (bytes.len > max_bytes) return error.TooLarge;
        if (std.mem.indexOfScalar(u8, bytes, 0) != null or !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidData;
    }

    pub const DesktopNotification = *const fn (?*anyopaque, []const u8, []const u8) void;
    pub const ProgressReport = *const fn (?*anyopaque, ProgressUpdate) void;
    pub const ProgressUpdate = union(enum) {
        remove,
        report: struct {
            state: ProgressState,
            value: ?u8,
        },
    };
    pub const ProgressState = enum {
        normal,
        error_state,
        indeterminate,
        paused,
    };

    pub const IntenseTextStyle = enum(u8) {
        bold,
        all,
        bright,
    };

    pub const Cell = struct {
        pub const Occupancy = enum(u8) {
            narrow,
            wide,
            wide_tail,
            wrap_spacer,
        };

        x: u16,
        y: u16,
        occupancy: Occupancy,
        codepoints: []const u32,
        foreground: theme.Color,
        background: theme.Color,
        underline_color: theme.Color,
        bold: bool,
        italic: bool,
        faint: bool,
        strikethrough: bool,
        overline: bool,
        underline: u8,
        selected: bool,
        background_is_default: bool = false,
        background_matches_default: bool = false,
        underline_color_is_default: bool = false,
        powerline: bool = false,
    };

    pub const RowMetadata = struct {
        semantic_prompt: bool = false,
        never_extend_background: bool = false,
    };

    pub const Point = struct {
        x: u16,
        y: u16,
    };

    pub const Selection = struct {
        anchor: Point,
        focus: Point,
        rectangle: bool = false,
    };

    pub const SelectionUnit = enum { cell, word, line, whitespace, quote, logical_line };
    pub const PixelPoint = struct { x: i32, y: i32 };
    pub const MouseGeometry = struct {
        screen_width: u32,
        screen_height: u32,
        cell_width: u32,
        cell_height: u32,
        padding_top: u32,
        padding_bottom: u32,
        padding_left: u32,
        padding_right: u32,
    };
    pub const MouseAction = enum { press, release, motion };
    pub const MouseButton = enum { none, left, middle, right, wheel_up, wheel_down, wheel_left, wheel_right };

    pub const Frame = struct {
        pub const CursorStyle = enum(u8) {
            bar,
            block,
            underline,
            hollow,
        };

        foreground: theme.Color,
        background: theme.Color,
        cursor: theme.Color,
        cursor_style: CursorStyle,
        cursor_visible: bool,
        cursor_has_position: bool,
        cursor_x: u16,
        cursor_y: u16,
        cursor_columns: u8,
        intense_text_style: IntenseTextStyle,
        mouse_shape: MouseShape = .text,
        // Presentation only: cached rows remain in whole-row coordinates.
        scroll_offset: f32 = 0,
        viewport_rows: u16 = 0,
    };

    pub const Image = struct {
        image_id: u32,
        generation: u64,
        pixels: []const u8,
        width: u32,
        height: u32,
        source_x: u32,
        source_y: u32,
        source_width: u32,
        source_height: u32,
        pixel_width: u32,
        pixel_height: u32,
        viewport_col: i32,
        viewport_row: i32,
        x_offset: u32,
        y_offset: u32,
        z: i32,
    };

    pub const RenderSnapshot = struct {
        pub const SelectionRange = struct {
            start: u16,
            end: u16,
        };

        pub const SelectionContext = struct {
            previous: ?SelectionRange,
            current: ?SelectionRange,
            next: ?SelectionRange,
            top_clipped: bool,
            bottom_clipped: bool,
        };

        frame: ?Frame = null,
        previous_frame: ?Frame = null,
        cells: std.ArrayList(OwnedCell) = .empty,
        rows: std.ArrayList(Row) = .empty,
        images: std.ArrayList(OwnedImage) = .empty,
        placements: std.ArrayList(Placement) = .empty,
        previous_placements: std.ArrayList(Placement) = .empty,
        virtual_placements: std.ArrayList(VirtualPlacement) = .empty,
        row_hashes: std.ArrayList(u64) = .empty,
        previous_row_hashes: std.ArrayList(u64) = .empty,
        previous_selection_ranges: std.ArrayList(?SelectionRange) = .empty,
        image_generation: ?u64 = null,
        images_held: bool = false,
        images_changed: bool = false,

        const OwnedImage = struct {
            image_id: u32,
            generation: u64,
            width: u32,
            height: u32,
            pixels: []const u8,
            used: bool = false,
        };

        const Placement = struct {
            image_index: usize,
            image_id: u32,
            source_x: u32,
            source_y: u32,
            source_width: u32,
            source_height: u32,
            pixel_width: u32,
            pixel_height: u32,
            viewport_col: i32,
            viewport_row: i32,
            x_offset: u32,
            y_offset: u32,
            z: i32,
        };

        const VirtualPlacement = struct {
            image_index: usize,
            image_id: u32,
            placement_id: u32,
            source_x: u32,
            source_y: u32,
            source_width: u32,
            source_height: u32,
            grid_cols: u32,
            grid_rows: u32,
            z: i32,
        };

        const Row = struct {
            graphemes: std.ArrayList(u32) = .empty,
            dirty: bool = false,
            metadata: RowMetadata = .{},
            selection: ?SelectionRange = null,
        };

        const OwnedCell = struct {
            codepoint_offset: u32,
            foreground: theme.Color,
            background: theme.Color,
            underline_color: theme.Color,
            codepoint_count: u8,
            extension_flags: packed struct(u8) {
                background_is_default: bool,
                background_matches_default: bool,
                underline_color_is_default: bool,
                powerline: bool,
                reserved: u4 = 0,
            },
            attributes: packed struct(u16) {
                occupancy: u2,
                bold: bool,
                italic: bool,
                faint: bool,
                strikethrough: bool,
                overline: bool,
                selected: bool,
                underline: u8,
            },
            padding: [3]u8 = .{ 0, 0, 0 },

            fn init(cell: Cell, codepoint_offset: u32) OwnedCell {
                return .{
                    .codepoint_offset = codepoint_offset,
                    .foreground = cell.foreground,
                    .background = cell.background,
                    .underline_color = cell.underline_color,
                    .codepoint_count = @intCast(@min(cell.codepoints.len, 16)),
                    .extension_flags = .{
                        .background_is_default = cell.background_is_default,
                        .background_matches_default = cell.background_matches_default,
                        .underline_color_is_default = cell.underline_color_is_default,
                        .powerline = cell.powerline,
                    },
                    .attributes = .{
                        .occupancy = @intCast(@backingInt(cell.occupancy)),
                        .bold = cell.bold,
                        .italic = cell.italic,
                        .faint = cell.faint,
                        .strikethrough = cell.strikethrough,
                        .overline = cell.overline,
                        .selected = cell.selected,
                        .underline = cell.underline,
                    },
                };
            }

            fn codepoints(self: *const OwnedCell, row: *const Row) []const u32 {
                return row.graphemes.items[self.codepoint_offset..][0..self.codepoint_count];
            }

            fn value(self: *const OwnedCell, row: *const Row, x: u16, y: u16) Cell {
                const stored_codepoints = self.codepoints(row);
                return .{
                    .x = x,
                    .y = y,
                    .occupancy = @fromBackingInt(@intCast(self.attributes.occupancy)),
                    .codepoints = if (stored_codepoints.len > 0 and stored_codepoints[0] == kitty_unicode_placeholder)
                        stored_codepoints[0..0]
                    else
                        stored_codepoints,
                    .foreground = self.foreground,
                    .background = self.background,
                    .underline_color = self.underline_color,
                    .bold = self.attributes.bold,
                    .italic = self.attributes.italic,
                    .faint = self.attributes.faint,
                    .strikethrough = self.attributes.strikethrough,
                    .overline = self.attributes.overline,
                    .underline = self.attributes.underline,
                    .selected = self.attributes.selected,
                    .background_is_default = self.extension_flags.background_is_default,
                    .background_matches_default = self.extension_flags.background_matches_default,
                    .underline_color_is_default = self.extension_flags.underline_color_is_default,
                    .powerline = self.extension_flags.powerline,
                };
            }
        };

        pub const cell_size = @sizeOf(OwnedCell);

        const Recorder = struct {
            snapshot: *RenderSnapshot,
            allocator: std.mem.Allocator,

            pub fn beginFrame(self: *Recorder, frame: Frame) void {
                self.snapshot.frame = frame;
            }

            pub fn beginRow(self: *Recorder, y: u16) void {
                self.snapshot.rows.items[y].dirty = true;
                self.snapshot.rows.items[y].graphemes.clearRetainingCapacity();
                self.snapshot.rows.items[y].metadata.never_extend_background = false;
                self.snapshot.rows.items[y].selection = null;
            }

            pub fn rowMetadata(self: *Recorder, y: u16, metadata: RowMetadata) void {
                self.snapshot.rows.items[y].metadata = metadata;
            }

            pub fn drawCell(self: *Recorder, cell: Cell) !void {
                const row = &self.snapshot.rows.items[cell.y];
                const count = @min(cell.codepoints.len, 16);
                const offset: u32 = @intCast(row.graphemes.items.len);
                try row.graphemes.appendSlice(self.allocator, cell.codepoints[0..count]);
                const index = @as(usize, cell.y) * self.snapshot.columns() + cell.x;
                self.snapshot.cells.items[index] = .init(cell, offset);
                if (cell.selected) {
                    if (row.selection) |*selection| {
                        selection.start = @min(selection.start, cell.x);
                        selection.end = @max(selection.end, cell.x + 1);
                    } else {
                        row.selection = .{ .start = cell.x, .end = cell.x + 1 };
                    }
                }
                row.metadata.never_extend_background = row.metadata.never_extend_background or
                    cell.background_is_default or cell.background_matches_default or cell.powerline;
            }

            pub fn endRow(_: *Recorder, _: u16) void {}

            pub fn endFrame(_: *Recorder, _: Frame) void {}
        };

        pub fn deinit(self: *RenderSnapshot, allocator: std.mem.Allocator) void {
            for (self.rows.items) |*row| row.graphemes.deinit(allocator);
            self.cells.deinit(allocator);
            self.rows.deinit(allocator);
            self.clearImages(allocator);
            self.images.deinit(allocator);
            self.placements.deinit(allocator);
            self.previous_placements.deinit(allocator);
            self.virtual_placements.deinit(allocator);
            self.row_hashes.deinit(allocator);
            self.previous_row_hashes.deinit(allocator);
            self.previous_selection_ranges.deinit(allocator);
            self.* = .{};
        }

        pub fn capture(self: *RenderSnapshot, allocator: std.mem.Allocator, terminal: *Terminal) !void {
            self.images_changed = false;
            const row_count = terminal.renderRowCount();
            const cell_count = @as(usize, terminal.columns) * row_count;
            const resized = self.cells.items.len != cell_count or self.rows.items.len != row_count;
            if (resized) {
                var replacement = RenderSnapshot{};
                errdefer replacement.deinit(allocator);
                try replacement.cells.resize(allocator, cell_count);
                try replacement.rows.resize(allocator, row_count);
                try replacement.row_hashes.resize(allocator, row_count);
                try replacement.previous_row_hashes.resize(allocator, row_count);
                try replacement.previous_selection_ranges.resize(allocator, row_count);
                for (replacement.rows.items) |*row| row.* = .{};
                for (replacement.rows.items) |*row|
                    try row.graphemes.ensureTotalCapacity(allocator, terminal.columns);
                var recorder = Recorder{ .snapshot = &replacement, .allocator = allocator };
                try terminal.renderViewportInternal(&recorder, null);
                for (replacement.rows.items) |*row| row.dirty = true;
                try replacement.captureImages(allocator, terminal);
                replacement.updateRowHashes();
                @memcpy(replacement.previous_row_hashes.items, replacement.row_hashes.items);
                for (replacement.rows.items, 0..) |row, y|
                    replacement.previous_selection_ranges.items[y] = row.selection;
                replacement.previous_frame = replacement.frame;
                self.deinit(allocator);
                self.* = replacement;
                return;
            }
            const previous_frame = self.frame;
            self.previous_frame = previous_frame;
            @memcpy(self.previous_row_hashes.items, self.row_hashes.items);
            for (self.rows.items, 0..) |row, y|
                self.previous_selection_ranges.items[y] = row.selection;
            for (self.rows.items) |*row| row.dirty = false;
            var recorder = Recorder{ .snapshot = self, .allocator = allocator };
            terminal.renderViewportInternal(&recorder, self.frame) catch |err| {
                // A row arena may have been partially rebuilt. Force the next
                // successful capture to replace every row before replaying it.
                self.frame = null;
                return err;
            };
            self.invalidateSelectionNeighbours();
            if (previous_frame) |previous| {
                const current = self.frame.?;
                if (cursorChanged(previous, current)) {
                    if (previous.cursor_has_position and previous.cursor_y < self.rows.items.len)
                        self.rows.items[previous.cursor_y].dirty = true;
                    if (current.cursor_has_position and current.cursor_y < self.rows.items.len)
                        self.rows.items[current.cursor_y].dirty = true;
                }
            }
            self.captureImages(allocator, terminal) catch |err| {
                // Dirty flags were consumed while rebuilding rows. Force the
                // next capture to replace the complete snapshot.
                self.frame = null;
                return err;
            };
            self.updateRowHashes();
        }

        fn updateRowHashes(self: *RenderSnapshot) void {
            const count = self.columns();
            for (self.rows.items, 0..) |*row, y| {
                if (!row.dirty) continue;
                const cells = self.cells.items[y * count ..][0..count];
                var hash = std.hash.Wyhash.hash(0, std.mem.asBytes(&row.metadata));
                const context = self.selectionContext(y);
                const absent = std.math.maxInt(u16);
                const context_values = [8]u16{
                    if (context.previous) |range| range.start else absent,
                    if (context.previous) |range| range.end else absent,
                    if (context.current) |range| range.start else absent,
                    if (context.current) |range| range.end else absent,
                    if (context.next) |range| range.start else absent,
                    if (context.next) |range| range.end else absent,
                    @intFromBool(context.top_clipped),
                    @intFromBool(context.bottom_clipped),
                };
                hash = std.hash.Wyhash.hash(hash, std.mem.asBytes(&context_values));
                hash = std.hash.Wyhash.hash(hash, std.mem.sliceAsBytes(cells));
                self.row_hashes.items[y] = std.hash.Wyhash.hash(
                    hash,
                    std.mem.sliceAsBytes(row.graphemes.items),
                );
            }
        }

        fn invalidateSelectionNeighbours(self: *RenderSnapshot) void {
            for (self.rows.items, self.previous_selection_ranges.items, 0..) |row, previous, y| {
                if (std.meta.eql(row.selection, previous)) continue;
                if (y > 0) self.rows.items[y - 1].dirty = true;
                self.rows.items[y].dirty = true;
                if (y + 1 < self.rows.items.len) self.rows.items[y + 1].dirty = true;
            }
        }

        fn selectionContext(self: *const RenderSnapshot, y: usize) SelectionContext {
            return .{
                .previous = if (y > 0) self.rows.items[y - 1].selection else null,
                .current = self.rows.items[y].selection,
                .next = if (y + 1 < self.rows.items.len) self.rows.items[y + 1].selection else null,
                .top_clipped = y == 0,
                .bottom_clipped = y + 1 == self.rows.items.len,
            };
        }

        pub fn canShift(self: *const RenderSnapshot, delta: i32) bool {
            const amount: usize = @intCast(@abs(@as(i64, delta)));
            return self.frame != null and self.previous_frame != null and delta != 0 and
                amount < self.rows.items.len and self.images.items.len == 0 and self.placements.items.len == 0;
        }

        pub fn replayShifted(self: *const RenderSnapshot, renderer: anytype, delta: i32) void {
            const frame = self.frame orelse return;
            renderer.beginFrame(frame);
            const columns_count = self.columns();
            for (self.rows.items, 0..) |*row, y| {
                const old_y: i64 = @as(i64, @intCast(y)) - delta;
                const old_cursor = if (self.previous_frame) |old| old.cursor_visible and
                    old.cursor_has_position and old_y == old.cursor_y else false;
                const new_cursor = frame.cursor_visible and frame.cursor_has_position and y == frame.cursor_y;
                const changed = old_y < 0 or old_y >= self.rows.items.len or old_cursor or new_cursor or
                    self.row_hashes.items[y] != self.previous_row_hashes.items[@intCast(old_y)];
                if (!changed) continue;
                if (comptime @hasDecl(@TypeOf(renderer.*), "selectionContext"))
                    renderer.selectionContext(@intCast(y), self.selectionContext(y));
                if (comptime @hasDecl(@TypeOf(renderer.*), "rowMetadata")) renderer.rowMetadata(@intCast(y), row.metadata);
                renderer.beginRow(@intCast(y));
                for (self.cells.items[y * columns_count ..][0..columns_count], 0..) |*cell, x|
                    renderer.drawCell(cell.value(row, @intCast(x), @intCast(y)));
                renderer.endRow(@intCast(y));
            }
            renderer.endFrame(frame);
        }

        fn cursorChanged(previous: Frame, current: Frame) bool {
            return previous.cursor_has_position != current.cursor_has_position or
                previous.cursor_x != current.cursor_x or previous.cursor_y != current.cursor_y or
                previous.cursor_visible != current.cursor_visible or
                previous.cursor_style != current.cursor_style or
                !std.meta.eql(previous.cursor, current.cursor) or
                previous.cursor_columns != current.cursor_columns;
        }

        fn clearImages(self: *RenderSnapshot, allocator: std.mem.Allocator) void {
            for (self.images.items) |image| allocator.free(image.pixels);
            self.images.clearRetainingCapacity();
            self.placements.clearRetainingCapacity();
        }

        fn captureImages(self: *RenderSnapshot, allocator: std.mem.Allocator, terminal: *Terminal) !void {
            // Fraction-only input must not walk placements or copy image pixels.
            if (self.image_generation == terminal.image_generation and self.images_held == terminal.render_held) return;
            self.image_generation = null;
            try self.captureImagesUncached(allocator, terminal);
            // Keep pixel ownership independent of placement invalidation. Text
            // output can move an image without changing its content.
            var index = self.images.items.len;
            while (index > 0) {
                index -= 1;
                if (self.images.items[index].used) continue;
                allocator.free(self.images.orderedRemove(index).pixels);
                for (self.placements.items) |*placement| {
                    if (placement.image_index > index) placement.image_index -= 1;
                }
                self.images_changed = true;
            }
            if (self.placements.items.len != self.previous_placements.items.len) {
                self.images_changed = true;
            } else for (self.placements.items, self.previous_placements.items) |current, previous| {
                if (!std.meta.eql(current, previous)) {
                    self.images_changed = true;
                    break;
                }
            }
            self.image_generation = terminal.image_generation;
            self.images_held = terminal.render_held;
        }

        /// Copies RGBA pixels, or widens raw RGB ones (`rgb`) to opaque RGBA.
        fn ownPixels(allocator: std.mem.Allocator, pixels: []const u8, rgb: bool) ![]u8 {
            if (!rgb) return allocator.dupe(u8, pixels);
            const out = try allocator.alloc(u8, pixels.len / 3 * 4);
            for (0..pixels.len / 3) |i| {
                out[i * 4 ..][0..3].* = pixels[i * 3 ..][0..3].*;
                out[i * 4 + 3] = 255;
            }
            return out;
        }

        fn retainImage(self: *RenderSnapshot, allocator: std.mem.Allocator, source: OwnedImage, rgb: bool) !usize {
            for (self.images.items, 0..) |*image, index| {
                if (image.image_id != source.image_id) continue;
                if (image.generation != source.generation or image.width != source.width or image.height != source.height) {
                    const pixels = try ownPixels(allocator, source.pixels, rgb);
                    allocator.free(image.pixels);
                    image.* = source;
                    image.pixels = pixels;
                    self.images_changed = true;
                }
                image.used = true;
                return index;
            }
            var image = source;
            image.pixels = try ownPixels(allocator, source.pixels, rgb);
            errdefer allocator.free(image.pixels);
            image.used = true;
            try self.images.append(allocator, image);
            self.images_changed = true;
            return self.images.items.len - 1;
        }

        fn captureImagesUncached(self: *RenderSnapshot, allocator: std.mem.Allocator, terminal: *Terminal) !void {
            for (self.images.items) |*image| image.used = false;
            self.previous_placements.clearRetainingCapacity();
            std.mem.swap(std.ArrayList(Placement), &self.placements, &self.previous_placements);
            self.virtual_placements.clearRetainingCapacity();
            errdefer self.clearImages(allocator);
            if (terminal.render_held) {
                // Pixels and placement geometry must come from the same
                // boundary as the text, not the live, partially drawn screen.
                const held = &terminal.held_snapshot;
                for (held.placements.items) |placement| {
                    var owned = placement;
                    owned.image_index = try self.retainImage(allocator, held.images.items[placement.image_index], false);
                    try self.placements.append(allocator, owned);
                }
                return;
            }
            var graphics: vt.GhosttyKittyGraphics = null;
            if (vt.ghostty_terminal_get(terminal.terminal, vt.GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, @ptrCast(&graphics)) != vt.GHOSTTY_SUCCESS or graphics == null) return;
            var iterator: vt.GhosttyKittyGraphicsPlacementIterator = null;
            try check(vt.ghostty_kitty_graphics_placement_iterator_new(null, &iterator));
            defer vt.ghostty_kitty_graphics_placement_iterator_free(iterator);
            try check(vt.ghostty_kitty_graphics_get(graphics, vt.GHOSTTY_KITTY_GRAPHICS_DATA_PLACEMENT_ITERATOR, @ptrCast(&iterator)));
            while (vt.ghostty_kitty_graphics_placement_next(iterator)) {
                var image_id: u32 = 0;
                var virtual = false;
                var z: i32 = 0;
                var x_offset: u32 = 0;
                var y_offset: u32 = 0;
                try check(vt.ghostty_kitty_graphics_placement_get(iterator, vt.GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_IMAGE_ID, &image_id));
                try check(vt.ghostty_kitty_graphics_placement_get(iterator, vt.GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_IS_VIRTUAL, &virtual));
                try check(vt.ghostty_kitty_graphics_placement_get(iterator, vt.GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_Z, &z));
                // Negative-z images must be behind text, but this renderer
                // composites after text.
                if (z < 0) continue;
                _ = vt.ghostty_kitty_graphics_placement_get(iterator, vt.GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_X_OFFSET, &x_offset);
                _ = vt.ghostty_kitty_graphics_placement_get(iterator, vt.GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_Y_OFFSET, &y_offset);
                const handle = vt.ghostty_kitty_graphics_image(graphics, image_id) orelse continue;
                var width: u32 = 0;
                var height: u32 = 0;
                var generation: u64 = 0;
                var format: vt.GhosttyKittyImageFormat = vt.GHOSTTY_KITTY_IMAGE_FORMAT_RGB;
                var pixels = std.mem.zeroes(vt.GhosttyString);
                if (vt.ghostty_kitty_graphics_image_get(handle, vt.GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_WIDTH, &width) != vt.GHOSTTY_SUCCESS or
                    vt.ghostty_kitty_graphics_image_get(handle, vt.GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_HEIGHT, &height) != vt.GHOSTTY_SUCCESS or
                    vt.ghostty_kitty_graphics_image_get(handle, vt.GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_GENERATION, &generation) != vt.GHOSTTY_SUCCESS or
                    vt.ghostty_kitty_graphics_image_get(handle, vt.GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_FORMAT, &format) != vt.GHOSTTY_SUCCESS or
                    vt.ghostty_kitty_graphics_image_get(handle, vt.GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, &pixels) != vt.GHOSTTY_SUCCESS) continue;
                // Raw RGB (f=24) is widened to RGBA when the snapshot copies it.
                const rgb = format == vt.GHOSTTY_KITTY_IMAGE_FORMAT_RGB;
                if (!rgb and format != vt.GHOSTTY_KITTY_IMAGE_FORMAT_RGBA) continue;
                const count = std.math.mul(usize, width, height) catch continue;
                const rgba_bytes = std.math.mul(usize, count, 4) catch continue;
                if (count * @as(usize, if (rgb) 3 else 4) != pixels.len or rgba_bytes > kitty_image_limit or pixels.ptr == null) continue;
                var info: vt.GhosttyKittyGraphicsPlacementRenderInfo = std.mem.zeroes(vt.GhosttyKittyGraphicsPlacementRenderInfo);
                info.size = @sizeOf(vt.GhosttyKittyGraphicsPlacementRenderInfo);
                if (vt.ghostty_kitty_graphics_placement_render_info(iterator, handle, terminal.terminal, &info) != vt.GHOSTTY_SUCCESS) continue;
                if (!virtual and !info.viewport_visible and
                    !(terminal.fractional_scrolling and info.viewport_row == terminal.rows)) continue;
                if (info.source_x > width or info.source_y > height or info.source_width > width - info.source_x or info.source_height > height - info.source_y) continue;
                const image_index = try self.retainImage(allocator, .{
                    .image_id = image_id,
                    .generation = generation,
                    .width = width,
                    .height = height,
                    .pixels = pixels.ptr[0..pixels.len],
                }, rgb);
                if (virtual) {
                    var placement_id: u32 = 0;
                    try check(vt.ghostty_kitty_graphics_placement_get(iterator, vt.GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_PLACEMENT_ID, &placement_id));
                    try self.virtual_placements.append(allocator, .{
                        .image_index = image_index,
                        .image_id = image_id,
                        .placement_id = placement_id,
                        .source_x = info.source_x,
                        .source_y = info.source_y,
                        .source_width = info.source_width,
                        .source_height = info.source_height,
                        .grid_cols = info.grid_cols,
                        .grid_rows = info.grid_rows,
                        .z = z,
                    });
                    continue;
                }
                try self.placements.append(allocator, .{
                    .image_index = image_index,
                    .image_id = image_id,
                    .source_x = info.source_x,
                    .source_y = info.source_y,
                    .source_width = info.source_width,
                    .source_height = info.source_height,
                    .pixel_width = info.pixel_width,
                    .pixel_height = info.pixel_height,
                    .viewport_col = info.viewport_col,
                    .viewport_row = info.viewport_row,
                    .x_offset = x_offset,
                    .y_offset = y_offset,
                    .z = z,
                });
            }
            try self.captureVirtualPlacements(allocator, terminal, self.virtual_placements.items);
            // libghostty's placement iterator is hash ordered, which is not a
            // stable compositing order. Keep equal-z images deterministic too.
            sortPlacements(self.placements.items);
        }

        fn captureVirtualPlacements(self: *RenderSnapshot, allocator: std.mem.Allocator, terminal: *Terminal, virtual_placements: []const VirtualPlacement) !void {
            if (virtual_placements.len == 0) return;
            var width_px: u32 = 0;
            var height_px: u32 = 0;
            try check(vt.ghostty_terminal_get(terminal.terminal, vt.GHOSTTY_TERMINAL_DATA_WIDTH_PX, &width_px));
            try check(vt.ghostty_terminal_get(terminal.terminal, vt.GHOSTTY_TERMINAL_DATA_HEIGHT_PX, &height_px));
            if (terminal.columns == 0 or terminal.rows == 0) return;
            const cell_width = width_px / terminal.columns;
            const cell_height = height_px / terminal.rows;
            if (cell_width == 0 or cell_height == 0) return;

            const column_count = self.columns();
            for (self.rows.items, 0..) |*row, y| {
                var previous: ?struct { image_id: u32, row: u32, col: u32 } = null;
                for (self.cells.items[y * column_count ..][0..column_count], 0..) |*cell, x| {
                    const codepoints = cell.codepoints(row);
                    if (codepoints.len == 0 or codepoints[0] != kitty_unicode_placeholder) {
                        previous = null;
                        continue;
                    }
                    var image_id = colorId(cell.foreground);
                    if (codepoints.len > 3) {
                        const high = kittyDiacriticIndex(codepoints[3]) orelse continue;
                        if (high > std.math.maxInt(u8)) continue;
                        image_id |= high << 24;
                    }
                    const placement_id = if (cell.extension_flags.underline_color_is_default) 0 else colorId(cell.underline_color);
                    const metadata = findVirtualPlacement(virtual_placements, image_id, placement_id) orelse continue;
                    const image_row = if (codepoints.len > 1)
                        kittyDiacriticIndex(codepoints[1]) orelse continue
                    else if (previous) |value| if (value.image_id == image_id) value.row else 0 else 0;
                    const image_col = if (codepoints.len > 2)
                        kittyDiacriticIndex(codepoints[2]) orelse continue
                    else if (previous) |value| if (value.image_id == image_id and value.row == image_row) value.col + 1 else 0 else 0;
                    previous = .{ .image_id = image_id, .row = image_row, .col = image_col };
                    try self.appendVirtualPlacement(allocator, metadata, @intCast(x), @intCast(y), image_col, image_row, cell_width, cell_height);
                }
            }
        }

        fn appendVirtualPlacement(self: *RenderSnapshot, allocator: std.mem.Allocator, metadata: VirtualPlacement, viewport_col: i32, viewport_row: i32, image_col: u32, image_row: u32, cell_width: u32, cell_height: u32) !void {
            if (metadata.grid_cols == 0 or metadata.grid_rows == 0 or metadata.source_width == 0 or metadata.source_height == 0 or
                image_col >= metadata.grid_cols or image_row >= metadata.grid_rows) return;
            const box_width = std.math.mul(u32, metadata.grid_cols, cell_width) catch return;
            const box_height = std.math.mul(u32, metadata.grid_rows, cell_height) catch return;
            const fitted = fitImage(metadata.source_width, metadata.source_height, box_width, box_height);
            const image_left = (box_width - fitted.width) / 2;
            const image_top = (box_height - fitted.height) / 2;
            const cell_left = std.math.mul(u32, image_col, cell_width) catch return;
            const cell_top = std.math.mul(u32, image_row, cell_height) catch return;
            const left = @max(cell_left, image_left);
            const top = @max(cell_top, image_top);
            const right = @min(cell_left + cell_width, image_left + fitted.width);
            const bottom = @min(cell_top + cell_height, image_top + fitted.height);
            if (right <= left or bottom <= top) return;
            const source_left = scaledCoordinate(left - image_left, metadata.source_width, fitted.width);
            const source_top = scaledCoordinate(top - image_top, metadata.source_height, fitted.height);
            const source_right = scaledCoordinate(right - image_left, metadata.source_width, fitted.width);
            const source_bottom = scaledCoordinate(bottom - image_top, metadata.source_height, fitted.height);
            if (source_right <= source_left or source_bottom <= source_top) return;
            try self.placements.append(allocator, .{
                .image_index = metadata.image_index,
                .image_id = metadata.image_id,
                .source_x = metadata.source_x + source_left,
                .source_y = metadata.source_y + source_top,
                .source_width = source_right - source_left,
                .source_height = source_bottom - source_top,
                .pixel_width = right - left,
                .pixel_height = bottom - top,
                .viewport_col = viewport_col,
                .viewport_row = viewport_row,
                .x_offset = left - cell_left,
                .y_offset = top - cell_top,
                .z = metadata.z,
            });
        }

        fn findVirtualPlacement(placements_to_search: []const VirtualPlacement, image_id: u32, placement_id: u32) ?VirtualPlacement {
            for (placements_to_search) |placement| {
                if (placement.image_id == image_id and (placement.placement_id == placement_id or placement_id == 0)) return placement;
            }
            return null;
        }

        fn colorId(color: theme.Color) u32 {
            return (@as(u32, color.red) << 16) | (@as(u32, color.green) << 8) | color.blue;
        }

        fn scaledCoordinate(position: u32, source_size: u32, destination_size: u32) u32 {
            return @intCast((@as(u64, position) * source_size + destination_size / 2) / destination_size);
        }

        fn fitImage(source_width: u32, source_height: u32, box_width: u32, box_height: u32) struct { width: u32, height: u32 } {
            if (@as(u64, source_width) * box_height > @as(u64, source_height) * box_width) return .{
                .width = box_width,
                .height = @intCast(@max(1, (@as(u64, source_height) * box_width + source_width / 2) / source_width)),
            };
            return .{
                .width = @intCast(@max(1, (@as(u64, source_width) * box_height + source_height / 2) / source_height)),
                .height = box_height,
            };
        }

        fn sortPlacements(placements_to_sort: []Placement) void {
            var index: usize = 1;
            while (index < placements_to_sort.len) : (index += 1) {
                var current = index;
                while (current > 0 and placementLessThan(placements_to_sort[current], placements_to_sort[current - 1])) : (current -= 1) {
                    std.mem.swap(Placement, &placements_to_sort[current], &placements_to_sort[current - 1]);
                }
            }
        }

        fn placementLessThan(a: Placement, b: Placement) bool {
            return a.z < b.z or (a.z == b.z and a.image_id < b.image_id);
        }

        fn columns(self: *const RenderSnapshot) usize {
            return if (self.rows.items.len == 0) 0 else self.cells.items.len / self.rows.items.len;
        }

        pub fn replay(self: *const RenderSnapshot, renderer: anytype) void {
            self.replayRows(renderer, false);
        }

        /// Replays only rows replaced by the latest incremental capture. Frame
        /// callbacks are retained so cursor overlays participate in the scene.
        pub fn replayDirty(self: *const RenderSnapshot, renderer: anytype) void {
            self.replayRows(renderer, true);
        }

        fn replayRows(self: *const RenderSnapshot, renderer: anytype, dirty_only: bool) void {
            const frame = self.frame orelse return;
            renderer.beginFrame(frame);
            const column_count = self.columns();
            for (self.rows.items, 0..) |*row, y| {
                if (dirty_only and !row.dirty) continue;
                if (comptime @hasDecl(@TypeOf(renderer.*), "selectionContext"))
                    renderer.selectionContext(@intCast(y), self.selectionContext(y));
                if (comptime @hasDecl(@TypeOf(renderer.*), "rowMetadata"))
                    renderer.rowMetadata(@intCast(y), row.metadata);
                renderer.beginRow(@intCast(y));
                for (self.cells.items[y * column_count ..][0..column_count], 0..) |*cell, x| {
                    renderer.drawCell(cell.value(row, @intCast(x), @intCast(y)));
                }
                renderer.endRow(@intCast(y));
            }
            self.replayImages(renderer);
            renderer.endFrame(frame);
        }

        pub fn replayImages(self: *const RenderSnapshot, renderer: anytype) void {
            for (self.placements.items) |placement| {
                const image = self.images.items[placement.image_index];
                renderer.drawImage(.{
                    .image_id = placement.image_id,
                    .generation = image.generation,
                    .pixels = image.pixels,
                    .width = image.width,
                    .height = image.height,
                    .source_x = placement.source_x,
                    .source_y = placement.source_y,
                    .source_width = placement.source_width,
                    .source_height = placement.source_height,
                    .pixel_width = placement.pixel_width,
                    .pixel_height = placement.pixel_height,
                    .viewport_col = placement.viewport_col,
                    .viewport_row = placement.viewport_row,
                    .x_offset = placement.x_offset,
                    .y_offset = placement.y_offset,
                    .z = placement.z,
                });
            }
        }
    };

    pub const SearchScratch = struct {
        text: std.ArrayList(u8) = .empty,
        starts: std.ArrayList(u32) = .empty,

        pub fn deinit(self: *SearchScratch, allocator: std.mem.Allocator) void {
            self.text.deinit(allocator);
            self.starts.deinit(allocator);
            self.* = .{};
        }
    };

    pub const SearchCache = struct {
        const Row = struct { text_start: usize, wrapped: bool };
        text: std.ArrayList(u8) = .empty,
        starts: std.ArrayList(u32) = .empty,
        rows: std.ArrayList(Row) = .empty,
        scratch: SearchScratch = .{},

        pub fn deinit(self: *SearchCache, allocator: std.mem.Allocator) void {
            self.text.deinit(allocator);
            self.starts.deinit(allocator);
            self.rows.deinit(allocator);
            self.scratch.deinit(allocator);
            self.* = .{};
        }

        pub fn clear(self: *SearchCache, _: std.mem.Allocator) void {
            self.text.clearRetainingCapacity();
            self.starts.clearRetainingCapacity();
            self.rows.clearRetainingCapacity();
        }
    };

    pub const Scrollbar = struct {
        total: u64,
        offset: u64,
        len: u64,
    };

    pub const Link = struct {
        uri: []u8,
        row: u16,
        start_column: u16,
        end_column: u16,
    };

    pub const LinkScratch = struct {
        row: std.ArrayList(u8) = .empty,
        starts: std.ArrayList(usize) = .empty,
        uri: std.ArrayList(u8) = .empty,

        pub fn deinit(self: *LinkScratch, allocator: std.mem.Allocator) void {
            self.row.deinit(allocator);
            self.starts.deinit(allocator);
            self.uri.deinit(allocator);
            self.* = .{};
        }
    };

    /// Borrowed results (including misses) are stable until the next lookup or
    /// deinit. Keep one cache per consumer and use under the terminal's lock.
    pub const LinkCache = struct {
        scratch: LinkScratch = .{},
        key: ?CacheKey = null,
        result: ?Link = null,
        revision: u64 = 0,

        const CacheKey = struct { terminal: vt.GhosttyTerminal, generation: u64, fraction: f64, point: Point };

        pub fn invalidate(self: *LinkCache) void {
            self.key = null;
            self.result = null;
        }

        pub fn deinit(self: *LinkCache, allocator: std.mem.Allocator) void {
            self.scratch.deinit(allocator);
            self.* = .{};
        }

        pub fn lookup(self: *LinkCache, allocator: std.mem.Allocator, terminal: *Terminal, point: Point) !?Link {
            // image_generation also covers feed, geometry, history configuration
            // and integral viewport movement. Fraction-only scrolling is separate.
            const key: CacheKey = .{ .terminal = terminal.terminal, .generation = terminal.image_generation, .fraction = terminal.scroll_fraction, .point = point };
            if (self.key) |previous| if (std.meta.eql(previous, key)) return self.result;
            self.invalidate();
            self.revision +%= 1;
            const result = try terminal.linkAtWithScratch(allocator, &self.scratch, point);
            self.result = result;
            self.key = key;
            return result;
        }
    };

    pub const Key = enum {
        backquote,
        backslash,
        bracket_left,
        bracket_right,
        comma,
        digit_0,
        digit_1,
        digit_2,
        digit_3,
        digit_4,
        digit_5,
        digit_6,
        digit_7,
        digit_8,
        digit_9,
        equal,
        intl_backslash,
        intl_ro,
        intl_yen,
        a,
        b,
        c,
        d,
        e,
        f,
        g,
        h,
        i,
        j,
        k,
        l,
        m,
        n,
        o,
        p,
        q,
        r,
        s,
        t,
        u,
        v,
        w,
        x,
        y,
        z,
        minus,
        period,
        quote,
        semicolon,
        slash,
        alt_left,
        alt_right,
        escape,
        backspace,
        caps_lock,
        context_menu,
        control_left,
        control_right,
        tab,
        enter,
        meta_left,
        meta_right,
        shift_left,
        shift_right,
        space,
        convert,
        kana_mode,
        non_convert,
        insert,
        delete,
        end,
        help,
        home,
        page_down,
        page_up,
        arrow_down,
        arrow_left,
        arrow_right,
        arrow_up,
        num_lock,
        numpad_0,
        numpad_1,
        numpad_2,
        numpad_3,
        numpad_4,
        numpad_5,
        numpad_6,
        numpad_7,
        numpad_8,
        numpad_9,
        numpad_add,
        numpad_decimal,
        numpad_divide,
        numpad_enter,
        numpad_multiply,
        numpad_subtract,
        numpad_separator,
        numpad_up,
        numpad_down,
        numpad_right,
        numpad_left,
        numpad_begin,
        numpad_home,
        numpad_end,
        numpad_insert,
        numpad_delete,
        numpad_page_up,
        numpad_page_down,
        f1,
        f2,
        f3,
        f4,
        f5,
        f6,
        f7,
        f8,
        f9,
        f10,
        f11,
        f12,
        f13,
        f14,
        f15,
        f16,
        f17,
        f18,
        f19,
        f20,
        f21,
        f22,
        f23,
        f24,
        print_screen,
        scroll_lock,
        pause,
        browser_back,
        browser_favorites,
        browser_forward,
        browser_home,
        browser_refresh,
        browser_search,
        browser_stop,
        launch_app_1,
        launch_app_2,
        launch_mail,
        media_play_pause,
        media_select,
        media_stop,
        media_track_next,
        media_track_previous,
        sleep,
        audio_volume_down,
        audio_volume_mute,
        audio_volume_up,
    };

    pub const KeyAction = enum {
        press,
        repeat,
        release,
    };

    pub const Modifier = struct {
        pub const shift: u16 = 1 << 0;
        pub const control: u16 = 1 << 1;
        pub const alt: u16 = 1 << 2;
        pub const super: u16 = 1 << 3;
    };

    pub fn init(columns: u16, rows: u16, terminal_theme: theme.Theme) !Terminal {
        return initWithScrollback(columns, rows, terminal_theme, 10_000);
    }

    pub fn initWithScrollback(columns: u16, rows: u16, terminal_theme: theme.Theme, max_scrollback: u32) !Terminal {
        var terminal: vt.GhosttyTerminal = null;
        try check(vt.ghostty_terminal_new(null, &terminal, columns, rows));
        errdefer vt.ghostty_terminal_free(terminal);
        const scrollback_lines: usize = max_scrollback;
        const scrollback_bytes: usize = scrollback_byte_limit;
        try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &scrollback_bytes));
        try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &scrollback_lines));
        const image_limit: usize = kitty_image_limit;
        const disabled = false;
        try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &image_limit));
        try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_APC_MAX_BYTES_KITTY, &image_limit));
        // Accept inline image data only. External transports can access host
        // files or shared memory named by untrusted terminal output.
        try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_FILE, &disabled));
        try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_TEMP_FILE, null));
        try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_SHARED_MEM, &disabled));

        var render_state: vt.GhosttyRenderState = null;
        try check(vt.ghostty_render_state_new(null, &render_state));
        errdefer vt.ghostty_render_state_free(render_state);

        var row_iterator: vt.GhosttyRenderStateRowIterator = null;
        try check(vt.ghostty_render_state_row_iterator_new(null, &row_iterator));
        errdefer vt.ghostty_render_state_row_iterator_free(row_iterator);

        var row_cells: vt.GhosttyRenderStateRowCells = null;
        try check(vt.ghostty_render_state_row_cells_new(null, &row_cells));
        errdefer vt.ghostty_render_state_row_cells_free(row_cells);

        var key_encoder: vt.GhosttyKeyEncoder = null;
        try check(vt.ghostty_key_encoder_new(null, &key_encoder));
        errdefer vt.ghostty_key_encoder_free(key_encoder);

        var key_event: vt.GhosttyKeyEvent = null;
        try check(vt.ghostty_key_event_new(null, &key_event));
        errdefer vt.ghostty_key_event_free(key_event);

        var mouse_encoder: vt.GhosttyMouseEncoder = null;
        try check(vt.ghostty_mouse_encoder_new(null, &mouse_encoder));
        errdefer vt.ghostty_mouse_encoder_free(mouse_encoder);
        var mouse_event: vt.GhosttyMouseEvent = null;
        try check(vt.ghostty_mouse_event_new(null, &mouse_event));
        errdefer vt.ghostty_mouse_event_free(mouse_event);

        try applyTheme(terminal, terminal_theme);

        return .{
            .terminal = terminal,
            .render_state = render_state,
            .row_iterator = row_iterator,
            .row_cells = row_cells,
            .key_encoder = key_encoder,
            .key_event = key_event,
            .mouse_encoder = mouse_encoder,
            .mouse_event = mouse_event,
            .columns = columns,
            .rows = rows,
        };
    }

    pub fn deinit(self: *Terminal) void {
        self.held_snapshot.deinit(std.heap.c_allocator);
        vt.ghostty_tracked_grid_ref_free(self.selection_anchor);
        vt.ghostty_mouse_event_free(self.mouse_event);
        vt.ghostty_mouse_encoder_free(self.mouse_encoder);
        vt.ghostty_key_event_free(self.key_event);
        vt.ghostty_key_encoder_free(self.key_encoder);
        vt.ghostty_render_state_row_cells_free(self.row_cells);
        vt.ghostty_render_state_row_iterator_free(self.row_iterator);
        vt.ghostty_render_state_free(self.render_state);
        vt.ghostty_terminal_free(self.terminal);
    }

    pub fn setTheme(self: *Terminal, value: theme.Theme) !void {
        try applyTheme(self.terminal, value);
        self.image_generation +%= 1;
    }

    pub fn setIntenseTextStyle(self: *Terminal, value: IntenseTextStyle) void {
        self.intense_text_style = value;
    }

    pub fn setScrollbackSize(self: *Terminal, max_scrollback: u32) !void {
        const scrollback_lines: usize = max_scrollback;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &scrollback_lines));
        self.scroll_fraction = 0;
        self.image_generation +%= 1;
    }

    /// Controls history entering the active area on resize, not column reflow.
    /// This embedder policy survives a full terminal reset (RIS).
    pub fn setResizePullScrollback(self: *Terminal, enabled: bool) !void {
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_RESIZE_PULL_SCROLLBACK, &enabled));
    }

    pub fn resize(self: *Terminal, columns: u16, rows: u16, cell_width: u32, cell_height: u32) !void {
        var restore_offset: ?u64 = null;
        if (rows > self.rows) {
            const viewport = try self.scrollbar();
            if (viewport.offset < viewport.total -| viewport.len and rows > viewport.total - viewport.offset) {
                // Ghostty's row-growth loop checks a pinned viewport before
                // normalizing it for the larger height. Unpin for that loop,
                // then restore the offset within the new viewport bounds.
                restore_offset = viewport.offset;
                try check(vt.ghostty_terminal_scroll_viewport(self.terminal, .{
                    .tag = vt.GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM,
                    .value = .{ .delta = 0 },
                }));
            }
        }
        try check(vt.ghostty_terminal_resize(
            self.terminal,
            columns,
            rows,
            cell_width,
            cell_height,
        ));
        self.columns = columns;
        self.rows = rows;
        self.scroll_fraction = 0;
        self.image_generation +%= 1;
        if (restore_offset) |offset| {
            const viewport = try self.scrollbar();
            const target = @min(offset, viewport.total -| viewport.len);
            self.scrollViewport(-@as(isize, @intCast(viewport.offset - target)));
        }
    }

    pub fn feed(self: *Terminal, bytes: []const u8) void {
        self.image_generation +%= 1;
        // init returns by value; install userdata only once the Terminal has
        // its stable address. The callback runs under the caller's terminal
        // lock and never acquires a host snapshot lock.
        if (!self.render_hold_registered) {
            check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self)) catch unreachable;
            check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_RENDER_HOLD, @as(vt.GhosttyTerminalRenderHoldFn, renderHold))) catch unreachable;
            self.render_hold_registered = true;
        }
        const focus_reporting = self.focusReporting();
        vt.ghostty_terminal_vt_write(self.terminal, bytes.ptr, bytes.len);
        // Screen switches, history clearing and output at the live bottom
        // must not leave a fractional translation on a non-scrollable grid.
        if (self.scroll_fraction != 0) {
            if (self.scrollbar() catch null) |state| {
                if (state.offset >= state.total -| state.len) self.scroll_fraction = 0;
            }
        }
        var shape: vt.GhosttyMouseShape = undefined;
        if (vt.ghostty_terminal_get(self.terminal, vt.GHOSTTY_TERMINAL_DATA_MOUSE_SHAPE, &shape) == vt.GHOSTTY_SUCCESS)
            self.mouse_shape = @fromBackingInt(@intCast(shape));
        if (!focus_reporting and self.focusReporting()) {
            var buffer: [3]u8 = undefined;
            const encoded = self.encodeFocusReport(self.focused, &buffer);
            if (self.write_pty) |callback| callback(self.write_pty_context, encoded);
        }
    }

    pub fn synchronizedOutput(self: *Terminal) bool {
        return self.modeEnabled(vt.ghostty_mode_new(2026, false)) catch false;
    }

    pub fn setSynchronizedOutput(self: *Terminal, enabled: bool) !void {
        var config = vt.GhosttyTerminalModeConfig{
            .mode = vt.ghostty_mode_new(2026, false),
            .value = enabled,
        };
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_MODE, &config));
        // OPT_MODE deliberately does not invoke the render-hold callback.
        // In particular, a watchdog reset must stop replaying the held frame.
        if (!enabled) {
            self.render_held = false;
            self.render_hold_error = null;
        }
    }

    pub fn encodeFocusReport(self: *Terminal, focused: bool, output: []u8) []const u8 {
        if (!self.focusReporting() or output.len < 3) return output[0..0];
        @memcpy(output[0..3], if (focused) "\x1b[I" else "\x1b[O");
        return output[0..3];
    }

    fn focusReporting(self: *Terminal) bool {
        return self.modeEnabled(vt.ghostty_mode_new(1004, false)) catch false;
    }

    pub fn setFocused(self: *Terminal, focused: bool) void {
        if (!focused) self.scrollback_keys = @splat(false);
        if (self.focused == focused) return;
        if (focused) self.program_status.acknowledge();
        self.focused = focused;
        var buffer: [3]u8 = undefined;
        const encoded = self.encodeFocusReport(focused, &buffer);
        if (self.write_pty) |callback| callback(self.write_pty_context, encoded);
    }

    pub fn setVisible(self: *Terminal, visible: bool) void {
        if (self.visible == visible) return;
        self.visible = visible;
        if (!(self.modeEnabled(vt.ghostty_mode_new(2033, false)) catch return)) return;
        const callback = self.write_pty orelse return;
        callback(self.write_pty_context, if (visible) "\x1b[?999;1n" else "\x1b[?999;2n");
    }

    fn modeEnabled(self: *Terminal, mode: vt.GhosttyMode) !bool {
        var config = vt.GhosttyTerminalModeConfig{
            .mode = mode,
            .value = false,
        };
        try check(vt.ghostty_terminal_get(self.terminal, vt.GHOSTTY_TERMINAL_DATA_MODE, &config));
        return config.value;
    }

    pub fn scrollbar(self: *Terminal) !Scrollbar {
        var state = std.mem.zeroes(vt.GhosttyTerminalScrollbar);
        try check(vt.ghostty_terminal_get(self.terminal, vt.GHOSTTY_TERMINAL_DATA_SCROLLBAR, &state));
        return .{
            .total = state.total,
            .offset = state.offset,
            .len = state.len,
        };
    }

    pub fn compressionActivity(self: *Terminal) !u64 {
        var activity: u64 = undefined;
        try check(vt.ghostty_terminal_compression_activity(self.terminal, &activity));
        return activity;
    }

    /// Returns whether another bounded step is needed. Unsupported hosts and
    /// completed passes both stop; no borrowed terminal data may be used here.
    pub fn compressIncremental(self: *Terminal) !bool {
        var result: vt.GhosttyTerminalCompressionResult = undefined;
        try check(vt.ghostty_terminal_compress(self.terminal, vt.GHOSTTY_TERMINAL_COMPRESSION_MODE_INCREMENTAL, &result));
        return result == vt.GHOSTTY_TERMINAL_COMPRESSION_RESULT_PENDING;
    }

    pub fn scrollViewport(self: *Terminal, delta: isize) void {
        self.scroll_fraction = 0;
        self.image_generation +%= 1;
        check(vt.ghostty_terminal_scroll_viewport(self.terminal, .{
            .tag = vt.GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA,
            .value = .{ .delta = delta },
        })) catch unreachable;
    }

    /// One persistent bottom row avoids resizing snapshot storage on every
    /// transition between fractional and aligned positions.
    pub fn setFractionalScrolling(self: *Terminal, enabled: bool) !void {
        const overscan = vt.GhosttyRenderStateOverscan{ .above = 0, .below = @intFromBool(enabled) };
        try check(vt.ghostty_render_state_set(self.render_state, vt.GHOSTTY_RENDER_STATE_OPT_OVERSCAN, &overscan));
        self.fractional_scrolling = enabled;
        self.scroll_fraction = 0;
    }

    fn renderRowCount(self: *const Terminal) usize {
        return @as(usize, self.rows) + @intFromBool(self.fractional_scrolling);
    }

    pub fn scrollViewportFractional(self: *Terminal, delta: f64) !bool {
        if (!self.fractional_scrolling or delta == 0) return false;
        const state = try self.scrollbar();
        const bottom = state.total -| state.len;
        const position = std.math.clamp(self.scroll_fraction + delta, -@as(f64, @floatFromInt(state.offset)), @as(f64, @floatFromInt(bottom -| state.offset)));
        const rows: isize = @intFromFloat(@floor(position));
        const fraction = position - @floor(position);
        const changed = rows != 0 or fraction != self.scroll_fraction;
        if (rows != 0) {
            self.scrollViewport(rows);
        }
        self.scroll_fraction = fraction;
        return changed;
    }

    /// Shift-navigation belongs to history only on the primary screen. Keep
    /// ownership through modifier/screen changes so applications never receive
    /// a release for a press we consumed (or lose one we forwarded).
    pub fn handleScrollbackKey(self: *Terminal, key: Key, action: KeyAction, modifiers: u16) !bool {
        const index: usize = switch (key) {
            .page_up => 0,
            .page_down => 1,
            .home => 2,
            .end => 3,
            else => return false,
        };
        const owned = self.scrollback_keys[index];
        if (action == .release) {
            self.scrollback_keys[index] = false;
            return owned;
        }
        if (action == .repeat and !owned) return false;
        var screen: vt.GhosttyTerminalScreen = undefined;
        try check(vt.ghostty_terminal_get(self.terminal, vt.GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen));
        if (modifiers != 1 or screen != vt.GHOSTTY_TERMINAL_SCREEN_PRIMARY) return owned;
        self.scrollback_keys[index] = true;
        const state = try self.scrollbar();
        const distance = switch (key) {
            .home => state.offset,
            .end => state.total -| state.len -| state.offset,
            else => state.len,
        };
        const delta: isize = @intCast(@min(distance, std.math.maxInt(isize)));
        self.scrollViewport(if (key == .page_up or key == .home) -delta else delta);
        return true;
    }

    pub fn scrollToBottom(self: *Terminal) !bool {
        const state = try self.scrollbar();
        const bottom = state.total -| state.len;
        if (state.offset >= bottom) {
            const changed = self.scroll_fraction != 0;
            self.scroll_fraction = 0;
            return changed;
        }
        self.scrollViewport(@intCast(@min(bottom - state.offset, std.math.maxInt(isize))));
        return true;
    }

    pub fn navigatePrompt(self: *Terminal, forward: bool) !bool {
        const state = try self.scrollbar();
        const limit = state.total -| state.len;
        var target: ?u64 = null;
        var row_index: u64 = 0;
        while (row_index < state.total) : (row_index += 1) {
            if (!try self.isPrimaryPromptRow(@intCast(row_index))) continue;
            if (forward) {
                if (row_index > state.offset) {
                    target = row_index;
                    break;
                }
            } else if (row_index < state.offset) {
                target = row_index;
            }
        }
        const destination = @min(target orelse return false, limit);
        const delta: isize = if (destination >= state.offset)
            @intCast(destination - state.offset)
        else
            -@as(isize, @intCast(state.offset - destination));
        self.scrollViewport(delta);
        return true;
    }

    pub fn lastCommandOutputAlloc(self: *Terminal, allocator: std.mem.Allocator) !?[]u8 {
        const total = try self.totalRows();
        var latest_prompt: ?u32 = null;
        var previous_prompt: ?u32 = null;
        var row_index: usize = 0;
        while (row_index < total) : (row_index += 1) {
            if (!try self.isPrimaryPromptRow(@intCast(row_index))) continue;
            previous_prompt = latest_prompt;
            latest_prompt = @intCast(row_index);
        }
        var owner_prompt = latest_prompt orelse return null;
        var output_ref = try self.findOutputInRows(owner_prompt, @intCast(total));
        if (output_ref == null) {
            owner_prompt = previous_prompt orelse return null;
            output_ref = try self.findOutputInRows(owner_prompt, latest_prompt.?);
        }
        const reference = output_ref orelse return null;

        var selection = std.mem.zeroes(vt.GhosttySelection);
        const selected = vt.ghostty_terminal_select_output(self.terminal, &reference, &selection);
        if (selected == vt.GHOSTTY_NO_VALUE) return null;
        try check(selected);
        var selection_start = std.mem.zeroes(vt.GhosttyPointCoordinate);
        try check(vt.ghostty_terminal_point_from_grid_ref(self.terminal, &selection.start, vt.GHOSTTY_POINT_TAG_SCREEN, &selection_start));
        if (selection_start.y < owner_prompt) return null;
        return try self.formatSelectionAlloc(allocator, &selection, false);
    }

    pub fn totalRows(self: *Terminal) !usize {
        var total: usize = 0;
        try check(vt.ghostty_terminal_get(self.terminal, vt.GHOSTTY_TERMINAL_DATA_TOTAL_ROWS, &total));
        return total;
    }

    fn screenGridRef(self: *Terminal, x: u16, y: u32) !vt.GhosttyGridRef {
        var reference = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, .{
            .tag = vt.GHOSTTY_POINT_TAG_SCREEN,
            .value = .{ .coordinate = .{ .x = x, .y = y } },
        }, &reference));
        return reference;
    }

    fn isPrimaryPromptRow(self: *Terminal, y: u32) !bool {
        var reference = try self.screenGridRef(0, y);
        var row = std.mem.zeroes(vt.GhosttyRow);
        try check(vt.ghostty_grid_ref_row(&reference, &row));
        var semantic: vt.GhosttyRowSemanticPrompt = vt.GHOSTTY_ROW_SEMANTIC_NONE;
        try check(vt.ghostty_row_get(row, vt.GHOSTTY_ROW_DATA_SEMANTIC_PROMPT, &semantic));
        return semantic == vt.GHOSTTY_ROW_SEMANTIC_PROMPT;
    }

    fn findOutputInRows(self: *Terminal, start: u32, end: u32) !?vt.GhosttyGridRef {
        var row = end;
        while (row > start) {
            row -= 1;
            var column: usize = self.columns;
            while (column > 0) {
                column -= 1;
                var reference = std.mem.zeroes(vt.GhosttyGridRef);
                const resolved = vt.ghostty_terminal_grid_ref(self.terminal, .{
                    .tag = vt.GHOSTTY_POINT_TAG_SCREEN,
                    .value = .{ .coordinate = .{ .x = @intCast(column), .y = row } },
                }, &reference);
                if (resolved == vt.GHOSTTY_INVALID_VALUE) continue;
                try check(resolved);
                var cell = std.mem.zeroes(vt.GhosttyCell);
                try check(vt.ghostty_grid_ref_cell(&reference, &cell));
                var semantic: vt.GhosttyCellSemanticContent = vt.GHOSTTY_CELL_SEMANTIC_OUTPUT;
                var has_text = false;
                try check(vt.ghostty_cell_get(cell, vt.GHOSTTY_CELL_DATA_SEMANTIC_CONTENT, &semantic));
                try check(vt.ghostty_cell_get(cell, vt.GHOSTTY_CELL_DATA_HAS_TEXT, &has_text));
                if (semantic == vt.GHOSTTY_CELL_SEMANTIC_OUTPUT and has_text) return reference;
            }
        }
        return null;
    }

    /// Appends byte-exact UTF-8 matches in one screen row. Kept row-at-a-time so
    /// callers can bound terminal lock time and continue processing PTY output.
    pub fn searchRow(self: *Terminal, allocator: std.mem.Allocator, scratch: *SearchScratch, row_index: u32, query: []const u8, output: *std.ArrayList(SearchMatch)) !void {
        if (query.len == 0) return;
        _ = try self.reconstructSearchRow(allocator, scratch, row_index);
        try searchCachedRow(allocator, scratch, row_index, query, output);
    }

    /// Searches a row whose UTF-8 text and byte-to-column map are retained for
    /// subsequent queries. Callers must clear the cache when grid text changes.
    pub fn searchRowCached(self: *Terminal, allocator: std.mem.Allocator, cache: *SearchCache, row_index: u32, query: []const u8, output: *std.ArrayList(SearchMatch)) !void {
        if (query.len == 0) return;
        // Scans are sequential, so a missing row is always appended once.
        if (cache.rows.items.len <= row_index) {
            const wrapped = try self.reconstructSearchRow(allocator, &cache.scratch, row_index);
            const text_start = cache.text.items.len;
            try cache.text.ensureUnusedCapacity(allocator, cache.scratch.text.items.len);
            try cache.starts.ensureUnusedCapacity(allocator, cache.scratch.starts.items.len);
            try cache.rows.ensureUnusedCapacity(allocator, 1);
            cache.text.appendSliceAssumeCapacity(cache.scratch.text.items);
            cache.starts.appendSliceAssumeCapacity(cache.scratch.starts.items);
            cache.rows.appendAssumeCapacity(.{ .text_start = text_start, .wrapped = wrapped });
        }
        const next_row: usize = @as(usize, row_index) + 1;
        if (cache.rows.items[row_index].wrapped and next_row < self.totalRows() catch return) return;
        var first_row = row_index;
        while (first_row > 0 and cache.rows.items[first_row - 1].wrapped) first_row -= 1;
        try searchLogicalRows(allocator, cache, self.columns, first_row, row_index, query, output);
    }

    fn reconstructSearchRow(self: *Terminal, allocator: std.mem.Allocator, scratch: *SearchScratch, row_index: u32) !bool {
        scratch.text.clearRetainingCapacity();
        scratch.starts.clearRetainingCapacity();
        try scratch.starts.ensureTotalCapacity(allocator, @as(usize, self.columns) + 1);
        scratch.starts.items.len = @as(usize, self.columns) + 1;
        const starts = scratch.starts.items;
        var x: u16 = 0;
        while (x < self.columns) : (x += 1) {
            starts[x] = @intCast(scratch.text.items.len);
            var reference = std.mem.zeroes(vt.GhosttyGridRef);
            try check(vt.ghostty_terminal_grid_ref(self.terminal, .{ .tag = vt.GHOSTTY_POINT_TAG_SCREEN, .value = .{ .coordinate = .{ .x = x, .y = row_index } } }, &reference));
            var cell: vt.GhosttyCell = 0;
            try check(vt.ghostty_grid_ref_cell(&reference, &cell));
            var wide: vt.GhosttyCellWide = vt.GHOSTTY_CELL_WIDE_NARROW;
            try check(vt.ghostty_cell_get(cell, vt.GHOSTTY_CELL_DATA_WIDE, &wide));
            if (wide == vt.GHOSTTY_CELL_WIDE_SPACER_TAIL) {
                // A trailing column is not text. Put its boundary inside the
                // preceding UTF-8 glyph so whole-glyph matches span both cells.
                starts[x] = @intCast(scratch.text.items.len -| 1);
                continue;
            }
            if (wide == vt.GHOSTTY_CELL_WIDE_SPACER_HEAD) continue;
            var codepoints: [16]u32 = undefined;
            var count: usize = 0;
            const result = vt.ghostty_grid_ref_graphemes(&reference, &codepoints, codepoints.len, &count);
            if (result == vt.GHOSTTY_OUT_OF_SPACE) continue;
            try check(result);
            if (count == 0) {
                try scratch.text.append(allocator, ' ');
            } else {
                for (codepoints[0..count]) |cp| {
                    var encoded: [4]u8 = undefined;
                    const scalar = std.math.cast(u21, cp) orelse continue;
                    const len = try std.unicode.utf8Encode(scalar, &encoded);
                    try scratch.text.appendSlice(allocator, encoded[0..len]);
                }
            }
        }
        starts[self.columns] = @intCast(scratch.text.items.len);
        var reference = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, .{ .tag = vt.GHOSTTY_POINT_TAG_SCREEN, .value = .{ .coordinate = .{ .x = 0, .y = row_index } } }, &reference));
        var row: vt.GhosttyRow = 0;
        try check(vt.ghostty_grid_ref_row(&reference, &row));
        var wrapped = false;
        try check(vt.ghostty_row_get(row, vt.GHOSTTY_ROW_DATA_WRAP, &wrapped));
        return wrapped;
    }

    fn searchCachedRow(allocator: std.mem.Allocator, scratch: *const SearchScratch, row_index: u32, query: []const u8, output: *std.ArrayList(SearchMatch)) !void {
        try searchRowText(allocator, scratch.text.items, scratch.starts.items, row_index, query, output);
    }

    fn searchRowText(allocator: std.mem.Allocator, text: []const u8, starts: []const u32, row_index: u32, query: []const u8, output: *std.ArrayList(SearchMatch)) !void {
        var from: usize = 0;
        const sensitive = hasUppercaseAscii(query);
        while (indexOfSmartCase(text, from, query, sensitive)) |at| {
            const finish = at + query.len;
            const start_column = searchStartColumn(starts[0 .. starts.len - 1], @intCast(at));
            const end_column = searchEndColumn(starts, @intCast(finish));
            try insertSearchMatch(allocator, output, .{ .row = row_index, .start = start_column, .end = @max(end_column, start_column + 1) });
            from = at + @max(query.len, 1);
        }
    }

    fn searchLogicalRows(allocator: std.mem.Allocator, cache: *const SearchCache, columns: u16, first_row: u32, last_row: u32, query: []const u8, output: *std.ArrayList(SearchMatch)) !void {
        const text_start = cache.rows.items[first_row].text_start;
        const text_end = if (@as(usize, last_row) + 1 < cache.rows.items.len) cache.rows.items[last_row + 1].text_start else cache.text.items.len;
        const sensitive = hasUppercaseAscii(query);
        var from = text_start;
        while (indexOfSmartCase(cache.text.items[0..text_end], from, query, sensitive)) |at| {
            if (at < text_start) {
                from = at + @max(query.len, 1);
                continue;
            }
            const finish = at + query.len;
            var row = first_row;
            while (row <= last_row) : (row += 1) {
                const row_start = cache.rows.items[row].text_start;
                const row_end = if (@as(usize, row) + 1 < cache.rows.items.len) cache.rows.items[row + 1].text_start else cache.text.items.len;
                const segment_start = @max(at, row_start);
                const segment_end = @min(finish, row_end);
                if (segment_start < segment_end) {
                    const starts_per_row = @as(usize, columns) + 1;
                    const starts = cache.starts.items[@as(usize, row) * starts_per_row ..][0..starts_per_row];
                    const start_column = searchStartColumn(starts[0 .. starts.len - 1], @intCast(segment_start - row_start));
                    const end_column = searchEndColumn(starts, @intCast(segment_end - row_start));
                    try insertSearchMatch(allocator, output, .{ .row = row, .start = start_column, .end = @max(end_column, start_column + 1) });
                }
            }
            from = at + @max(query.len, 1);
        }
    }

    fn hasUppercaseAscii(query: []const u8) bool {
        for (query) |byte| if (std.ascii.isUpper(byte)) return true;
        return false;
    }

    fn indexOfSmartCase(text: []const u8, from: usize, query: []const u8, sensitive: bool) ?usize {
        if (sensitive) return std.mem.indexOfPos(u8, text, from, query);
        if (query.len == 0 or from > text.len) return null;
        var at = from;
        while (at + query.len <= text.len) : (at += 1) {
            var equal = true;
            for (text[at..][0..query.len], query) |actual, expected| {
                if (std.ascii.toLower(actual) != std.ascii.toLower(expected)) {
                    equal = false;
                    break;
                }
            }
            if (equal) return at;
        }
        return null;
    }

    fn insertSearchMatch(allocator: std.mem.Allocator, output: *std.ArrayList(SearchMatch), value: SearchMatch) !void {
        var index = output.items.len;
        while (index > 0) {
            const previous = output.items[index - 1];
            if (previous.row < value.row or previous.row == value.row and previous.start <= value.start) break;
            index -= 1;
        }
        try output.insert(allocator, index, value);
    }

    fn searchStartColumn(starts: []const u32, offset: u32) u16 {
        var low: usize = 0;
        var high = starts.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (starts[middle] <= offset) low = middle + 1 else high = middle;
        }
        return @intCast(low -| 1);
    }

    fn searchEndColumn(starts: []const u32, offset: u32) u16 {
        var low: usize = 0;
        var high = starts.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (starts[middle] < offset) low = middle + 1 else high = middle;
        }
        return @intCast(low);
    }

    pub fn encodePasteAlloc(self: *Terminal, allocator: std.mem.Allocator, data: []u8) ![]u8 {
        const bracketed = try self.modeEnabled(vt.ghostty_mode_new(2004, false));

        var required = try std.math.add(usize, data.len, 12);
        var encoded = try allocator.alloc(u8, required);
        errdefer allocator.free(encoded);
        const result = vt.ghostty_paste_encode(data.ptr, data.len, bracketed, encoded.ptr, encoded.len, &required);
        if (result == vt.GHOSTTY_OUT_OF_SPACE) {
            encoded = try allocator.realloc(encoded, required);
            try check(vt.ghostty_paste_encode(data.ptr, data.len, bracketed, encoded.ptr, encoded.len, &required));
        } else {
            try check(result);
        }
        return allocator.realloc(encoded, required);
    }

    pub fn linkAtAlloc(self: *Terminal, allocator: std.mem.Allocator, point: Point) !?Link {
        var scratch = LinkScratch{};
        defer scratch.deinit(allocator);
        return self.linkAtAllocWithScratch(allocator, allocator, &scratch, point);
    }

    pub fn linkHintsAlloc(self: *Terminal, allocator: std.mem.Allocator) ![]hint.Candidate {
        var candidates: std.ArrayList(hint.Candidate) = .empty;
        errdefer {
            for (candidates.items) |candidate| allocator.free(candidate.target);
            candidates.deinit(allocator);
        }
        var scratch = LinkScratch{};
        defer scratch.deinit(allocator);
        const visible_rows = @as(usize, self.rows) + @intFromBool(self.scroll_fraction > 0);
        for (0..visible_rows) |row_index| {
            const row: u16 = @intCast(row_index);
            var column: u16 = 0;
            while (column < self.columns) {
                const found = try self.linkAtAllocWithScratch(allocator, allocator, &scratch, .{ .x = column, .y = row });
                if (found) |value| {
                    try candidates.append(allocator, .{
                        .target = value.uri,
                        .row = row,
                        .start_column = value.start_column,
                        .end_column = value.end_column,
                    });
                    column = @max(column + 1, value.end_column);
                } else column += 1;
            }
        }
        hint.assignLabels(candidates.items);
        return candidates.toOwnedSlice(allocator);
    }

    pub fn linkAtAllocWithScratch(
        self: *Terminal,
        output_allocator: std.mem.Allocator,
        scratch_allocator: std.mem.Allocator,
        scratch: *LinkScratch,
        point: Point,
    ) !?Link {
        var found = try self.linkAtWithScratch(scratch_allocator, scratch, point) orelse return null;
        found.uri = try output_allocator.dupe(u8, found.uri);
        return found;
    }

    /// URI storage is scratch-owned and NUL terminated outside the returned
    /// slice, so native tooltip/opening APIs need no temporary string copy.
    pub fn linkAtWithScratch(self: *Terminal, scratch_allocator: std.mem.Allocator, scratch: *LinkScratch, point: Point) !?Link {
        if (point.x >= self.columns or point.y > self.rows or
            (point.y == self.rows and self.scroll_fraction == 0)) return null;
        var reference = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, viewportPoint(point), &reference));
        var required: usize = 0;
        const status = vt.ghostty_grid_ref_hyperlink_uri(&reference, null, 0, &required);
        if (status != vt.GHOSTTY_OUT_OF_SPACE) try check(status);
        if (required > 0) {
            try scratch.uri.resize(scratch_allocator, required + 1);
            try check(vt.ghostty_grid_ref_hyperlink_uri(&reference, scratch.uri.items.ptr, required, &required));
            scratch.uri.items[required] = 0;
            const uri = scratch.uri.items[0..required];
            if (!link.hasAllowedScheme(uri)) {
                return null;
            }
            var start = point.x;
            while (start > 0 and try self.cellHasHyperlink(start - 1, point.y, uri)) start -= 1;
            var end = point.x + 1;
            while (end < self.columns and try self.cellHasHyperlink(end, point.y, uri)) end += 1;
            return .{ .uri = uri, .row = point.y, .start_column = start, .end_column = end };
        }

        scratch.row.clearRetainingCapacity();
        try scratch.starts.resize(scratch_allocator, @as(usize, self.columns) + 1);
        const starts = scratch.starts.items;
        var column: u16 = 0;
        while (column < self.columns) : (column += 1) {
            starts[column] = scratch.row.items.len;
            try self.appendCellText(scratch_allocator, &scratch.row, column, point.y);
        }
        starts[self.columns] = scratch.row.items.len;
        const offset = starts[point.x];
        const match = link.detectAt(scratch.row.items, offset) orelse return null;
        var start_column: u16 = 0;
        while (start_column < self.columns and starts[start_column + 1] <= match.start) start_column += 1;
        var end_column = start_column;
        while (end_column < self.columns and starts[end_column] < match.end) end_column += 1;
        try scratch.uri.resize(scratch_allocator, match.end - match.start + 1);
        @memcpy(scratch.uri.items[0 .. match.end - match.start], scratch.row.items[match.start..match.end]);
        scratch.uri.items[scratch.uri.items.len - 1] = 0;
        return .{
            .uri = scratch.uri.items[0 .. scratch.uri.items.len - 1],
            .row = point.y,
            .start_column = start_column,
            .end_column = end_column,
        };
    }

    fn cellHasHyperlink(self: *Terminal, x: u16, y: u16, uri: []const u8) !bool {
        var reference = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, viewportPoint(.{ .x = x, .y = y }), &reference));
        var required: usize = 0;
        const result = vt.ghostty_grid_ref_hyperlink_uri(&reference, null, 0, &required);
        if (result != vt.GHOSTTY_OUT_OF_SPACE or required != uri.len) return false;
        var buffer: [4096]u8 = undefined;
        if (required > buffer.len) return false;
        try check(vt.ghostty_grid_ref_hyperlink_uri(&reference, &buffer, buffer.len, &required));
        return std.mem.eql(u8, uri, buffer[0..required]);
    }

    fn appendCellText(self: *Terminal, allocator: std.mem.Allocator, row: *std.ArrayList(u8), x: u16, y: u16) !void {
        var reference = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, viewportPoint(.{ .x = x, .y = y }), &reference));
        var codepoints: [16]u32 = undefined;
        var count: usize = 0;
        const result = vt.ghostty_grid_ref_graphemes(&reference, &codepoints, codepoints.len, &count);
        if (result == vt.GHOSTTY_OUT_OF_SPACE) return;
        try check(result);
        if (count == 0) {
            try row.append(allocator, ' ');
            return;
        }
        for (codepoints[0..count]) |codepoint| {
            var encoded: [4]u8 = undefined;
            const scalar = std.math.cast(u21, codepoint) orelse continue;
            const length = try std.unicode.utf8Encode(scalar, &encoded);
            try row.appendSlice(allocator, encoded[0..length]);
        }
    }

    pub fn setTitleChanged(self: *Terminal, callback: TitleChanged, context: ?*anyopaque) !void {
        self.title_changed = callback;
        self.title_context = context;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, @as(vt.GhosttyTerminalTitleChangedFn, titleChanged)));
    }

    /// Runs synchronously during feed after RIS, not DECSTR. The host already
    /// holds its terminal lock; the callback must not acquire it again.
    pub fn setReset(self: *Terminal, callback: Reset, context: ?*anyopaque) !void {
        self.reset_callback = callback;
        self.reset_context = context;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_RESET, @as(vt.GhosttyTerminalResetFn, reset)));
    }

    pub fn setWritePty(self: *Terminal, callback: WritePty, context: ?*anyopaque) !void {
        self.write_pty = callback;
        self.write_pty_context = context;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_WRITE_PTY, @as(vt.GhosttyTerminalWritePtyFn, writePty)));
    }

    pub fn setBell(self: *Terminal, callback: Bell, context: ?*anyopaque) !void {
        self.bell_callback = callback;
        self.bell_context = context;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_BELL, @as(vt.GhosttyTerminalBellFn, bell)));
    }

    pub fn setClipboardWrite(self: *Terminal, callback: ClipboardWrite, context: ?*anyopaque) !void {
        self.clipboard_write = callback;
        self.clipboard_context = context;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, @as(vt.GhosttyTerminalClipboardWriteFn, clipboardWrite)));
    }

    pub fn setDesktopNotification(self: *Terminal, callback: DesktopNotification, context: ?*anyopaque) !void {
        self.desktop_notification = callback;
        self.desktop_notification_context = context;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_DESKTOP_NOTIFICATION, @as(vt.GhosttyTerminalDesktopNotificationFn, desktopNotification)));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, @as(vt.GhosttyTerminalSemanticPromptFn, semanticPrompt)));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_RESET, @as(vt.GhosttyTerminalResetFn, reset)));
    }

    pub fn setCommandNotifications(self: *Terminal, enabled: bool) void {
        self.command_notifications.setEnabled(enabled);
    }

    pub fn resetCommandLifecycle(self: *Terminal) void {
        self.command_notifications.reset();
    }

    fn commandEvent(self: *Terminal, kind: vt.GhosttySemanticPromptKind, primary: bool, exit_code: ?i32, now_ms: i64) void {
        switch (kind) {
            vt.GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START => self.command_notifications.start(now_ms),
            vt.GHOSTTY_SEMANTIC_PROMPT_COMMAND_END => {
                if (!self.command_notifications.finish(now_ms, self.focused)) return;
                const callback = self.desktop_notification orelse return;
                var buffer: [80]u8 = undefined;
                const body = if (exit_code) |code|
                    std.fmt.bufPrint(&buffer, "Command finished with exit status {d}.", .{code}) catch unreachable
                else
                    "Command finished (exit status unavailable).";
                callback(self.desktop_notification_context, "Command completed", body);
            },
            vt.GHOSTTY_SEMANTIC_PROMPT_PROMPT_START => if (primary) {
                // A new primary prompt abandons a command whose D was lost.
                self.resetCommandLifecycle();
            },
            vt.GHOSTTY_SEMANTIC_PROMPT_INPUT_START => self.resetCommandLifecycle(),
            else => {},
        }
    }

    pub fn setProgressReport(self: *Terminal, callback: ProgressReport, context: ?*anyopaque) !void {
        self.progress_report = callback;
        self.progress_report_context = context;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_PROGRESS_REPORT, @as(vt.GhosttyTerminalProgressReportFn, progressReport)));
    }

    /// Register only after the host consumes the owned store. Registration
    /// advertises support. RIS arrives as a root clear through this callback.
    pub fn enableProgramStatus(self: *Terminal) !void {
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_USERDATA, self));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, @as(vt.GhosttyTerminalSemanticPromptFn, semanticPrompt)));
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS, @as(vt.GhosttyTerminalProgramStatusFn, programStatus)));
    }

    pub fn pwdAlloc(self: *Terminal, allocator: std.mem.Allocator) !?[]u8 {
        var pwd = std.mem.zeroes(vt.GhosttyString);
        try check(vt.ghostty_terminal_get(self.terminal, vt.GHOSTTY_TERMINAL_DATA_PWD, &pwd));
        if (pwd.len == 0) return null;
        if (pwd.ptr == null) return error.LibGhosttyFailure;
        return @as(?[]u8, try allocator.dupe(u8, pwd.ptr[0..pwd.len]));
    }

    pub fn renderViewport(self: *Terminal, renderer: anytype) !void {
        try self.renderViewportInternal(renderer, null);
    }

    /// Capture live state only outside a hold; otherwise replay the RenderState
    /// captured at hold-begin. Consume dirty flags after a successful pass.
    fn renderViewportInternal(self: *Terminal, renderer: anytype, previous_frame: ?Frame) !void {
        if (self.render_held) {
            if (self.render_hold_error) |err| return err;
        } else {
            try check(vt.ghostty_render_state_update(self.render_state, self.terminal));
        }

        var dirty: vt.GhosttyRenderStateDirty = vt.GHOSTTY_RENDER_STATE_DIRTY_FULL;
        try check(vt.ghostty_render_state_get(self.render_state, vt.GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty));
        const dirty_only = previous_frame != null;

        var colors = std.mem.zeroes(vt.GhosttyRenderStateColors);
        colors.size = @sizeOf(vt.GhosttyRenderStateColors);
        try check(vt.ghostty_render_state_get(self.render_state, vt.GHOSTTY_RENDER_STATE_DATA_COLORS, &colors));
        var cursor_visible = false;
        var cursor_has_position = false;
        var cursor_x: u16 = 0;
        var cursor_y: u16 = 0;
        var cursor_wide_tail = false;
        var cursor_visual_style: vt.GhosttyCursorStyle = vt.GHOSTTY_CURSOR_STYLE_BLOCK;
        try check(vt.ghostty_render_state_get(
            self.render_state,
            vt.GHOSTTY_RENDER_STATE_DATA_CURSOR_VISUAL_STYLE,
            &cursor_visual_style,
        ));
        try check(vt.ghostty_render_state_get(self.render_state, vt.GHOSTTY_RENDER_STATE_DATA_CURSOR_VISIBLE, &cursor_visible));
        try check(vt.ghostty_render_state_get(self.render_state, vt.GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_HAS_VALUE, &cursor_has_position));
        if (cursor_has_position) {
            try check(vt.ghostty_render_state_get(self.render_state, vt.GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_X, &cursor_x));
            try check(vt.ghostty_render_state_get(self.render_state, vt.GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_Y, &cursor_y));
            try check(vt.ghostty_render_state_get(self.render_state, vt.GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_WIDE_TAIL, &cursor_wide_tail));
            if (cursor_wide_tail and cursor_x > 0) cursor_x -= 1;
        }
        const frame = Frame{
            .foreground = fromGhostty(colors.foreground),
            .background = fromGhostty(colors.background),
            .cursor = fromGhostty(if (colors.cursor_has_value) colors.cursor else colors.foreground),
            .cursor_style = switch (cursor_visual_style) {
                vt.GHOSTTY_CURSOR_STYLE_BAR => .bar,
                vt.GHOSTTY_CURSOR_STYLE_UNDERLINE => .underline,
                vt.GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW => .hollow,
                else => .block,
            },
            .cursor_visible = cursor_visible and cursor_has_position,
            .cursor_has_position = cursor_has_position,
            .cursor_x = cursor_x,
            .cursor_y = cursor_y,
            .cursor_columns = if (cursor_wide_tail) 2 else 1,
            .intense_text_style = self.intense_text_style,
            .mouse_shape = self.mouse_shape,
            .scroll_offset = if (self.render_held)
                if (self.held_snapshot.frame) |held| held.scroll_offset else 0
            else
                @floatCast(self.scroll_fraction),
            .viewport_rows = self.rows,
        };
        renderer.beginFrame(frame);
        const global_appearance_changed = if (previous_frame) |previous|
            !std.meta.eql(previous.foreground, frame.foreground) or
                !std.meta.eql(previous.background, frame.background) or
                previous.intense_text_style != frame.intense_text_style
        else
            true;
        if (dirty_only and dirty == vt.GHOSTTY_RENDER_STATE_DIRTY_FALSE and !global_appearance_changed) {
            renderer.endFrame(frame);
            return;
        }
        if (global_appearance_changed) dirty = vt.GHOSTTY_RENDER_STATE_DIRTY_FULL;

        try check(vt.ghostty_render_state_get(
            self.render_state,
            vt.GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR,
            @ptrCast(&self.row_iterator),
        ));
        var row_index: usize = 0;
        while (vt.ghostty_render_state_row_iterator_next(self.row_iterator)) : (row_index += 1) {
            const y: u16 = @intCast(row_index);
            var row_dirty = false;
            try check(vt.ghostty_render_state_row_get(
                self.row_iterator,
                vt.GHOSTTY_RENDER_STATE_ROW_DATA_DIRTY,
                &row_dirty,
            ));
            if (dirty_only and dirty == vt.GHOSTTY_RENDER_STATE_DIRTY_PARTIAL and !row_dirty) continue;
            try check(vt.ghostty_render_state_row_get(
                self.row_iterator,
                vt.GHOSTTY_RENDER_STATE_ROW_DATA_CELLS,
                @ptrCast(&self.row_cells),
            ));
            var selection = std.mem.zeroes(vt.GhosttyRenderStateRowSelection);
            selection.size = @sizeOf(vt.GhosttyRenderStateRowSelection);
            const has_selection = vt.ghostty_render_state_row_get(
                self.row_iterator,
                vt.GHOSTTY_RENDER_STATE_ROW_DATA_SELECTION,
                &selection,
            ) == vt.GHOSTTY_SUCCESS;
            var raw_row: vt.GhosttyRow = 0;
            var semantic: vt.GhosttyRowSemanticPrompt = vt.GHOSTTY_ROW_SEMANTIC_NONE;
            if (vt.ghostty_render_state_row_get(
                self.row_iterator,
                vt.GHOSTTY_RENDER_STATE_ROW_DATA_RAW,
                @ptrCast(&raw_row),
            ) == vt.GHOSTTY_SUCCESS and raw_row != 0)
                _ = vt.ghostty_row_get(raw_row, vt.GHOSTTY_ROW_DATA_SEMANTIC_PROMPT, &semantic);
            if (comptime @hasDecl(@TypeOf(renderer.*), "rowMetadata")) renderer.rowMetadata(y, .{
                .semantic_prompt = semantic == vt.GHOSTTY_ROW_SEMANTIC_PROMPT or
                    semantic == vt.GHOSTTY_ROW_SEMANTIC_PROMPT_CONTINUATION,
            });
            renderer.beginRow(y);
            defer renderer.endRow(y);
            var x: u16 = 0;
            while (vt.ghostty_render_state_row_cells_next(self.row_cells)) : (x += 1) {
                const occupancy = try currentCellOccupancy(self.row_cells);
                var style = std.mem.zeroes(vt.GhosttyStyle);
                try check(vt.ghostty_render_state_row_cells_get(
                    self.row_cells,
                    vt.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE,
                    &style,
                ));
                const bold = style.flags & vt.GHOSTTY_STYLE_FLAG_BOLD != 0;
                var foreground = colors.foreground;
                var background = colors.background;
                if (vt.ghostty_render_state_row_cells_get(
                    self.row_cells,
                    vt.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR,
                    &foreground,
                ) != vt.GHOSTTY_SUCCESS) foreground = colors.foreground;
                const palette_foreground = style.fg_color.tag == vt.GHOSTTY_STYLE_COLOR_PALETTE;
                const can_brighten = style.fg_color.tag == vt.GHOSTTY_STYLE_COLOR_NONE or
                    (palette_foreground and style.fg_color.value.palette < 16);
                const brighten = bold and self.intense_text_style != .bold;
                if (brighten and palette_foreground and style.fg_color.value.palette < 8) {
                    foreground = colors.palette[style.fg_color.value.palette + 8];
                } else if (brighten and style.fg_color.tag == vt.GHOSTTY_STYLE_COLOR_NONE) {
                    for (colors.palette[0..8], 0..) |normal, index| {
                        if (std.meta.eql(normal, foreground)) {
                            foreground = colors.palette[index + 8];
                            break;
                        }
                    }
                }
                const has_background = vt.ghostty_render_state_row_cells_get(
                    self.row_cells,
                    vt.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR,
                    &background,
                ) == vt.GHOSTTY_SUCCESS;
                if (!has_background) background = colors.background;
                const background_is_default = !has_background;
                const background_matches_default = has_background and std.meta.eql(fromGhostty(background), fromGhostty(colors.background));
                if (style.flags & vt.GHOSTTY_STYLE_FLAG_INVERSE != 0) std.mem.swap(vt.GhosttyColorRgb, &foreground, &background);
                var underline_color = foreground;
                switch (style.underline_color.tag) {
                    vt.GHOSTTY_STYLE_COLOR_PALETTE => underline_color = colors.palette[style.underline_color.value.palette],
                    vt.GHOSTTY_STYLE_COLOR_RGB => underline_color = style.underline_color.value.rgb,
                    else => {},
                }

                var codepoint_count: u32 = 0;
                try check(vt.ghostty_render_state_row_cells_get(
                    self.row_cells,
                    vt.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN,
                    &codepoint_count,
                ));
                var codepoints: [16]u32 = undefined;
                const count: usize = @intCast(@min(codepoint_count, codepoints.len));
                // Hide an oversized cluster instead of truncating it. A prefix
                // can form a different grapheme and display incorrect text.
                if (count > 0 and codepoint_count <= codepoints.len) {
                    var graphemes = vt.GhosttyCodepointBuffer{ .ptr = &codepoints, .cap = codepoints.len, .len = 0 };
                    try check(vt.ghostty_render_state_row_cells_get(
                        self.row_cells,
                        vt.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF,
                        &graphemes,
                    ));
                }
                const draw_result = renderer.drawCell(Cell{
                    .x = x,
                    .y = y,
                    .occupancy = occupancy,
                    .codepoints = if (style.flags & vt.GHOSTTY_STYLE_FLAG_INVISIBLE != 0 or codepoint_count > codepoints.len) codepoints[0..0] else codepoints[0..count],
                    .foreground = fromGhostty(foreground),
                    .background = fromGhostty(background),
                    .underline_color = fromGhostty(underline_color),
                    // Match Windows Terminal's fallback: RGB and 256-colour
                    // text has no bright variant, so bold remains its visible
                    // representation of intensity in bright-only mode.
                    .bold = bold and (self.intense_text_style != .bright or !can_brighten),
                    .italic = style.flags & vt.GHOSTTY_STYLE_FLAG_ITALIC != 0,
                    .faint = style.flags & vt.GHOSTTY_STYLE_FLAG_FAINT != 0,
                    .strikethrough = style.flags & vt.GHOSTTY_STYLE_FLAG_STRIKETHROUGH != 0,
                    .overline = style.flags & vt.GHOSTTY_STYLE_FLAG_OVERLINE != 0,
                    .underline = @intCast(vt.GHOSTTY_STYLE_UNDERLINE(style)),
                    .selected = has_selection and x >= selection.start_x and x <= selection.end_x,
                    .background_is_default = background_is_default,
                    .background_matches_default = background_matches_default,
                    .underline_color_is_default = style.underline_color.tag == vt.GHOSTTY_STYLE_COLOR_NONE,
                    .powerline = codepoint_count <= codepoints.len and count != 0 and isPowerline(codepoints[0]),
                });
                if (comptime @TypeOf(draw_result) != void) try draw_result;
            }
            row_dirty = false;
            try check(vt.ghostty_render_state_row_set(
                self.row_iterator,
                vt.GHOSTTY_RENDER_STATE_ROW_OPT_DIRTY,
                &row_dirty,
            ));
        }
        // No overscan exists past the live bottom. Keep snapshot dimensions
        // stable and erase the retained extra row after returning there.
        if (row_index < self.renderRowCount() and dirty == vt.GHOSTTY_RENDER_STATE_DIRTY_FULL) {
            const y: u16 = @intCast(row_index);
            if (comptime @hasDecl(@TypeOf(renderer.*), "rowMetadata")) renderer.rowMetadata(y, .{});
            renderer.beginRow(y);
            for (0..self.columns) |x| {
                const draw_result = renderer.drawCell(Cell{
                    .x = @intCast(x),
                    .y = y,
                    .occupancy = .narrow,
                    .codepoints = &.{},
                    .foreground = frame.foreground,
                    .background = frame.background,
                    .underline_color = frame.foreground,
                    .bold = false,
                    .italic = false,
                    .faint = false,
                    .strikethrough = false,
                    .overline = false,
                    .underline = 0,
                    .selected = false,
                    .background_is_default = true,
                    .background_matches_default = true,
                });
                if (comptime @TypeOf(draw_result) != void) try draw_result;
            }
            renderer.endRow(y);
        }
        renderer.endFrame(frame);
        dirty = vt.GHOSTTY_RENDER_STATE_DIRTY_FALSE;
        try check(vt.ghostty_render_state_set(
            self.render_state,
            vt.GHOSTTY_RENDER_STATE_OPT_DIRTY,
            &dirty,
        ));
    }

    pub fn encodeKey(self: *Terminal, key: Key, action: KeyAction, modifiers: u16, consumed_modifiers: u16, utf8: []const u8, unshifted_codepoint: u32, output: []u8) ![]const u8 {
        try check(vt.ghostty_key_encoder_set_from_terminal(self.key_encoder, self.terminal));
        try check(vt.ghostty_key_event_set_action(self.key_event, switch (action) {
            .press => vt.GHOSTTY_KEY_ACTION_PRESS,
            .repeat => vt.GHOSTTY_KEY_ACTION_REPEAT,
            .release => vt.GHOSTTY_KEY_ACTION_RELEASE,
        }));
        try check(vt.ghostty_key_event_set_key(self.key_event, switch (key) {
            .backquote => vt.GHOSTTY_KEY_BACKQUOTE,
            .backslash => vt.GHOSTTY_KEY_BACKSLASH,
            .bracket_left => vt.GHOSTTY_KEY_BRACKET_LEFT,
            .bracket_right => vt.GHOSTTY_KEY_BRACKET_RIGHT,
            .comma => vt.GHOSTTY_KEY_COMMA,
            .digit_0 => vt.GHOSTTY_KEY_DIGIT_0,
            .digit_1 => vt.GHOSTTY_KEY_DIGIT_1,
            .digit_2 => vt.GHOSTTY_KEY_DIGIT_2,
            .digit_3 => vt.GHOSTTY_KEY_DIGIT_3,
            .digit_4 => vt.GHOSTTY_KEY_DIGIT_4,
            .digit_5 => vt.GHOSTTY_KEY_DIGIT_5,
            .digit_6 => vt.GHOSTTY_KEY_DIGIT_6,
            .digit_7 => vt.GHOSTTY_KEY_DIGIT_7,
            .digit_8 => vt.GHOSTTY_KEY_DIGIT_8,
            .digit_9 => vt.GHOSTTY_KEY_DIGIT_9,
            .equal => vt.GHOSTTY_KEY_EQUAL,
            .intl_backslash => vt.GHOSTTY_KEY_INTL_BACKSLASH,
            .intl_ro => vt.GHOSTTY_KEY_INTL_RO,
            .intl_yen => vt.GHOSTTY_KEY_INTL_YEN,
            .a => vt.GHOSTTY_KEY_A,
            .b => vt.GHOSTTY_KEY_B,
            .c => vt.GHOSTTY_KEY_C,
            .d => vt.GHOSTTY_KEY_D,
            .e => vt.GHOSTTY_KEY_E,
            .f => vt.GHOSTTY_KEY_F,
            .g => vt.GHOSTTY_KEY_G,
            .h => vt.GHOSTTY_KEY_H,
            .i => vt.GHOSTTY_KEY_I,
            .j => vt.GHOSTTY_KEY_J,
            .k => vt.GHOSTTY_KEY_K,
            .l => vt.GHOSTTY_KEY_L,
            .m => vt.GHOSTTY_KEY_M,
            .n => vt.GHOSTTY_KEY_N,
            .o => vt.GHOSTTY_KEY_O,
            .p => vt.GHOSTTY_KEY_P,
            .q => vt.GHOSTTY_KEY_Q,
            .r => vt.GHOSTTY_KEY_R,
            .s => vt.GHOSTTY_KEY_S,
            .t => vt.GHOSTTY_KEY_T,
            .u => vt.GHOSTTY_KEY_U,
            .v => vt.GHOSTTY_KEY_V,
            .w => vt.GHOSTTY_KEY_W,
            .x => vt.GHOSTTY_KEY_X,
            .y => vt.GHOSTTY_KEY_Y,
            .z => vt.GHOSTTY_KEY_Z,
            .minus => vt.GHOSTTY_KEY_MINUS,
            .period => vt.GHOSTTY_KEY_PERIOD,
            .quote => vt.GHOSTTY_KEY_QUOTE,
            .semicolon => vt.GHOSTTY_KEY_SEMICOLON,
            .slash => vt.GHOSTTY_KEY_SLASH,
            .alt_left => vt.GHOSTTY_KEY_ALT_LEFT,
            .alt_right => vt.GHOSTTY_KEY_ALT_RIGHT,
            .escape => vt.GHOSTTY_KEY_ESCAPE,
            .backspace => vt.GHOSTTY_KEY_BACKSPACE,
            .caps_lock => vt.GHOSTTY_KEY_CAPS_LOCK,
            .context_menu => vt.GHOSTTY_KEY_CONTEXT_MENU,
            .control_left => vt.GHOSTTY_KEY_CONTROL_LEFT,
            .control_right => vt.GHOSTTY_KEY_CONTROL_RIGHT,
            .tab => vt.GHOSTTY_KEY_TAB,
            .enter => vt.GHOSTTY_KEY_ENTER,
            .meta_left => vt.GHOSTTY_KEY_META_LEFT,
            .meta_right => vt.GHOSTTY_KEY_META_RIGHT,
            .shift_left => vt.GHOSTTY_KEY_SHIFT_LEFT,
            .shift_right => vt.GHOSTTY_KEY_SHIFT_RIGHT,
            .space => vt.GHOSTTY_KEY_SPACE,
            .convert => vt.GHOSTTY_KEY_CONVERT,
            .kana_mode => vt.GHOSTTY_KEY_KANA_MODE,
            .non_convert => vt.GHOSTTY_KEY_NON_CONVERT,
            .insert => vt.GHOSTTY_KEY_INSERT,
            .delete => vt.GHOSTTY_KEY_DELETE,
            .end => vt.GHOSTTY_KEY_END,
            .help => vt.GHOSTTY_KEY_HELP,
            .home => vt.GHOSTTY_KEY_HOME,
            .page_down => vt.GHOSTTY_KEY_PAGE_DOWN,
            .page_up => vt.GHOSTTY_KEY_PAGE_UP,
            .arrow_down => vt.GHOSTTY_KEY_ARROW_DOWN,
            .arrow_left => vt.GHOSTTY_KEY_ARROW_LEFT,
            .arrow_right => vt.GHOSTTY_KEY_ARROW_RIGHT,
            .arrow_up => vt.GHOSTTY_KEY_ARROW_UP,
            .num_lock => vt.GHOSTTY_KEY_NUM_LOCK,
            .numpad_0 => vt.GHOSTTY_KEY_NUMPAD_0,
            .numpad_1 => vt.GHOSTTY_KEY_NUMPAD_1,
            .numpad_2 => vt.GHOSTTY_KEY_NUMPAD_2,
            .numpad_3 => vt.GHOSTTY_KEY_NUMPAD_3,
            .numpad_4 => vt.GHOSTTY_KEY_NUMPAD_4,
            .numpad_5 => vt.GHOSTTY_KEY_NUMPAD_5,
            .numpad_6 => vt.GHOSTTY_KEY_NUMPAD_6,
            .numpad_7 => vt.GHOSTTY_KEY_NUMPAD_7,
            .numpad_8 => vt.GHOSTTY_KEY_NUMPAD_8,
            .numpad_9 => vt.GHOSTTY_KEY_NUMPAD_9,
            .numpad_add => vt.GHOSTTY_KEY_NUMPAD_ADD,
            .numpad_decimal => vt.GHOSTTY_KEY_NUMPAD_DECIMAL,
            .numpad_divide => vt.GHOSTTY_KEY_NUMPAD_DIVIDE,
            .numpad_enter => vt.GHOSTTY_KEY_NUMPAD_ENTER,
            .numpad_multiply => vt.GHOSTTY_KEY_NUMPAD_MULTIPLY,
            .numpad_subtract => vt.GHOSTTY_KEY_NUMPAD_SUBTRACT,
            .numpad_separator => vt.GHOSTTY_KEY_NUMPAD_SEPARATOR,
            .numpad_up => vt.GHOSTTY_KEY_NUMPAD_UP,
            .numpad_down => vt.GHOSTTY_KEY_NUMPAD_DOWN,
            .numpad_right => vt.GHOSTTY_KEY_NUMPAD_RIGHT,
            .numpad_left => vt.GHOSTTY_KEY_NUMPAD_LEFT,
            .numpad_begin => vt.GHOSTTY_KEY_NUMPAD_BEGIN,
            .numpad_home => vt.GHOSTTY_KEY_NUMPAD_HOME,
            .numpad_end => vt.GHOSTTY_KEY_NUMPAD_END,
            .numpad_insert => vt.GHOSTTY_KEY_NUMPAD_INSERT,
            .numpad_delete => vt.GHOSTTY_KEY_NUMPAD_DELETE,
            .numpad_page_up => vt.GHOSTTY_KEY_NUMPAD_PAGE_UP,
            .numpad_page_down => vt.GHOSTTY_KEY_NUMPAD_PAGE_DOWN,
            .f1 => vt.GHOSTTY_KEY_F1,
            .f2 => vt.GHOSTTY_KEY_F2,
            .f3 => vt.GHOSTTY_KEY_F3,
            .f4 => vt.GHOSTTY_KEY_F4,
            .f5 => vt.GHOSTTY_KEY_F5,
            .f6 => vt.GHOSTTY_KEY_F6,
            .f7 => vt.GHOSTTY_KEY_F7,
            .f8 => vt.GHOSTTY_KEY_F8,
            .f9 => vt.GHOSTTY_KEY_F9,
            .f10 => vt.GHOSTTY_KEY_F10,
            .f11 => vt.GHOSTTY_KEY_F11,
            .f12 => vt.GHOSTTY_KEY_F12,
            .f13 => vt.GHOSTTY_KEY_F13,
            .f14 => vt.GHOSTTY_KEY_F14,
            .f15 => vt.GHOSTTY_KEY_F15,
            .f16 => vt.GHOSTTY_KEY_F16,
            .f17 => vt.GHOSTTY_KEY_F17,
            .f18 => vt.GHOSTTY_KEY_F18,
            .f19 => vt.GHOSTTY_KEY_F19,
            .f20 => vt.GHOSTTY_KEY_F20,
            .f21 => vt.GHOSTTY_KEY_F21,
            .f22 => vt.GHOSTTY_KEY_F22,
            .f23 => vt.GHOSTTY_KEY_F23,
            .f24 => vt.GHOSTTY_KEY_F24,
            .print_screen => vt.GHOSTTY_KEY_PRINT_SCREEN,
            .scroll_lock => vt.GHOSTTY_KEY_SCROLL_LOCK,
            .pause => vt.GHOSTTY_KEY_PAUSE,
            .browser_back => vt.GHOSTTY_KEY_BROWSER_BACK,
            .browser_favorites => vt.GHOSTTY_KEY_BROWSER_FAVORITES,
            .browser_forward => vt.GHOSTTY_KEY_BROWSER_FORWARD,
            .browser_home => vt.GHOSTTY_KEY_BROWSER_HOME,
            .browser_refresh => vt.GHOSTTY_KEY_BROWSER_REFRESH,
            .browser_search => vt.GHOSTTY_KEY_BROWSER_SEARCH,
            .browser_stop => vt.GHOSTTY_KEY_BROWSER_STOP,
            .launch_app_1 => vt.GHOSTTY_KEY_LAUNCH_APP_1,
            .launch_app_2 => vt.GHOSTTY_KEY_LAUNCH_APP_2,
            .launch_mail => vt.GHOSTTY_KEY_LAUNCH_MAIL,
            .media_play_pause => vt.GHOSTTY_KEY_MEDIA_PLAY_PAUSE,
            .media_select => vt.GHOSTTY_KEY_MEDIA_SELECT,
            .media_stop => vt.GHOSTTY_KEY_MEDIA_STOP,
            .media_track_next => vt.GHOSTTY_KEY_MEDIA_TRACK_NEXT,
            .media_track_previous => vt.GHOSTTY_KEY_MEDIA_TRACK_PREVIOUS,
            .sleep => vt.GHOSTTY_KEY_SLEEP,
            .audio_volume_down => vt.GHOSTTY_KEY_AUDIO_VOLUME_DOWN,
            .audio_volume_mute => vt.GHOSTTY_KEY_AUDIO_VOLUME_MUTE,
            .audio_volume_up => vt.GHOSTTY_KEY_AUDIO_VOLUME_UP,
        }));
        try check(vt.ghostty_key_event_set_mods(self.key_event, modifiers));
        try check(vt.ghostty_key_event_set_consumed_mods(self.key_event, consumed_modifiers));
        try check(vt.ghostty_key_event_set_composing(self.key_event, false));
        try check(vt.ghostty_key_event_set_utf8(self.key_event, .{ .ptr = if (utf8.len == 0) null else utf8.ptr, .len = utf8.len }));
        try check(vt.ghostty_key_event_set_unshifted_codepoint(self.key_event, unshifted_codepoint));

        var length: usize = 0;
        try check(vt.ghostty_key_encoder_encode(
            self.key_encoder,
            self.key_event,
            output.ptr,
            output.len,
            &length,
        ));
        return output[0..length];
    }

    pub fn writeViewportText(self: *Terminal, output: []u8) ![]const u8 {
        if (self.render_held) {
            if (self.render_hold_error) |err| return err;
        } else {
            try check(vt.ghostty_render_state_update(self.render_state, self.terminal));
        }
        try check(vt.ghostty_render_state_get(
            self.render_state,
            vt.GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR,
            @ptrCast(&self.row_iterator),
        ));

        var writer: std.Io.Writer = .fixed(output);
        var row_index: usize = 0;
        while (vt.ghostty_render_state_row_iterator_next(self.row_iterator)) : (row_index += 1) {
            if (row_index >= self.rows and self.scroll_fraction == 0) break;
            if (row_index != 0) try writer.writeByte('\n');
            try check(vt.ghostty_render_state_row_get(
                self.row_iterator,
                vt.GHOSTTY_RENDER_STATE_ROW_DATA_CELLS,
                @ptrCast(&self.row_cells),
            ));

            while (vt.ghostty_render_state_row_cells_next(self.row_cells)) {
                const occupancy = try currentCellOccupancy(self.row_cells);
                var codepoint_count: u32 = 0;
                try check(vt.ghostty_render_state_row_cells_get(
                    self.row_cells,
                    vt.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN,
                    @ptrCast(&codepoint_count),
                ));
                if (codepoint_count == 0) {
                    // Do not write a space for a wide tail. Its leading cell
                    // already represents the complete glyph.
                    if (occupancy == .narrow or occupancy == .wrap_spacer) {
                        try writer.writeByte(' ');
                    }
                    continue;
                }

                var codepoints: [16]u32 = undefined;
                var graphemes = vt.GhosttyCodepointBuffer{ .ptr = &codepoints, .cap = codepoints.len, .len = 0 };
                const result = vt.ghostty_render_state_row_cells_get(
                    self.row_cells,
                    vt.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF,
                    &graphemes,
                );
                if (result != vt.GHOSTTY_OUT_OF_SPACE) try check(result);
                const count = @min(codepoint_count, codepoints.len);
                for (codepoints[0..count]) |codepoint| {
                    var encoded: [4]u8 = undefined;
                    const scalar = std.math.cast(u21, codepoint) orelse return error.InvalidCodepoint;
                    const length = try std.unicode.utf8Encode(scalar, &encoded);
                    try writer.writeAll(encoded[0..length]);
                }
            }
            while (writer.end > 0 and output[writer.end - 1] == ' ') writer.end -= 1;
        }

        return std.mem.trimEnd(u8, writer.buffered(), " \n");
    }

    pub fn setSelection(self: *Terminal, selection: ?Selection) !void {
        const value = selection orelse {
            try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_SELECTION, null));
            return;
        };
        var start = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, viewportPoint(value.anchor), &start));
        var end = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, viewportPoint(value.focus), &end));
        var native_selection = std.mem.zeroes(vt.GhosttySelection);
        native_selection.start = start;
        native_selection.end = end;
        native_selection.rectangle = value.rectangle;
        try check(vt.ghostty_terminal_set(
            self.terminal,
            vt.GHOSTTY_TERMINAL_OPT_SELECTION,
            &native_selection,
        ));
    }

    pub fn hasSelection(self: *Terminal) bool {
        var selection = std.mem.zeroes(vt.GhosttySelection);
        return vt.ghostty_terminal_get(
            self.terminal,
            vt.GHOSTTY_TERMINAL_DATA_SELECTION,
            &selection,
        ) == vt.GHOSTTY_SUCCESS;
    }

    test "selection state query does not format selected text" {
        var terminal = try Terminal.init(8, 2, theme.rasmus);
        defer terminal.deinit();
        try std.testing.expect(!terminal.hasSelection());
        try terminal.setSelection(.{ .anchor = .{ .x = 0, .y = 0 }, .focus = .{ .x = 1, .y = 0 } });
        try std.testing.expect(terminal.hasSelection());
        try terminal.setSelection(null);
        try std.testing.expect(!terminal.hasSelection());
    }

    pub fn beginSelectionAnchor(self: *Terminal, point: Point) !void {
        if (self.selection_anchor) |anchor| {
            try check(vt.ghostty_tracked_grid_ref_set(anchor, self.terminal, viewportPoint(point)));
        } else {
            try check(vt.ghostty_terminal_grid_ref_track(self.terminal, viewportPoint(point), &self.selection_anchor));
        }
    }

    pub fn endSelectionAnchor(self: *Terminal) void {
        vt.ghostty_tracked_grid_ref_free(self.selection_anchor);
        self.selection_anchor = null;
    }

    pub fn setDerivedSelection(self: *Terminal, focus: Point, unit: SelectionUnit, rectangle: bool) !void {
        const tracked = self.selection_anchor orelse return error.SelectionAnchorLost;
        var a = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_tracked_grid_ref_snapshot(tracked, &a));
        var f = std.mem.zeroes(vt.GhosttyGridRef);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, viewportPoint(focus), &f));
        var focus_screen = std.mem.zeroes(vt.GhosttyPointCoordinate);
        try check(vt.ghostty_terminal_point_from_grid_ref(self.terminal, &f, vt.GHOSTTY_POINT_TAG_SCREEN, &focus_screen));
        var anchor_screen = std.mem.zeroes(vt.GhosttyPointCoordinate);
        try check(vt.ghostty_tracked_grid_ref_point(tracked, vt.GHOSTTY_POINT_TAG_SCREEN, &anchor_screen));
        const forward = anchor_screen.y < focus_screen.y or anchor_screen.y == focus_screen.y and anchor_screen.x <= focus_screen.x;
        var selection = std.mem.zeroes(vt.GhosttySelection);
        if (unit == .cell) {
            selection.start = a;
            selection.end = f;
            selection.rectangle = rectangle;
            try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_SELECTION, &selection));
            return;
        }
        var first = std.mem.zeroes(vt.GhosttySelection);
        var last = std.mem.zeroes(vt.GhosttySelection);
        if (unit == .word) {
            var options = std.mem.zeroes(vt.GhosttyTerminalSelectWordBetweenOptions);
            options.size = @sizeOf(vt.GhosttyTerminalSelectWordBetweenOptions);
            options.start = a;
            options.end = f;
            try check(vt.ghostty_terminal_select_word_between(self.terminal, &options, &first));
            options.start = f;
            options.end = a;
            try check(vt.ghostty_terminal_select_word_between(self.terminal, &options, &last));
        } else if (unit == .logical_line) {
            var options = std.mem.zeroes(vt.GhosttyTerminalSelectLineOptions);
            options.size = @sizeOf(vt.GhosttyTerminalSelectLineOptions);
            // Let line selection cross prompt boundaries so it follows the
            // visual lines that the user selected.
            options.semantic_prompt_boundary = false;
            options.ref = a;
            try check(vt.ghostty_terminal_select_line(self.terminal, &options, &first));
            options.ref = f;
            try check(vt.ghostty_terminal_select_line(self.terminal, &options, &last));
        } else {
            first = try self.selectVisualUnit(a, unit);
            last = try self.selectVisualUnit(f, unit);
        }
        selection.start = if (forward) first.start else first.end;
        selection.end = if (forward) last.end else last.start;
        try check(vt.ghostty_terminal_set(self.terminal, vt.GHOSTTY_TERMINAL_OPT_SELECTION, &selection));
    }

    fn selectVisualUnit(self: *Terminal, reference: vt.GhosttyGridRef, unit: SelectionUnit) !vt.GhosttySelection {
        var point = std.mem.zeroes(vt.GhosttyPointCoordinate);
        try check(vt.ghostty_terminal_point_from_grid_ref(self.terminal, &reference, vt.GHOSTTY_POINT_TAG_SCREEN, &point));
        var start_column: u16 = 0;
        var end_column: u16 = self.columns -| 1;
        if (unit == .whitespace or unit == .quote) {
            var scratch = SearchScratch{};
            defer scratch.deinit(std.heap.c_allocator);
            _ = try self.reconstructSearchRow(std.heap.c_allocator, &scratch, @intCast(point.y));
            const starts = scratch.starts.items;
            const column: usize = @intCast(@min(point.x, self.columns -| 1));
            const offset = @as(usize, starts[column]);
            if (unit == .whitespace) {
                if (offset >= scratch.text.items.len or !std.ascii.isWhitespace(scratch.text.items[offset]))
                    return self.selectWord(reference);
                var start = column;
                while (start > 0 and std.ascii.isWhitespace(scratch.text.items[starts[start - 1]])) start -= 1;
                var end = column + 1;
                while (end < self.columns and std.ascii.isWhitespace(scratch.text.items[starts[end]])) end += 1;
                start_column = @intCast(start);
                end_column = @intCast(end - 1);
            } else {
                var best_start: ?usize = null;
                var best_end: ?usize = null;
                for ("'\"`") |quote| {
                    const before = std.mem.lastIndexOfScalar(u8, scratch.text.items[0..@min(offset + 1, scratch.text.items.len)], quote) orelse continue;
                    const after_relative = std.mem.indexOfScalarPos(u8, scratch.text.items, @min(offset + 1, scratch.text.items.len), quote) orelse continue;
                    if (best_start == null or after_relative - before < best_end.? - best_start.?) {
                        best_start = before;
                        best_end = after_relative;
                    }
                }
                if (best_start == null or best_end.? <= best_start.? + 1) return self.selectVisualUnit(reference, .line);
                start_column = searchStartColumn(starts[0 .. starts.len - 1], @intCast(best_start.? + 1));
                end_column = searchStartColumn(starts[0 .. starts.len - 1], @intCast(best_end.? - 1));
            }
        }
        var result = std.mem.zeroes(vt.GhosttySelection);
        try check(vt.ghostty_terminal_grid_ref(self.terminal, .{ .tag = vt.GHOSTTY_POINT_TAG_SCREEN, .value = .{ .coordinate = .{ .x = start_column, .y = point.y } } }, &result.start));
        try check(vt.ghostty_terminal_grid_ref(self.terminal, .{ .tag = vt.GHOSTTY_POINT_TAG_SCREEN, .value = .{ .coordinate = .{ .x = end_column, .y = point.y } } }, &result.end));
        return result;
    }

    fn selectWord(self: *Terminal, reference: vt.GhosttyGridRef) !vt.GhosttySelection {
        var options = std.mem.zeroes(vt.GhosttyTerminalSelectWordOptions);
        options.size = @sizeOf(vt.GhosttyTerminalSelectWordOptions);
        options.ref = reference;
        var result = std.mem.zeroes(vt.GhosttySelection);
        try check(vt.ghostty_terminal_select_word(self.terminal, &options, &result));
        return result;
    }

    pub fn mouseTracking(self: *Terminal) bool {
        var tracking = false;
        check(vt.ghostty_terminal_get(self.terminal, vt.GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &tracking)) catch return false;
        return tracking;
    }

    pub fn encodeMouse(self: *Terminal, action: MouseAction, button: MouseButton, position: PixelPoint, modifiers: u16, geometry: MouseGeometry, any_button_pressed: bool, output: []u8) ![]const u8 {
        try check(vt.ghostty_mouse_encoder_set_from_terminal(self.mouse_encoder, self.terminal));
        var size = std.mem.zeroes(vt.GhosttyMouseEncoderSize);
        size.size = @sizeOf(vt.GhosttyMouseEncoderSize);
        size.screen_width = geometry.screen_width;
        size.screen_height = geometry.screen_height;
        size.cell_width = geometry.cell_width;
        size.cell_height = geometry.cell_height;
        size.padding_top = geometry.padding_top;
        size.padding_bottom = geometry.padding_bottom;
        size.padding_left = geometry.padding_left;
        size.padding_right = geometry.padding_right;
        try check(vt.ghostty_mouse_encoder_set(self.mouse_encoder, vt.GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size));
        try check(vt.ghostty_mouse_encoder_set(self.mouse_encoder, vt.GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &any_button_pressed));
        try check(vt.ghostty_mouse_event_set_action(self.mouse_event, switch (action) {
            .press => vt.GHOSTTY_MOUSE_ACTION_PRESS,
            .release => vt.GHOSTTY_MOUSE_ACTION_RELEASE,
            .motion => vt.GHOSTTY_MOUSE_ACTION_MOTION,
        }));
        try check(if (button == .none) vt.ghostty_mouse_event_clear_button(self.mouse_event) else vt.ghostty_mouse_event_set_button(self.mouse_event, switch (button) {
            .left => vt.GHOSTTY_MOUSE_BUTTON_LEFT,
            .middle => vt.GHOSTTY_MOUSE_BUTTON_MIDDLE,
            .right => vt.GHOSTTY_MOUSE_BUTTON_RIGHT,
            .wheel_up => vt.GHOSTTY_MOUSE_BUTTON_FOUR,
            .wheel_down => vt.GHOSTTY_MOUSE_BUTTON_FIVE,
            .wheel_left => vt.GHOSTTY_MOUSE_BUTTON_SIX,
            .wheel_right => vt.GHOSTTY_MOUSE_BUTTON_SEVEN,
            .none => unreachable,
        }));
        try check(vt.ghostty_mouse_event_set_mods(self.mouse_event, modifiers));
        try check(vt.ghostty_mouse_event_set_position(self.mouse_event, .{ .x = @floatFromInt(position.x), .y = @floatFromInt(position.y) }));
        var written: usize = 0;
        try check(vt.ghostty_mouse_encoder_encode(self.mouse_encoder, self.mouse_event, output.ptr, output.len, &written));
        return output[0..written];
    }

    pub fn selectedTextAlloc(self: *Terminal, allocator: std.mem.Allocator) ![]u8 {
        return self.formatSelectionAlloc(allocator, null, true);
    }

    fn formatSelectionAlloc(self: *Terminal, allocator: std.mem.Allocator, selection: ?*const vt.GhosttySelection, trim: bool) ![]u8 {
        var active_selection = std.mem.zeroes(vt.GhosttySelection);
        if (selection == null) try check(vt.ghostty_terminal_get(self.terminal, vt.GHOSTTY_TERMINAL_DATA_SELECTION, &active_selection));
        var formatter: vt.GhosttyFormatter = null;
        try check(vt.ghostty_formatter_terminal_new(null, &formatter, self.terminal));
        defer vt.ghostty_formatter_free(formatter);
        const unwrap = true;
        try check(vt.ghostty_formatter_set(formatter, vt.GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap));
        try check(vt.ghostty_formatter_set(formatter, vt.GHOSTTY_FORMATTER_OPT_TRIM, &trim));
        try check(vt.ghostty_formatter_set(formatter, vt.GHOSTTY_FORMATTER_OPT_SELECTION, selection orelse &active_selection));
        var required: usize = 0;
        const query = vt.ghostty_formatter_format_buf(
            formatter,
            null,
            0,
            &required,
        );
        if (query != vt.GHOSTTY_OUT_OF_SPACE and query != vt.GHOSTTY_SUCCESS) return error.LibGhosttyFailure;
        const output = try allocator.alloc(u8, required);
        errdefer allocator.free(output);
        var written: usize = 0;
        try check(vt.ghostty_formatter_format_buf(
            formatter,
            output.ptr,
            output.len,
            &written,
        ));
        return allocator.realloc(output, written);
    }
};

fn viewportPoint(point: Terminal.Point) vt.GhosttyPoint {
    return .{
        .tag = vt.GHOSTTY_POINT_TAG_VIEWPORT,
        .value = .{ .coordinate = .{ .x = point.x, .y = point.y } },
    };
}

fn renderHold(_: vt.GhosttyTerminal, userdata: ?*anyopaque, held: bool) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    // More than one boundary may occur inside a single feed call.
    self.image_generation +%= 1;
    self.render_held = false;
    self.render_hold_error = null;
    if (!held) return;

    self.render_hold_generation +%= 1;
    // A host may have consumed the render-state dirty flags since our last
    // boundary. Capture all rows, synchronously before any held bytes parse.
    self.held_snapshot.frame = null;
    self.held_snapshot.capture(std.heap.c_allocator, self) catch |err| {
        self.render_hold_error = err;
    };
    self.held_scrollbar = self.scrollbar() catch .{ .total = 0, .offset = 0, .len = 0 };
    // The boundary capture is not consumption by the native snapshot. Keep
    // its rows invalidated even if the hold ends before that host renders.
    var dirty: vt.GhosttyRenderStateDirty = vt.GHOSTTY_RENDER_STATE_DIRTY_FULL;
    check(vt.ghostty_render_state_set(self.render_state, vt.GHOSTTY_RENDER_STATE_OPT_DIRTY, &dirty)) catch unreachable;
    self.render_held = true;
}

fn writePty(_: vt.GhosttyTerminal, userdata: ?*anyopaque, data: [*c]const u8, len: usize) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    const callback = self.write_pty orelse return;
    if (len != 0 and data == null) return;
    const bytes = if (len == 0) "" else data[0..len];
    callback(
        self.write_pty_context,
        if (!self.visible and std.mem.eql(u8, bytes, "\x1b[?999;1n")) "\x1b[?999;2n" else bytes,
    );
}

fn bell(_: vt.GhosttyTerminal, userdata: ?*anyopaque) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    const callback = self.bell_callback orelse return;
    callback(self.bell_context);
}

fn titleChanged(terminal: vt.GhosttyTerminal, userdata: ?*anyopaque) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    const callback = self.title_changed orelse return;
    var title = std.mem.zeroes(vt.GhosttyString);
    if (vt.ghostty_terminal_get(terminal, vt.GHOSTTY_TERMINAL_DATA_TITLE, &title) != vt.GHOSTTY_SUCCESS) return;
    if (title.len != 0 and title.ptr == null) return;
    callback(self.title_context, if (title.len == 0) "" else title.ptr[0..title.len]);
}

fn desktopNotification(_: vt.GhosttyTerminal, userdata: ?*anyopaque, notification: [*c]const vt.GhosttyTerminalDesktopNotification) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    const callback = self.desktop_notification orelse return;
    if (notification == null) return;
    const title = notification[0].title;
    const body = notification[0].body;
    if ((title.len != 0 and title.ptr == null) or (body.len != 0 and body.ptr == null)) return;
    self.command_notifications.explicitNotification();
    callback(
        self.desktop_notification_context,
        if (title.len == 0) "" else title.ptr[0..title.len],
        if (body.len == 0) "" else body.ptr[0..body.len],
    );
}

fn semanticPrompt(_: vt.GhosttyTerminal, userdata: ?*anyopaque, event: [*c]const vt.GhosttyTerminalSemanticPrompt) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    if (event == null) return;
    if (event[0].kind == vt.GHOSTTY_SEMANTIC_PROMPT_PROMPT_START) self.program_status.endProgram();
    const now = std.Io.Clock.awake.now(std.Io.Threaded.global_single_threaded.io());
    self.commandEvent(event[0].kind, event[0].prompt_kind == vt.GHOSTTY_SEMANTIC_PROMPT_PROMPT_PRIMARY, if (event[0].has_exit_code) event[0].exit_code else null, @intCast(now.toMilliseconds()));
}

fn reset(_: vt.GhosttyTerminal, userdata: ?*anyopaque) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    self.resetCommandLifecycle();
    const callback = self.reset_callback orelse return;
    callback(self.reset_context);
}

fn progressReport(_: vt.GhosttyTerminal, userdata: ?*anyopaque, report: [*c]const vt.GhosttyTerminalProgressReport) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    const callback = self.progress_report orelse return;
    if (report == null) return;
    const update: Terminal.ProgressUpdate = switch (report[0].state) {
        vt.GHOSTTY_TERMINAL_PROGRESS_STATE_REMOVE => .remove,
        vt.GHOSTTY_TERMINAL_PROGRESS_STATE_SET => .{ .report = .{ .state = .normal, .value = progressValue(report[0].progress) } },
        vt.GHOSTTY_TERMINAL_PROGRESS_STATE_ERROR => .{ .report = .{ .state = .error_state, .value = progressValue(report[0].progress) } },
        vt.GHOSTTY_TERMINAL_PROGRESS_STATE_INDETERMINATE => .{ .report = .{ .state = .indeterminate, .value = null } },
        vt.GHOSTTY_TERMINAL_PROGRESS_STATE_PAUSE => .{ .report = .{ .state = .paused, .value = progressValue(report[0].progress) } },
        else => return,
    };
    callback(self.progress_report_context, update);
}

fn programStatus(_: vt.GhosttyTerminal, userdata: ?*anyopaque, report: [*c]const vt.GhosttyTerminalProgramStatus) callconv(.c) void {
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return));
    if (report == null) return;
    const value = report[0];
    if (value.state > vt.GHOSTTY_PROGRAM_STATUS_STATE_CLEAR) return;
    self.program_status.put(@fromBackingInt(@intCast(value.state)), @intCast(value.kind), value.progress, statusString(value.id), statusString(value.app), statusString(value.title), statusString(value.message));
}

fn statusString(value: vt.GhosttyString) []const u8 {
    return if (value.len == 0 or value.ptr == null) "" else value.ptr[0..value.len];
}

fn progressValue(value: i8) ?u8 {
    return if (value < 0) null else @intCast(@min(value, 100));
}

fn clipboardWrite(_: vt.GhosttyTerminal, userdata: ?*anyopaque, write: [*c]const vt.GhosttyClipboardWrite) callconv(.c) void {
    if (write == null) return;
    if (write[0].reply == null) return;
    const self: *Terminal = @ptrCast(@alignCast(userdata orelse return clipboardWriteReply(write, .io_error)));
    const callback = self.clipboard_write orelse return clipboardWriteReply(write, .unsupported);
    if (write[0].contents_len == 0) return clipboardWriteReply(write, callback(self.clipboard_context, .clear));
    if (write[0].contents == null or write[0].contents_len > std.math.maxInt(usize) / @sizeOf(vt.GhosttyClipboardContent)) return clipboardWriteReply(write, .invalid_data);

    for (write[0].contents[0..write[0].contents_len]) |content| {
        if ((content.mime.len != 0 and content.mime.ptr == null) or (content.data.len != 0 and content.data.ptr == null)) return clipboardWriteReply(write, .invalid_data);
        const mime = if (content.mime.len == 0) "" else content.mime.ptr[0..content.mime.len];
        if (!std.mem.eql(u8, mime, "text/plain") and !std.mem.eql(u8, mime, "text/plain;charset=utf-8")) continue;
        const data = if (content.data.len == 0) "" else content.data.ptr[0..content.data.len];
        return clipboardWriteReply(write, callback(self.clipboard_context, .{ .text = data }));
    }
    clipboardWriteReply(write, .unsupported);
}

fn clipboardWriteReply(write: [*c]const vt.GhosttyClipboardWrite, result: Terminal.ClipboardWriteResult) void {
    const raw_result: vt.GhosttyClipboardWriteResult = switch (result) {
        .success => vt.GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS,
        .denied => vt.GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED,
        .unsupported => vt.GHOSTTY_CLIPBOARD_WRITE_RESULT_UNSUPPORTED,
        .busy => vt.GHOSTTY_CLIPBOARD_WRITE_RESULT_BUSY,
        .invalid_data => vt.GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA,
        .io_error => vt.GHOSTTY_CLIPBOARD_WRITE_RESULT_IO_ERROR,
    };
    write[0].reply.?(write, &.{
        .size = @sizeOf(vt.GhosttyClipboardWriteReply),
        .result = raw_result,
        .remember = false,
    });
}

fn currentCellOccupancy(cells: vt.GhosttyRenderStateRowCells) !Terminal.Cell.Occupancy {
    var raw: vt.GhosttyCell = 0;
    try check(vt.ghostty_render_state_row_cells_get(
        cells,
        vt.GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW,
        &raw,
    ));
    var wide: vt.GhosttyCellWide = vt.GHOSTTY_CELL_WIDE_NARROW;
    try check(vt.ghostty_cell_get(raw, vt.GHOSTTY_CELL_DATA_WIDE, &wide));
    return switch (wide) {
        vt.GHOSTTY_CELL_WIDE_WIDE => .wide,
        vt.GHOSTTY_CELL_WIDE_SPACER_TAIL => .wide_tail,
        vt.GHOSTTY_CELL_WIDE_SPACER_HEAD => .wrap_spacer,
        else => .narrow,
    };
}

fn applyTheme(terminal: vt.GhosttyTerminal, value: theme.Theme) !void {
    var palette: [256]vt.GhosttyColorRgb = undefined;
    try check(vt.ghostty_terminal_get(terminal, vt.GHOSTTY_TERMINAL_DATA_COLOR_PALETTE, &palette));
    for (value.ansi, 0..) |color, index| palette[index] = toGhostty(color);
    var foreground = toGhostty(value.foreground);
    var background = toGhostty(value.background);
    var cursor = toGhostty(value.cursor);
    try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &foreground));
    try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &background));
    try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor));
    try check(vt.ghostty_terminal_set(terminal, vt.GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette));
}

fn toGhostty(color: theme.Color) vt.GhosttyColorRgb {
    return .{ .r = color.red, .g = color.green, .b = color.blue };
}

fn fromGhostty(color: vt.GhosttyColorRgb) theme.Color {
    return .{ .red = color.r, .green = color.g, .blue = color.b };
}

fn isPowerline(codepoint: u32) bool {
    return codepoint >= 0xe0b0 and codepoint <= 0xe0c8 or
        codepoint == 0xe0ca or
        codepoint >= 0xe0cc and codepoint <= 0xe0d2 or
        codepoint == 0xe0d4;
}

fn check(result: vt.GhosttyResult) !void {
    if (result != vt.GHOSTTY_SUCCESS) return error.LibGhosttyFailure;
}

test "OSC 133 completion alerts survive screen changes and consume command lifetimes" {
    const Listener = struct {
        count: usize = 0,
        resets: usize = 0,
        body: [80]u8 = undefined,
        body_len: usize = 0,

        fn onReset(context: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.resets += 1;
        }

        fn notify(context: ?*anyopaque, _: []const u8, body: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.count += 1;
            self.body_len = @min(body.len, self.body.len);
            @memcpy(self.body[0..self.body_len], body[0..self.body_len]);
        }
    };
    const Case = enum { alternate, focused_at_end, disabled, reset, prompt, explicit9, explicit777, no_status };
    var terminals: [8]Terminal = undefined;
    var listeners: [8]Listener = @splat(.{});
    var initialized: usize = 0;
    defer for (terminals[0..initialized]) |*terminal| terminal.deinit();
    for (&terminals, &listeners, 0..) |*terminal, *listener, index| {
        terminal.* = try Terminal.init(20, 3, theme.rasmus);
        initialized += 1;
        const case: Case = @fromBackingInt(@intCast(index));
        if (case == .reset) try terminal.setReset(Listener.onReset, listener);
        // Both features must survive either callback-registration order.
        if (index % 2 == 0) try terminal.enableProgramStatus();
        try terminal.setDesktopNotification(Listener.notify, listener);
        if (index % 2 != 0) try terminal.enableProgramStatus();
        if (case != .disabled) terminal.setCommandNotifications(true);
        terminal.setFocused(case != .focused_at_end);
        terminal.feed("\x1b]7501;state=working:id=run\x07");
        // Exercise a split OSC sequence through libghostty, not a second parser.
        terminal.feed("\x1b]133;");
        terminal.feed("C\x07");
        switch (case) {
            .alternate => terminal.feed("\x1b[?1049hhello\x1b[?1049l"),
            .reset => terminal.feed("\x1bc"),
            .prompt => terminal.feed("\x1b]133;A\x07\x1b]133;A\x07"),
            .explicit9 => terminal.feed("\x1b]9;explicit\x07"),
            .explicit777 => terminal.feed("\x1b]777;notify;Build;explicit\x07"),
            else => {},
        }
    }
    // One real-clock wait verifies callback/clock wiring. Exact threshold
    // boundaries are covered by the deterministic policy tests.
    try std.Io.sleep(std.testing.io, .fromMilliseconds(5010), .awake);
    for (&terminals, &listeners, 0..) |*terminal, *listener, index| {
        const case: Case = @fromBackingInt(@intCast(index));
        terminal.setFocused(case == .focused_at_end);
        terminal.feed(if (case == .no_status) "\x1b]133;D\x07" else "\x1b]133;D;-7\x07");
        terminal.setFocused(false);
        terminal.feed("\x1b]133;D;0\x07"); // Duplicate/orphan ends never alert.
        const expected: usize = switch (case) {
            .alternate, .no_status, .explicit9, .explicit777 => 1,
            else => 0,
        };
        try std.testing.expectEqual(expected, listener.count);
        try std.testing.expectEqual(@as(usize, if (case == .reset) 1 else 0), listener.resets);
        if (case == .alternate) try std.testing.expectEqualStrings("Command finished with exit status -7.", listener.body[0..listener.body_len]);
        if (case == .no_status) try std.testing.expectEqualStrings("Command finished (exit status unavailable).", listener.body[0..listener.body_len]);
        terminal.feed("\x1b]133;A\x07");
        try std.testing.expectEqual(@as(usize, 0), terminal.program_status.count);
    }
}

test "libghostty reports shell title changes" {
    const Listener = struct {
        value: []const u8 = "",

        fn changed(context: ?*anyopaque, title: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.value = title;
        }
    };

    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();
    var listener = Listener{};
    try terminal.setTitleChanged(Listener.changed, &listener);

    terminal.feed("\x1b]2;project shell\x07");
    try std.testing.expectEqualStrings("project shell", listener.value);
}

test "libghostty reports terminal bells" {
    const Listener = struct {
        count: usize = 0,

        fn ring(context: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.count += 1;
        }
    };

    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();
    var listener = Listener{};
    try terminal.setBell(Listener.ring, &listener);
    terminal.feed("one\x07two\x07");
    try std.testing.expectEqual(@as(usize, 2), listener.count);
}

test "libghostty returns terminal queries and in-band size reports" {
    const Listener = struct {
        bytes: std.ArrayList(u8) = .empty,

        fn write(context: ?*anyopaque, bytes: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.bytes.appendSlice(std.testing.allocator, bytes) catch @panic("OOM");
        }
    };

    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();
    var listener = Listener{};
    defer listener.bytes.deinit(std.testing.allocator);
    try terminal.setWritePty(Listener.write, &listener);

    terminal.feed("\x1b[?7$p");
    try std.testing.expectEqualStrings("\x1b[?7;1$y", listener.bytes.items);

    listener.bytes.clearRetainingCapacity();
    terminal.feed("\x1b[?2048h");
    try terminal.resize(100, 40, 9, 18);
    try std.testing.expectEqualStrings("\x1b[48;40;100;720;900t", listener.bytes.items);

    writePty(null, &terminal, null, 1);
    try std.testing.expectEqualStrings("\x1b[48;40;100;720;900t", listener.bytes.items);

    listener.bytes.clearRetainingCapacity();
    terminal.feed("\x1b]7501;?\x07");
    try std.testing.expectEqualStrings("", listener.bytes.items);
    try terminal.enableProgramStatus();
    terminal.feed("\x1b]7501;?\x07");
    try std.testing.expectEqualStrings("\x1b]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\x07", listener.bytes.items);
}

test "OSC 7501 replaces owned records and resolves asymmetric hierarchy safely" {
    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();
    try terminal.enableProgramStatus();
    terminal.feed("\x1b]7501;state=working:app=deploy\x07" ++
        "\x1b]7501;state=working:id=build:app=cargo:progress=37:title=QnVpbGQ=:msg=Y2hlY2s=\x07" ++
        "\x1b]7501;state=blocked:id=build/test:kind=question:title=QeKArkI=:msg=PHRhZz4=\x07" ++
        "\x1b]7501;state=idle:id=builder:app=other\x07");
    const store = &terminal.program_status;
    try std.testing.expectEqualStrings("cargo", store.appFor(store.get("build/test").?));
    try std.testing.expectEqualStrings("AB", store.get("build/test").?.title.slice());
    try std.testing.expectEqualStrings("<tag>", store.get("build/test").?.message.slice());
    // Omitted values disappear, including app: the child now inherits root.
    terminal.feed("\x1b]7501;state=done:id=build\x07");
    const replaced = store.get("build").?;
    try std.testing.expectEqual(@as(i8, -1), replaced.progress);
    try std.testing.expectEqualStrings("", replaced.title.slice());
    try std.testing.expectEqualStrings("", replaced.message.slice());
    try std.testing.expectEqualStrings("deploy", store.appFor(store.get("build/test").?));
    terminal.feed("\x1b]7501;state=clear:id=build\x07");
    try std.testing.expect(store.get("build") == null);
    try std.testing.expect(store.get("build/test") == null);
    try std.testing.expectEqualStrings("other", store.appFor(store.get("builder").?));
    try std.testing.expectEqual(@as(usize, 2), store.count);
}

test "OSC 7501 evicts least recently updated rather than inserted at the 64 record boundary" {
    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();
    try terminal.enableProgramStatus();
    var buffer: [128]u8 = undefined;
    for (0..63) |index| terminal.feed(try std.fmt.bufPrint(&buffer, "\x1b]7501;state=working:id=job{d}\x07", .{index}));
    terminal.feed("\x1b]7501;state=working:id=job1/child\x07");
    try std.testing.expectEqual(@as(usize, 64), terminal.program_status.count);
    terminal.feed("\x1b]7501;state=done:id=job0\x07" ++
        "\x1b]7501;state=blocked:id=extra\x07");
    try std.testing.expectEqual(@as(usize, 64), terminal.program_status.count);
    try std.testing.expect(terminal.program_status.get("job1") == null);
    try std.testing.expect(terminal.program_status.get("job1/child") != null);
    try std.testing.expect(terminal.program_status.get("job2") != null);
    try std.testing.expectEqual(.done, terminal.program_status.get("job0").?.state);
    try std.testing.expectEqual(.blocked, terminal.program_status.selected().?.state);
}

test "OSC 7501 prompt exit focus and RIS lifecycle retain only unseen results" {
    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();
    try terminal.enableProgramStatus();
    terminal.setFocused(true);
    const reports = "\x1b]7501;state=working:id=run\x07" ++
        "\x1b]7501;state=blocked:id=ask\x07" ++
        "\x1b]7501;state=done:id=ready\x07" ++
        "\x1b]7501;state=error:id=failed\x07";
    terminal.feed(reports ++ "\x1b]133;A\x07\x1b]133;A\x07");
    try std.testing.expectEqual(@as(usize, 2), terminal.program_status.count);
    try std.testing.expectEqual(.failed, terminal.program_status.selected().?.state);
    terminal.setFocused(true); // Not a new focus; do not hide unread results.
    try std.testing.expectEqual(@as(usize, 2), terminal.program_status.count);
    terminal.setFocused(false);
    terminal.setFocused(true);
    try std.testing.expectEqual(@as(usize, 0), terminal.program_status.count);
    terminal.feed(reports);
    terminal.program_status.endProgram(); // Hosts use this on PTY/process exit.
    try std.testing.expectEqual(@as(usize, 2), terminal.program_status.count);
    terminal.feed("\x1b[!p"); // DECSTR is not RIS.
    try std.testing.expectEqual(@as(usize, 2), terminal.program_status.count);
    terminal.feed("\x1bc");
    try std.testing.expectEqual(@as(usize, 0), terminal.program_status.count);
    terminal.feed("\x1b]7501;state=working\x07"); // Registration survives RIS.
    try std.testing.expectEqual(@as(usize, 1), terminal.program_status.count);
}

test "libghostty exposes synchronized output mode" {
    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();

    try std.testing.expect(!terminal.synchronizedOutput());
    terminal.feed("\x1b[?2026h");
    try std.testing.expect(terminal.synchronizedOutput());
    terminal.feed("\x1b[?2026l");
    try std.testing.expect(!terminal.synchronizedOutput());

    try terminal.setSynchronizedOutput(true);
    try std.testing.expect(terminal.synchronizedOutput());
    try terminal.resize(100, 40, 9, 18);
    try std.testing.expect(!terminal.synchronizedOutput());

    try terminal.setSynchronizedOutput(true);
    try terminal.setSynchronizedOutput(false);
    try std.testing.expect(!terminal.synchronizedOutput());
}

test "render snapshots capture every hold boundary across writes and split sequences" {
    const stream = "AAAA\x1b[?2026h\rBBBB\x1b[?2026l\x1b[?2026h\rCCCC";
    for (0..stream.len + 1) |split| {
        var terminal = try Terminal.init(8, 2, theme.rasmus);
        defer terminal.deinit();
        var snapshot = Terminal.RenderSnapshot{};
        defer snapshot.deinit(std.testing.allocator);
        // Consume a prior native snapshot so the boundary cannot rely on
        // initial dirty flags, or on the host having rendered frame B.
        try snapshot.capture(std.testing.allocator, &terminal);
        terminal.feed(stream[0..split]);
        try snapshot.capture(std.testing.allocator, &terminal);
        terminal.feed(stream[split..]);
        var viewport_text: [32]u8 = undefined;
        const visible = try terminal.writeViewportText(&viewport_text);
        try std.testing.expectEqualStrings("BBBB", visible[0..4]);
        try snapshot.capture(std.testing.allocator, &terminal);
        for (snapshot.cells.items[0..4]) |cell|
            try std.testing.expectEqualSlices(u32, &.{'B'}, cell.codepoints(&snapshot.rows.items[0]));
        try std.testing.expectEqual(@as(u16, 4), snapshot.frame.?.cursor_x);

        terminal.feed("\x1b[?2026h\rDDDD"); // repeated enable is not a new frame
        try snapshot.capture(std.testing.allocator, &terminal);
        for (snapshot.cells.items[0..4]) |cell|
            try std.testing.expectEqualSlices(u32, &.{'B'}, cell.codepoints(&snapshot.rows.items[0]));
        terminal.feed("\x1b[?2026l");
        try snapshot.capture(std.testing.allocator, &terminal);
        for (snapshot.cells.items[0..4]) |cell|
            try std.testing.expectEqualSlices(u32, &.{'D'}, cell.codepoints(&snapshot.rows.items[0]));
    }
}

test "resize RIS and forced mode reset release captured frames" {
    for (0..3) |release| {
        var terminal = try Terminal.init(8, 2, theme.rasmus);
        defer terminal.deinit();
        var snapshot = Terminal.RenderSnapshot{};
        defer snapshot.deinit(std.testing.allocator);
        terminal.feed("AAAA\x1b[?2026h\rBBBB");
        try snapshot.capture(std.testing.allocator, &terminal);
        switch (release) {
            0 => try terminal.resize(10, 3, 8, 16),
            1 => terminal.feed("\x1bcRESET"),
            2 => try terminal.setSynchronizedOutput(false),
            else => unreachable,
        }
        try std.testing.expect(!terminal.synchronizedOutput());
        try snapshot.capture(std.testing.allocator, &terminal);
        const expected: u32 = if (release == 1) 'R' else 'B';
        try std.testing.expectEqualSlices(u32, &.{expected}, snapshot.cells.items[0].codepoints(&snapshot.rows.items[0]));
        try std.testing.expectEqual(@as(usize, if (release == 0) 3 else 2), snapshot.rows.items.len);
    }
}

test "held snapshots own image pixels and placements before live deletion" {
    var terminal = try Terminal.init(8, 2, theme.rasmus);
    defer terminal.deinit();
    try terminal.resize(8, 2, 8, 16);
    terminal.feed("\x1b_Gf=32,s=1,v=1,a=T,i=1,c=1,r=1;/wAA/w==\x1b\\\x1b[?2026h\x1b_Ga=d,d=A\x1b\\");
    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expectEqual(@as(usize, 1), snapshot.placements.items.len);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, snapshot.images.items[0].pixels);
    terminal.feed("\x1b[?2026l");
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expectEqual(@as(usize, 0), snapshot.placements.items.len);
    terminal.feed("\x1b_Gf=32,s=1,v=1,a=T,i=1,c=1,r=1;/wAA/w==\x1b\\\x1b[?2026h" ++
        "\x1b_Gf=32,s=1,v=1,a=T,i=1,c=1,r=1;AAD//w==\x1b\\\x1b[?2026l\x1b[?2026h\x1b_Ga=d,d=A\x1b\\");
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expectEqual(@as(usize, 1), snapshot.images.items.len);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, snapshot.images.items[0].pixels);
}

test "focus reports are emitted only when requested" {
    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();
    var buffer: [3]u8 = undefined;

    try std.testing.expectEqualStrings("", terminal.encodeFocusReport(true, &buffer));
    terminal.feed("\x1b[?1004h");
    try std.testing.expectEqualStrings("\x1b[I", terminal.encodeFocusReport(true, &buffer));
    try std.testing.expectEqualStrings("\x1b[O", terminal.encodeFocusReport(false, &buffer));
    terminal.feed("\x1b[?1004l");
    try std.testing.expectEqualStrings("", terminal.encodeFocusReport(false, &buffer));
}

test "enabling focus reporting emits the current state immediately" {
    var terminal = try Terminal.init(8, 2, theme.rasmus);
    defer terminal.deinit();
    var writes = std.ArrayList(u8).empty;
    defer writes.deinit(std.testing.allocator);
    const Callback = struct {
        fn write(context: ?*anyopaque, bytes: []const u8) void {
            const output: *std.ArrayList(u8) = @ptrCast(@alignCast(context.?));
            output.appendSlice(std.testing.allocator, bytes) catch unreachable;
        }
    };
    try terminal.setWritePty(Callback.write, &writes);
    terminal.setFocused(true);
    try std.testing.expectEqual(@as(usize, 0), writes.items.len);
    terminal.feed("\x1b[?1004h");
    try std.testing.expectEqualStrings("\x1b[I", writes.items);
}

test "visibility reports follow host visibility" {
    const Listener = struct {
        bytes: std.ArrayList(u8) = .empty,

        fn write(context: ?*anyopaque, bytes: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.bytes.appendSlice(std.testing.allocator, bytes) catch @panic("OOM");
        }
    };

    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();
    var listener = Listener{};
    defer listener.bytes.deinit(std.testing.allocator);
    try terminal.setWritePty(Listener.write, &listener);

    terminal.setVisible(false);
    terminal.feed("\x1b[?2033h");
    try std.testing.expectEqualStrings("\x1b[?999;2n", listener.bytes.items);
    listener.bytes.clearRetainingCapacity();
    terminal.feed("\x1b[?998n");
    try std.testing.expectEqualStrings("\x1b[?999;2n", listener.bytes.items);
    listener.bytes.clearRetainingCapacity();
    terminal.setVisible(true);
    try std.testing.expectEqualStrings("\x1b[?999;1n", listener.bytes.items);
}

test "clipboard payload validation counts bytes and rejects NUL and invalid UTF-8" {
    try Terminal.validateClipboardPayload("", 0);
    try Terminal.validateClipboardPayload("aé", 3);
    try std.testing.expectError(error.TooLarge, Terminal.validateClipboardPayload("aé", 2));
    try std.testing.expectError(error.InvalidData, Terminal.validateClipboardPayload("a\x00b", 3));
    try std.testing.expectError(error.InvalidData, Terminal.validateClipboardPayload("\xc3", 1));
    try std.testing.expectError(error.InvalidData, Terminal.validateClipboardPayload("\xc0\xaf", 2));
    // Linux reports oversize before invalid content; preserve that precedence.
    try std.testing.expectError(error.TooLarge, Terminal.validateClipboardPayload("\xff\x00", 1));
}

test "libghostty emits decoded clipboard writes but ignores reads" {
    const Listener = struct {
        bytes: [64]u8 = undefined,
        length: usize = 0,
        calls: usize = 0,
        cleared: bool = false,

        fn write(context: ?*anyopaque, operation: Terminal.ClipboardWriteOperation) Terminal.ClipboardWriteResult {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.calls += 1;
            const data = switch (operation) {
                .clear => clear: {
                    self.cleared = true;
                    break :clear "";
                },
                .text => |text| text,
            };
            if (data.len > self.bytes.len) return .invalid_data;
            @memcpy(self.bytes[0..data.len], data);
            self.length = data.len;
            return .success;
        }
    };

    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();
    var listener = Listener{};
    try terminal.setClipboardWrite(Listener.write, &listener);

    terminal.feed("\x1b]52;c;aGVsbG8=\x07");
    try std.testing.expectEqual(@as(usize, 1), listener.calls);
    try std.testing.expectEqualStrings("hello", listener.bytes[0..listener.length]);

    terminal.feed("\x1b]52;c;?\x07");
    terminal.feed("\x1b]52;c;not base64!\x07");
    try std.testing.expectEqual(@as(usize, 1), listener.calls);

    terminal.feed("\x1b]52;c;\x07");
    try std.testing.expectEqual(@as(usize, 2), listener.calls);
    try std.testing.expectEqual(@as(usize, 0), listener.length);
    try std.testing.expect(listener.cleared);
}

test "libghostty tracks OSC 7 working directory" {
    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("\x1b]7;file://localhost/C:/My%20Files\x07");
    const pwd = (try terminal.pwdAlloc(std.testing.allocator)).?;
    defer std.testing.allocator.free(pwd);
    try std.testing.expectEqualStrings("file://localhost/C:/My%20Files", pwd);

    terminal.feed("\x1b]7;\x07");
    try std.testing.expect((try terminal.pwdAlloc(std.testing.allocator)) == null);
}

test "libghostty parses control sequences into viewport state" {
    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("plain \x1b[31mred\x1b[0m\r\nsecond");
    var buffer: [256]u8 = undefined;
    const viewport = try terminal.writeViewportText(&buffer);

    try std.testing.expectEqualStrings("plain red\nsecond", viewport);
}

test "scrollbar tracks and scrolls the viewport" {
    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("one\r\ntwo\r\nthree\r\nfour\r\nfive");
    const bottom = try terminal.scrollbar();
    try std.testing.expectEqual(@as(u64, 5), bottom.total);
    try std.testing.expectEqual(@as(u64, 3), bottom.len);
    try std.testing.expectEqual(@as(u64, 2), bottom.offset);

    terminal.scrollViewport(-1);
    const scrolled = try terminal.scrollbar();
    try std.testing.expectEqual(@as(u64, 1), scrolled.offset);

    try std.testing.expect(try terminal.scrollToBottom());
    const restored = try terminal.scrollbar();
    try std.testing.expectEqual(bottom.offset, restored.offset);
    try std.testing.expect(!try terminal.scrollToBottom());
}

test "fractional scrolling retains overscan and reuses rows between boundaries" {
    const allocator = std.testing.allocator;
    var terminal = try Terminal.init(12, 3, theme.rasmus);
    defer terminal.deinit();
    try terminal.setFractionalScrolling(true);
    terminal.feed("one\r\ntwo\r\nthree\r\nfour\r\nfive\r\n\x1b]8;;https://example.com\x1b\\link\x1b]8;;\x1b\\\r\nseven");
    try std.testing.expect(try terminal.scrollViewportFractional(-1.5));
    try std.testing.expectEqual(@as(u64, 2), (try terminal.scrollbar()).offset);
    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(allocator);
    try snapshot.capture(allocator, &terminal);
    try std.testing.expectEqual(@as(usize, 4), snapshot.rows.items.len);
    try std.testing.expectEqual(@as(f32, 0.5), snapshot.frame.?.scroll_offset);
    try std.testing.expectEqual(@as(u16, 3), snapshot.frame.?.viewport_rows);
    const hashes: [4]u64 = snapshot.row_hashes.items[0..4].*;
    try std.testing.expect(try terminal.scrollViewportFractional(0.125));
    // A subrow update must succeed without allocating and emit no dirty text.
    try snapshot.capture(std.testing.failing_allocator, &terminal);
    try std.testing.expectEqual(@as(f32, 0.625), snapshot.frame.?.scroll_offset);
    try std.testing.expectEqualSlices(u64, &hashes, snapshot.row_hashes.items);
    for (snapshot.rows.items) |row| try std.testing.expect(!row.dirty);
    const found = (try terminal.linkAtAlloc(allocator, .{ .x = 1, .y = 3 })).?;
    defer allocator.free(found.uri);
    try std.testing.expectEqualStrings("https://example.com", found.uri);
    try terminal.setSelection(.{ .anchor = .{ .x = 0, .y = 3 }, .focus = .{ .x = 3, .y = 3 } });
    const text = try terminal.selectedTextAlloc(allocator);
    defer allocator.free(text);
    try std.testing.expectEqualStrings("link", text);
    const hints = try terminal.linkHintsAlloc(allocator);
    defer {
        for (hints) |candidate| allocator.free(candidate.target);
        allocator.free(hints);
    }
    try std.testing.expectEqual(@as(usize, 1), hints.len);
    try std.testing.expectEqual(@as(u16, 3), hints[0].row);
    try std.testing.expect(try terminal.scrollViewportFractional(-100));
    try std.testing.expect(!try terminal.scrollViewportFractional(-0.125));
    try std.testing.expectEqual(@as(u64, 0), (try terminal.scrollbar()).offset);
    try std.testing.expect(try terminal.scrollViewportFractional(100));
    try std.testing.expect(!try terminal.scrollViewportFractional(0.125));
    try snapshot.capture(allocator, &terminal);
    try std.testing.expectEqual(@as(f32, 0), snapshot.frame.?.scroll_offset);
    try std.testing.expectEqual(@as(usize, 4), snapshot.rows.items.len);
    try std.testing.expect(try terminal.scrollViewportFractional(-0.25));
    terminal.scrollViewport(0);
    try snapshot.capture(allocator, &terminal);
    try std.testing.expectEqual(@as(f32, 0), snapshot.frame.?.scroll_offset);
    try std.testing.expect(try terminal.scrollViewportFractional(0.25));
    try terminal.resize(12, 4, 8, 16);
    try snapshot.capture(allocator, &terminal);
    try std.testing.expectEqual(@as(f32, 0), snapshot.frame.?.scroll_offset);
    terminal.feed("\x1b[?1049h");
    try std.testing.expect(!try terminal.scrollViewportFractional(-0.5));
}

test "growing a scrolled viewport beyond available history preserves a valid view" {
    for ([_]bool{ false, true }) |pull_scrollback| {
        var terminal = try Terminal.init(20, 3, theme.rasmus);
        defer terminal.deinit();
        try terminal.setResizePullScrollback(pull_scrollback);
        terminal.feed("one\r\ntwo\r\nthree\r\nfour\r\nfive\r\nsix\r\nseven\r\neight");
        terminal.scrollViewport(-3);
        try std.testing.expectEqual(@as(u64, 2), (try terminal.scrollbar()).offset);
        try terminal.resize(20, 4, 10, 19);
        try std.testing.expectEqual(@as(u64, 2), (try terminal.scrollbar()).offset);
        try terminal.resize(20, 12, 10, 19);
        const state = try terminal.scrollbar();
        try std.testing.expectEqual(@as(u64, 12), state.len);
        try std.testing.expect(state.offset + state.len <= state.total);
        try std.testing.expectEqual(@as(u64, if (pull_scrollback) 0 else 2), state.offset);
        var text: [512]u8 = undefined;
        try std.testing.expect(std.mem.indexOf(u8, try terminal.writeViewportText(&text), "eight") != null);
    }
}

test "incremental compression preserves cold history selection search and viewport" {
    var terminal = try Terminal.init(80, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("marker 中\r\n");
    try terminal.beginSelectionAnchor(.{ .x = 0, .y = 0 });
    defer terminal.endSelectionAnchor();
    try terminal.setDerivedSelection(.{ .x = 5, .y = 0 }, .cell, false);
    for (0..2000) |_| terminal.feed("repeated history with enough rows to occupy cold pages\r\n");
    const before = try terminal.scrollbar();
    const activity = try terminal.compressionActivity();
    var steps: usize = 0;
    while (try terminal.compressIncremental()) : (steps += 1) {
        try std.testing.expect(steps < 1000);
    }
    if (@import("builtin").os.tag == .macos) try std.testing.expect(steps > 0);
    try std.testing.expectEqual(activity, try terminal.compressionActivity());
    try std.testing.expectEqual(before, try terminal.scrollbar());
    const selected = try terminal.selectedTextAlloc(std.testing.allocator);
    defer std.testing.allocator.free(selected);
    try std.testing.expectEqualStrings("marker", selected);
    terminal.scrollViewport(-std.math.maxInt(isize));
    var text: [1024]u8 = undefined;
    try std.testing.expect(std.mem.startsWith(u8, try terminal.writeViewportText(&text), "marker 中\n"));
    var matches: std.ArrayList(SearchMatch) = .empty;
    defer matches.deinit(std.testing.allocator);
    var cache: Terminal.SearchCache = .{};
    defer cache.deinit(std.testing.allocator);
    try terminal.searchRowCached(std.testing.allocator, &cache, 0, "marker", &matches);
    try std.testing.expectEqual(@as(usize, 1), matches.items.len);
    try std.testing.expectEqual(@as(u32, 0), matches.items[0].row);
}

test "shift navigation pages and clamps history without leaking releases" {
    var terminal = try Terminal.init(20, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7");
    try std.testing.expect(try terminal.handleScrollbackKey(.page_up, .press, 1));
    try std.testing.expectEqual(@as(u64, 3), (try terminal.scrollbar()).offset);
    try std.testing.expect(try terminal.handleScrollbackKey(.page_up, .repeat, 1));
    try std.testing.expectEqual(@as(u64, 1), (try terminal.scrollbar()).offset);
    try std.testing.expect(try terminal.handleScrollbackKey(.page_up, .release, 0));
    try std.testing.expect(try terminal.handleScrollbackKey(.page_down, .press, 1));
    try std.testing.expectEqual(@as(u64, 3), (try terminal.scrollbar()).offset);
    try std.testing.expect(try terminal.handleScrollbackKey(.home, .press, 1));
    try std.testing.expectEqual(@as(u64, 0), (try terminal.scrollbar()).offset);
    try std.testing.expect(try terminal.handleScrollbackKey(.page_up, .press, 1));
    try std.testing.expectEqual(@as(u64, 0), (try terminal.scrollbar()).offset);
    try std.testing.expect(try terminal.handleScrollbackKey(.end, .press, 1));
    try std.testing.expectEqual(@as(u64, 5), (try terminal.scrollbar()).offset);
}

test "scrollback shortcuts preserve application key ownership and alternate screen input" {
    var terminal = try Terminal.init(20, 2, theme.rasmus);
    defer terminal.deinit();
    try std.testing.expect(!try terminal.handleScrollbackKey(.home, .press, 0));
    try std.testing.expect(!try terminal.handleScrollbackKey(.home, .repeat, 1));
    try std.testing.expect(!try terminal.handleScrollbackKey(.home, .release, 1));
    try std.testing.expect(!try terminal.handleScrollbackKey(.end, .press, 3));
    try std.testing.expect(try terminal.handleScrollbackKey(.page_up, .press, 1));
    terminal.feed("\x1b[?1049h");
    try std.testing.expect(try terminal.handleScrollbackKey(.page_up, .release, 1));
    try std.testing.expect(!try terminal.handleScrollbackKey(.page_down, .press, 1));
    terminal.feed("\x1b[?1049l");
    try std.testing.expect(!try terminal.handleScrollbackKey(.page_down, .release, 1));
    try std.testing.expect(try terminal.handleScrollbackKey(.home, .press, 1));
    terminal.setFocused(false);
    try std.testing.expect(!try terminal.handleScrollbackKey(.home, .release, 1));
}

test "OSC 133 primary prompts navigate through scrollback" {
    var terminal = try Terminal.init(12, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("\x1b]133;A\x07PS> \x1b]133;B\x07one\x1b]133;C\x07\r\nfirst\r\n\x1b]133;D;0\x07\x1b]133;A\x07PS> \x1b]133;B\x07two\x1b]133;C\x07\r\nsecond\r\n\x1b]133;D;0\x07\x1b]133;A\x07PS> ");

    try std.testing.expect(try terminal.navigatePrompt(false));
    const previous = try terminal.scrollbar();
    try std.testing.expect(previous.offset < previous.total - previous.len);
    try std.testing.expect(try terminal.navigatePrompt(true));
    const next = try terminal.scrollbar();
    try std.testing.expect(next.offset > previous.offset);
}

test "last command output uses OSC 133 semantic boundaries" {
    var terminal = try Terminal.init(20, 4, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("banner\r\n\x1b]133;A\x07PS> \x1b]133;B\x07echo one\x1b]133;C\x07\r\none\r\n\x1b]133;D;0\x07\x1b]133;A\x07PS> \x1b]133;B\x07echo two\x1b]133;C\x07\r\ntwo\r\n\x1b]133;D;0\x07\x1b]133;A\x07PS> ");

    const output = (try terminal.lastCommandOutputAlloc(std.testing.allocator)).?;
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualStrings("two", output);
}

test "empty latest OSC 133 command does not reuse older output" {
    var terminal = try Terminal.init(24, 5, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("\x1b]133;A\x07PS> \x1b]133;B\x07echo old\x1b]133;C\x07\r\nold\r\n\x1b]133;D;0\x07\x1b]133;A\x07PS> \x1b]133;B\x07\x1b]133;C\x07\r\n\x1b]133;D;0\x07\x1b]133;A\x07PS> ");
    try std.testing.expect((try terminal.lastCommandOutputAlloc(std.testing.allocator)) == null);
}

test "startup text is not command output for an empty integrated command" {
    var terminal = try Terminal.init(24, 4, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("startup banner\r\n\x1b]133;A\x07PS> \x1b]133;B\x07\x1b]133;C\x07\r\n\x1b]133;D;0\x07\x1b]133;A\x07PS> ");
    try std.testing.expect((try terminal.lastCommandOutputAlloc(std.testing.allocator)) == null);
}

test "text without semantic prompts has no command output" {
    var terminal = try Terminal.init(12, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("ordinary output");
    try std.testing.expect((try terminal.lastCommandOutputAlloc(std.testing.allocator)) == null);
}

test "search row resolves UTF-8 matches in scrollback screen coordinates" {
    var terminal = try Terminal.init(12, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("old needle\r\nnew\r\nlast needle");
    var matches = std.ArrayList(SearchMatch).empty;
    defer matches.deinit(std.testing.allocator);
    var scratch = Terminal.SearchScratch{};
    defer scratch.deinit(std.testing.allocator);
    const total = try terminal.totalRows();
    for (0..total) |row| try terminal.searchRow(std.testing.allocator, &scratch, @intCast(row), "needle", &matches);
    try std.testing.expectEqual(@as(usize, 2), matches.items.len);
    try std.testing.expectEqual(@as(u32, 0), matches.items[0].row);
    try std.testing.expectEqual(@as(u16, 4), matches.items[0].start);
}

test "cached search rows preserve text and byte-to-column mappings across queries" {
    var terminal = try Terminal.init(12, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("a\xc3\xa9 needle");
    var matches = std.ArrayList(SearchMatch).empty;
    defer matches.deinit(std.testing.allocator);
    var cache = Terminal.SearchCache{};
    defer cache.deinit(std.testing.allocator);

    try terminal.searchRowCached(std.testing.allocator, &cache, 0, "needle", &matches);
    try std.testing.expectEqual(@as(u16, 3), matches.items[0].start);
    const cached_text_pointer = cache.text.items.ptr;
    matches.clearRetainingCapacity();
    try terminal.searchRowCached(std.testing.allocator, &cache, 0, "\xc3\xa9", &matches);
    try std.testing.expectEqual(cached_text_pointer, cache.text.items.ptr);
    try std.testing.expectEqual(@as(u16, 1), matches.items[0].start);
    try std.testing.expectEqual(@as(u16, 2), matches.items[0].end);

    terminal.feed("\rchanged");
    cache.clear(std.testing.allocator);
    matches.clearRetainingCapacity();
    try terminal.searchRowCached(std.testing.allocator, &cache, 0, "changed", &matches);
    try std.testing.expectEqual(@as(usize, 1), matches.items.len);
    try std.testing.expectEqual(@as(u16, 0), matches.items[0].start);

    terminal.feed("\r\x1b[2K界 café");
    cache.clear(std.testing.allocator);
    matches.clearRetainingCapacity();
    try terminal.searchRowCached(std.testing.allocator, &cache, 0, "界 café", &matches);
    try std.testing.expectEqual(@as(usize, 1), matches.items.len);
    try std.testing.expectEqual(@as(u16, 0), matches.items[0].start);
    try std.testing.expectEqual(@as(u16, 7), matches.items[0].end);
    matches.clearRetainingCapacity();
    try terminal.searchRowCached(std.testing.allocator, &cache, 0, "界", &matches);
    try std.testing.expectEqual(@as(u16, 0), matches.items[0].start);
    try std.testing.expectEqual(@as(u16, 2), matches.items[0].end);
}

test "cached search uses smart case and crosses soft wraps" {
    var terminal = try Terminal.init(6, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("HelloWorld");
    var matches = std.ArrayList(SearchMatch).empty;
    defer matches.deinit(std.testing.allocator);
    var cache = Terminal.SearchCache{};
    defer cache.deinit(std.testing.allocator);
    const total = try terminal.totalRows();
    for (0..total) |row| try terminal.searchRowCached(std.testing.allocator, &cache, @intCast(row), "lowo", &matches);
    try std.testing.expectEqual(@as(usize, 2), matches.items.len);
    try std.testing.expectEqual(@as(u32, 0), matches.items[0].row);
    try std.testing.expectEqual(@as(u32, 1), matches.items[1].row);

    matches.clearRetainingCapacity();
    for (0..total) |row| try terminal.searchRowCached(std.testing.allocator, &cache, @intCast(row), "hello", &matches);
    try std.testing.expect(matches.items.len != 0);
    matches.clearRetainingCapacity();
    for (0..total) |row| try terminal.searchRowCached(std.testing.allocator, &cache, @intCast(row), "HELLO", &matches);
    try std.testing.expectEqual(@as(usize, 0), matches.items.len);

    terminal.feed("\x1b[2J\x1b[Habcde界X");
    cache.clear(std.testing.allocator);
    for (0..try terminal.totalRows()) |row| try terminal.searchRowCached(std.testing.allocator, &cache, @intCast(row), "e界X", &matches);
    try std.testing.expectEqualSlices(SearchMatch, &.{
        .{ .row = 0, .start = 4, .end = 5 },
        .{ .row = 1, .start = 0, .end = 3 },
    }, matches.items);
}

test "quote and logical line units derive stable selections" {
    var terminal = try Terminal.init(8, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("say 'hi'abcdefgh");
    try terminal.beginSelectionAnchor(.{ .x = 5, .y = 0 });
    try terminal.setDerivedSelection(.{ .x = 5, .y = 0 }, .quote, false);
    var selected = try terminal.selectedTextAlloc(std.testing.allocator);
    try std.testing.expectEqualStrings("hi", selected);
    std.testing.allocator.free(selected);
    terminal.endSelectionAnchor();

    try terminal.beginSelectionAnchor(.{ .x = 2, .y = 1 });
    try terminal.setDerivedSelection(.{ .x = 2, .y = 1 }, .logical_line, false);
    selected = try terminal.selectedTextAlloc(std.testing.allocator);
    defer std.testing.allocator.free(selected);
    try std.testing.expect(std.mem.indexOf(u8, selected, "abcdefgh") != null);
}

test "tracked selection can mutate after reflow" {
    var terminal = try Terminal.init(8, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("abcdefghijklmnop");
    try terminal.beginSelectionAnchor(.{ .x = 2, .y = 0 });
    defer terminal.endSelectionAnchor();
    try terminal.setDerivedSelection(.{ .x = 5, .y = 1 }, .cell, false);

    try terminal.resize(5, 4, 9, 18);
    try terminal.setDerivedSelection(.{ .x = 4, .y = 2 }, .cell, false);
    const selected = try terminal.selectedTextAlloc(std.testing.allocator);
    defer std.testing.allocator.free(selected);

    try std.testing.expectEqualStrings("cdefghijklmno", selected);
}

test "wide cell tails do not add spaces to viewport text" {
    var terminal = try Terminal.init(8, 2, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("中X");
    var buffer: [64]u8 = undefined;
    const viewport = try terminal.writeViewportText(&buffer);

    try std.testing.expectEqualStrings("中X", viewport);
}

test "selected text follows a forward or backward viewport range" {
    var terminal = try Terminal.init(8, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("abcdef\r\nsecond\r\nthird");

    try terminal.setSelection(.{
        .anchor = .{ .x = 2, .y = 0 },
        .focus = .{ .x = 2, .y = 1 },
    });
    const forward = try terminal.selectedTextAlloc(std.testing.allocator);
    defer std.testing.allocator.free(forward);
    try std.testing.expectEqualStrings("cdef\nsec", forward);

    try terminal.setSelection(.{
        .anchor = .{ .x = 2, .y = 1 },
        .focus = .{ .x = 2, .y = 0 },
    });
    const backward = try terminal.selectedTextAlloc(std.testing.allocator);
    defer std.testing.allocator.free(backward);
    try std.testing.expectEqualStrings(forward, backward);
}

test "selecting either half of a wide cell copies the grapheme once" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("中X");

    try terminal.setSelection(.{
        .anchor = .{ .x = 1, .y = 0 },
        .focus = .{ .x = 1, .y = 0 },
    });
    const selected = try terminal.selectedTextAlloc(std.testing.allocator);
    defer std.testing.allocator.free(selected);
    try std.testing.expectEqualStrings("中", selected);
}

test "selected text excludes ANSI escape sequences" {
    var terminal = try Terminal.init(8, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("\x1b[31mred\x1b[0m plain");

    try terminal.setSelection(.{
        .anchor = .{ .x = 0, .y = 0 },
        .focus = .{ .x = 7, .y = 0 },
    });
    const selected = try terminal.selectedTextAlloc(std.testing.allocator);
    defer std.testing.allocator.free(selected);
    try std.testing.expectEqualStrings("red plai", selected);
}

test "resolves OSC 8 and detected links at viewport cells" {
    var terminal = try Terminal.init(80, 4, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("\x1b]8;;https://example.com/target\x1b\\label\x1b]8;;\x1b\\\r\nvisit https://ziglang.org/docs now");

    const explicit = (try terminal.linkAtAlloc(std.testing.allocator, .{ .x = 2, .y = 0 })).?;
    defer std.testing.allocator.free(explicit.uri);
    try std.testing.expectEqualStrings("https://example.com/target", explicit.uri);
    try std.testing.expectEqual(@as(u16, 0), explicit.start_column);
    try std.testing.expectEqual(@as(u16, 5), explicit.end_column);

    const detected = (try terminal.linkAtAlloc(std.testing.allocator, .{ .x = 12, .y = 1 })).?;
    defer std.testing.allocator.free(detected.uri);
    try std.testing.expectEqualStrings("https://ziglang.org/docs", detected.uri);
}

test "link lookup rejects points outside the viewport" {
    var terminal = try Terminal.init(80, 4, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("https://example.com");

    try std.testing.expect(try terminal.linkAtAlloc(std.testing.allocator, .{ .x = 80, .y = 0 }) == null);
    try std.testing.expect(try terminal.linkAtAlloc(std.testing.allocator, .{ .x = 0, .y = 4 }) == null);
}

test "hover cache retains hits and misses and follows content geometry viewport and session" {
    const allocator = std.testing.allocator;
    var terminal = try Terminal.init(40, 2, theme.rasmus);
    defer terminal.deinit();
    try terminal.setFractionalScrolling(true);
    var cache = Terminal.LinkCache{};
    defer cache.deinit(allocator);
    terminal.feed("https://first.invalid\r\nno link");
    const point: Terminal.Point = .{ .x = 3, .y = 0 };
    const first = (try cache.lookup(allocator, &terminal, point)).?;
    try std.testing.expectEqualStrings("https://first.invalid", first.uri);
    try std.testing.expectEqual(@as(u8, 0), first.uri.ptr[first.uri.len]);
    const revision = cache.revision;
    try std.testing.expectEqualStrings("https://first.invalid", (try cache.lookup(std.testing.failing_allocator, &terminal, point)).?.uri);
    try std.testing.expectEqual(revision, cache.revision);
    // A different point must be evaluated, but can reuse all URI/row capacity.
    try std.testing.expectEqualStrings("https://first.invalid", (try cache.lookup(std.testing.failing_allocator, &terminal, .{ .x = 4, .y = 0 })).?.uri);
    try std.testing.expect(cache.revision != revision);
    const missing: Terminal.Point = .{ .x = 3, .y = 1 };
    try std.testing.expect(try cache.lookup(allocator, &terminal, missing) == null);
    const miss_revision = cache.revision;
    try std.testing.expect(try cache.lookup(std.testing.failing_allocator, &terminal, missing) == null);
    try std.testing.expectEqual(miss_revision, cache.revision);

    terminal.feed("\r\x1b]8;;https://target.invalid\x07label\x1b]8;;\x07");
    const explicit = (try cache.lookup(allocator, &terminal, missing)).?;
    try std.testing.expectEqualStrings("https://target.invalid", explicit.uri);
    try std.testing.expectEqual(@as(u16, 5), explicit.end_column);
    cache.invalidate(); // Modifier/consumer lifecycle change.
    const before_invalidation = cache.revision;
    _ = try cache.lookup(allocator, &terminal, missing);
    try std.testing.expect(cache.revision != before_invalidation);
    try terminal.resize(40, 1, 9, 19);
    try std.testing.expect(try cache.lookup(allocator, &terminal, missing) == null);
    terminal.scrollViewport(-1);
    try std.testing.expectEqualStrings("https://first.invalid", (try cache.lookup(allocator, &terminal, point)).?.uri);

    // The overscan row becomes addressable with fractional scrolling, without
    // any whole-row movement or content-generation change.
    try std.testing.expect(try cache.lookup(allocator, &terminal, missing) == null);
    try std.testing.expect(try terminal.scrollViewportFractional(0.25));
    try std.testing.expectEqualStrings("https://target.invalid", (try cache.lookup(allocator, &terminal, missing)).?.uri);
    var other = try Terminal.init(40, 2, theme.rasmus);
    defer other.deinit();
    other.feed("https://other.invalid");
    try std.testing.expectEqualStrings("https://other.invalid", (try cache.lookup(allocator, &other, point)).?.uri);
}

test "link hints label visible OSC and detected links from bottom to top" {
    var terminal = try Terminal.init(40, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("\x1b]8;;https://old.example\x1b\\old\x1b]8;;\x1b\\\r\nhttps://new.example");
    const candidates = try terminal.linkHintsAlloc(std.testing.allocator);
    defer hint.deinitCandidates(std.testing.allocator, candidates);
    try std.testing.expectEqual(@as(usize, 2), candidates.len);
    try std.testing.expectEqualStrings("s", candidates[0].labelSlice());
    try std.testing.expectEqualStrings("a", candidates[1].labelSlice());
}

test "shrinking rows and columns keeps a bottom-row cursor in bounds" {
    var terminal = try Terminal.init(80, 24, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("\x1b[24;1HX");
    try terminal.resize(79, 20, 9, 18);
    try std.testing.expectEqual(@as(u16, 79), terminal.columns);
    try std.testing.expectEqual(@as(u16, 20), terminal.rows);
}

test "resize pull policy preserves history on row growth and survives RIS" {
    // Leaving the policy unset exercises the default used by macOS.
    for ([_]bool{ false, true }) |conpty| {
        var terminal = try Terminal.init(8, 3, theme.rasmus);
        defer terminal.deinit();
        if (conpty) try terminal.setResizePullScrollback(false);
        terminal.feed("\x1bc");
        terminal.feed("one\r\ntwo\r\nthree\r\nfour\r\nfive");
        try terminal.resize(8, 2, 9, 18);
        try terminal.resize(8, 4, 9, 18);

        var buffer: [256]u8 = undefined;
        try std.testing.expectEqualStrings(
            if (conpty) "four\nfive" else "two\nthree\nfour\nfive",
            try terminal.writeViewportText(&buffer),
        );
        var renderer = TestRenderer{};
        try terminal.renderViewport(&renderer);
        try std.testing.expectEqual(@as(u16, 4), renderer.frame.?.cursor_x);
        try std.testing.expectEqual(@as(u16, if (conpty) 1 else 3), renderer.frame.?.cursor_y);
        try std.testing.expectEqual(@as(u64, if (conpty) 3 else 1), (try terminal.scrollbar()).offset);

        // Suppressing pulls must retain history, not discard it.
        terminal.scrollViewport(-100);
        try std.testing.expectEqualStrings("one\ntwo\nthree\nfour", try terminal.writeViewportText(&buffer));
    }
}

test "ConPTY resize reflows active text without pulling wholly historical lines" {
    // With two rows, the wrapped line straddles history and the active area;
    // with three, the whole wrapped line is active. Both must still reflow.
    for ([_]u16{ 3, 2 }) |rows| {
        var terminal = try Terminal.init(4, rows, theme.rasmus);
        defer terminal.deinit();
        try terminal.setResizePullScrollback(false);
        terminal.feed("OLD\r\nabcdefgh\r\nZ");

        var buffer: [256]u8 = undefined;
        for (0..3) |_| {
            try terminal.resize(8, rows, 9, 18);
            try std.testing.expectEqualStrings("abcdefgh\nZ", try terminal.writeViewportText(&buffer));
            var renderer = TestRenderer{};
            try terminal.renderViewport(&renderer);
            try std.testing.expectEqual(@as(u16, 1), renderer.frame.?.cursor_x);
            try std.testing.expectEqual(@as(u16, 1), renderer.frame.?.cursor_y);
            try std.testing.expectEqual(@as(u64, 1), (try terminal.scrollbar()).offset);

            try terminal.resize(4, rows, 9, 18);
            try std.testing.expectEqualStrings(
                if (rows == 3) "abcd\nefgh\nZ" else "efgh\nZ",
                try terminal.writeViewportText(&buffer),
            );
            try terminal.renderViewport(&renderer);
            try std.testing.expectEqual(rows - 1, renderer.frame.?.cursor_y);
        }
        terminal.scrollViewport(-100);
        try std.testing.expectEqualStrings(
            if (rows == 3) "OLD\nabcd\nefgh" else "OLD\nabcd",
            try terminal.writeViewportText(&buffer),
        );
    }
}

test "default resize policy can reveal history during column reflow" {
    var terminal = try Terminal.init(4, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("OLD\r\nabcdefgh\r\nZ");
    try terminal.resize(8, 3, 9, 18);
    var buffer: [256]u8 = undefined;
    try std.testing.expectEqualStrings("OLD\nabcdefgh\nZ", try terminal.writeViewportText(&buffer));
    var renderer = TestRenderer{};
    try terminal.renderViewport(&renderer);
    try std.testing.expectEqual(@as(u16, 1), renderer.frame.?.cursor_x);
    try std.testing.expectEqual(@as(u16, 2), renderer.frame.?.cursor_y);
}

test "render state resolves ANSI colors through the Rasmus theme" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("\x1b[31mX");
    var renderer = TestRenderer{};
    try terminal.renderViewport(&renderer);

    try std.testing.expectEqual(theme.rasmus.background, renderer.frame.?.background);
    try std.testing.expectEqual(theme.rasmus.ansi[1], renderer.x_foreground.?);
}

test "intense text style controls bold weight and bright ANSI colors" {
    inline for (.{
        .{ .style = Terminal.IntenseTextStyle.bold, .foreground = theme.rasmus.ansi[1], .bold = true },
        .{ .style = Terminal.IntenseTextStyle.all, .foreground = theme.rasmus.ansi[9], .bold = true },
        .{ .style = Terminal.IntenseTextStyle.bright, .foreground = theme.rasmus.ansi[9], .bold = false },
    }) |expected| {
        var terminal = try Terminal.init(4, 2, theme.rasmus);
        defer terminal.deinit();
        terminal.setIntenseTextStyle(expected.style);
        terminal.feed("\x1b[1;31mX");
        var renderer = TestRenderer{};
        try terminal.renderViewport(&renderer);
        try std.testing.expectEqual(expected.foreground, renderer.x_foreground.?);
        try std.testing.expectEqual(expected.bold, renderer.x_bold);
    }
}

test "bright-only intense text falls back to bold for RGB colors" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.setIntenseTextStyle(.bright);
    terminal.feed("\x1b[1;38;2;10;20;30mX");
    var renderer = TestRenderer{};
    try terminal.renderViewport(&renderer);
    try std.testing.expectEqual(theme.Color{ .red = 10, .green = 20, .blue = 30 }, renderer.x_foreground.?);
    try std.testing.expect(renderer.x_bold);
}

test "bright intense text promotes a matching default foreground" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.setIntenseTextStyle(.bright);
    terminal.feed("\x1b[1mX");
    var renderer = TestRenderer{};
    try terminal.renderViewport(&renderer);
    try std.testing.expectEqual(theme.rasmus.ansi[15], renderer.x_foreground.?);
    try std.testing.expect(!renderer.x_bold);
}

test "changing intense text style rebuilds render snapshots" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("\x1b[1;31mX");
    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);

    terminal.setIntenseTextStyle(.bright);
    try snapshot.capture(std.testing.allocator, &terminal);
    var renderer = TestRenderer{};
    snapshot.replay(&renderer);
    try std.testing.expectEqual(theme.rasmus.ansi[9], renderer.x_foreground.?);
    try std.testing.expect(!renderer.x_bold);
}

test "scrollback limit can be updated after initialization" {
    var terminal = try Terminal.init(8, 2, theme.rasmus);
    defer terminal.deinit();
    try terminal.setScrollbackSize(25_000);
}

test "render snapshot retains padding extension safety facts" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expect(snapshot.rows.items[0].metadata.never_extend_background);

    terminal.feed("\x1b[41m\x1b[2K");
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expect(!snapshot.rows.items[0].metadata.never_extend_background);
}

test "Powerline glyph ranges are recognized for padding extension" {
    try std.testing.expect(isPowerline(0xe0b0));
    try std.testing.expect(isPowerline(0xe0c8));
    try std.testing.expect(isPowerline(0xe0ca));
    try std.testing.expect(isPowerline(0xe0d4));
    try std.testing.expect(!isPowerline(0xe0c9));
    try std.testing.expect(!isPowerline('A'));
}

test "background erase after soft wrap remains reflow content" {
    var terminal = try Terminal.init(8, 3, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("\x1b[41mabcdefghij\x1b[K\x1b[0m");

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    for (snapshot.cells.items[8..16]) |cell| {
        try std.testing.expectEqual(theme.rasmus.ansi[1], cell.background);
    }
    for (snapshot.cells.items[10..16]) |cell| {
        try std.testing.expectEqual(@as(u8, 0), cell.codepoint_count);
    }

    try terminal.resize(12, 3, 9, 18);
    try snapshot.capture(std.testing.allocator, &terminal);
    for (snapshot.cells.items[10..16]) |cell| {
        try std.testing.expectEqual(theme.rasmus.ansi[1], cell.background);
        try std.testing.expectEqual(@as(u8, 0), cell.codepoint_count);
    }
}

test "ls background does not create blank cells across repeated reflow" {
    var terminal = try Terminal.init(90, 12, theme.rasmus);
    defer terminal.deinit();

    for (0..40) |_| {
        terminal.feed(
            "drwxrwxrwx 2 iain iain 123456789 Jul 28 08:27 " ++
                "\x1b[0m\x1b[30;42m" ++
                "zig-x86_64-windows-0.10.1-backup-20240728-2" ++
                "\x1b[0m\x1b[K\r\n",
        );
    }

    for (0..4) |_| {
        for ([_]u16{ 54, 74, 44, 79, 90 }) |columns| {
            try terminal.resize(columns, 12, 9, 18);

            var snapshot = Terminal.RenderSnapshot{};
            defer snapshot.deinit(std.testing.allocator);
            try snapshot.capture(std.testing.allocator, &terminal);
            for (snapshot.cells.items, 0..) |cell, index| {
                if (std.meta.eql(theme.rasmus.ansi[2], cell.background)) {
                    try std.testing.expect(cell.codepoint_count != 0);
                    const row = &snapshot.rows.items[index / snapshot.columns()];
                    try std.testing.expect(cell.codepoints(row)[0] != ' ');
                }
            }
        }
    }
}

test "ls symlink target background does not create blank cells across reflow" {
    var terminal = try Terminal.init(160, 12, theme.rasmus);
    defer terminal.deinit();

    for (0..20) |_| {
        terminal.feed(
            "lrwxrwxrwx 1 iain iain 69 Dec 16 2025 " ++
                "\x1b[0m\x1b[01;36mNetHood\x1b[0m -> " ++
                "\x1b[34;42m'/mnt/c/Users/Iain/AppData/Roaming/Microsoft/Windows/Network Shortcuts'" ++
                "\x1b[0m\r\n",
        );
    }

    for (0..4) |_| {
        for ([_]struct { columns: u16, rows: u16 }{
            .{ .columns = 96, .rows = 30 },
            .{ .columns = 54, .rows = 12 },
            .{ .columns = 120, .rows = 36 },
            .{ .columns = 44, .rows = 11 },
            .{ .columns = 160, .rows = 40 },
        }) |size| {
            try terminal.resize(size.columns, size.rows, 9, 18);

            var snapshot = Terminal.RenderSnapshot{};
            defer snapshot.deinit(std.testing.allocator);
            try snapshot.capture(std.testing.allocator, &terminal);
            for (snapshot.cells.items, 0..) |cell, index| {
                if (std.meta.eql(theme.rasmus.ansi[2], cell.background)) {
                    try std.testing.expect(cell.codepoint_count != 0);
                    const row = &snapshot.rows.items[index / snapshot.columns()];
                    if (cell.codepoints(row)[0] == ' ') {
                        const x = index % snapshot.columns();
                        try std.testing.expect(x > 0 and x + 1 < snapshot.columns());
                        try std.testing.expectEqual(@as(u32, 'k'), snapshot.cells.items[index - 1].codepoints(row)[0]);
                        try std.testing.expectEqual(@as(u32, 'S'), snapshot.cells.items[index + 1].codepoints(row)[0]);
                    }
                }
            }
        }
    }
}

test "render state exposes the requested cursor style" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("\x1b[5 q");
    var renderer = TestRenderer{};
    try terminal.renderViewport(&renderer);
    try std.testing.expectEqual(Terminal.Frame.CursorStyle.bar, renderer.frame.?.cursor_style);

    terminal.feed("\x1b[3 q");
    try terminal.renderViewport(&renderer);
    try std.testing.expectEqual(Terminal.Frame.CursorStyle.underline, renderer.frame.?.cursor_style);
}

test "render state normalizes a cursor on a wide cell tail" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("中\x1b[D");
    var renderer = TestRenderer{};
    try terminal.renderViewport(&renderer);
    try std.testing.expectEqual(@as(u16, 0), renderer.frame.?.cursor_x);
    try std.testing.expectEqual(@as(u8, 2), renderer.frame.?.cursor_columns);
}

test "render state exposes text decorations and wide occupancy" {
    var terminal = try Terminal.init(8, 2, theme.rasmus);
    defer terminal.deinit();

    terminal.feed("\x1b[1;2;3;4;9;53;58;2;10;20;30mX\x1b[0m中");
    var renderer = TestRenderer{};
    try terminal.renderViewport(&renderer);

    try std.testing.expect(renderer.x_bold);
    try std.testing.expect(renderer.x_italic);
    try std.testing.expect(renderer.x_faint);
    try std.testing.expect(renderer.x_strikethrough);
    try std.testing.expect(renderer.x_overline);
    try std.testing.expectEqual(@as(u8, 1), renderer.x_underline);
    try std.testing.expectEqual(theme.Color{ .red = 10, .green = 20, .blue = 30 }, renderer.x_underline_color.?);
    try std.testing.expectEqual(@as(usize, 1), renderer.wide_cells);
    try std.testing.expectEqual(@as(usize, 1), renderer.wide_tails);
}

test "render state exposes every underline style" {
    const cases = [_]struct {
        sequence: []const u8,
        expected: u8,
    }{
        .{ .sequence = "\x1b[4mX", .expected = 1 },
        .{ .sequence = "\x1b[4:2mX", .expected = 2 },
        .{ .sequence = "\x1b[4:3mX", .expected = 3 },
        .{ .sequence = "\x1b[4:4mX", .expected = 4 },
        .{ .sequence = "\x1b[4:5mX", .expected = 5 },
    };

    for (cases) |case| {
        var terminal = try Terminal.init(2, 1, theme.rasmus);
        defer terminal.deinit();
        terminal.feed(case.sequence);

        var renderer = TestRenderer{};
        try terminal.renderViewport(&renderer);
        try std.testing.expectEqual(case.expected, renderer.x_underline);
    }
}

test "render snapshots own cell graphemes" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("X");

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    terminal.feed("\rY");

    var renderer = TestRenderer{};
    snapshot.replay(&renderer);
    try std.testing.expectEqual(theme.rasmus.foreground, renderer.x_foreground.?);
}

test "Kitty placements sort by z then image ID" {
    const Placement = Terminal.RenderSnapshot.Placement;
    const base: Placement = .{
        .image_index = 0,
        .image_id = 4,
        .source_x = 0,
        .source_y = 0,
        .source_width = 1,
        .source_height = 1,
        .pixel_width = 1,
        .pixel_height = 1,
        .viewport_col = 0,
        .viewport_row = 0,
        .x_offset = 0,
        .y_offset = 0,
        .z = 2,
    };
    var lower_z = base;
    lower_z.z = 1;
    var lower_id = base;
    lower_id.image_id = 3;
    var placements = [_]Placement{ base, lower_id, lower_z };
    Terminal.RenderSnapshot.sortPlacements(&placements);
    try std.testing.expectEqual(@as(i32, 1), placements[0].z);
    try std.testing.expectEqual(@as(u32, 3), placements[1].image_id);
    try std.testing.expectEqual(@as(u32, 4), placements[2].image_id);
}

test "image snapshots reuse content across text output and refresh replacement, movement and deletion" {
    const allocator = std.testing.allocator;
    var terminal = try Terminal.init(12, 4, theme.rasmus);
    defer terminal.deinit();
    try terminal.resize(12, 4, 8, 16);
    terminal.feed("\x1b_Gf=32,s=1,v=1,a=T,i=1,c=1,r=1;/wAA/w==\x1b\\");
    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(allocator);
    try snapshot.capture(allocator, &terminal);
    try std.testing.expect(snapshot.images_changed);
    // Warm both retained placement buffers before denying further allocation.
    terminal.feed("\x1b[4;1HX");
    try snapshot.capture(allocator, &terminal);
    for (0..8) |iteration| {
        terminal.feed(if (iteration % 2 == 0) "\rY" else "\rX");
        try snapshot.capture(std.testing.failing_allocator, &terminal);
        try std.testing.expect(!snapshot.images_changed);
        try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, snapshot.images.items[0].pixels);
    }
    terminal.feed("\x1b_Gf=32,s=1,v=1,a=T,i=1,c=1,r=1;AP8A/w==\x1b\\");
    try snapshot.capture(allocator, &terminal);
    try std.testing.expect(snapshot.images_changed);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, snapshot.images.items[0].pixels);
    const previous_row = snapshot.placements.items[snapshot.placements.items.len - 1].viewport_row;
    terminal.feed("\r\n");
    try snapshot.capture(allocator, &terminal);
    try std.testing.expect(snapshot.images_changed);
    try std.testing.expectEqual(previous_row - 1, snapshot.placements.items[snapshot.placements.items.len - 1].viewport_row);
    terminal.feed("\x1b_Ga=d,d=I,i=1\x1b\\");
    try snapshot.capture(allocator, &terminal);
    try std.testing.expect(snapshot.images_changed);
    try std.testing.expectEqual(@as(usize, 0), snapshot.images.items.len);
    try std.testing.expectEqual(@as(usize, 0), snapshot.placements.items.len);
}

test "render snapshots resolve Kitty Unicode placeholders" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    try terminal.resize(4, 2, 8, 16);
    terminal.feed("\x1b_Gf=32,s=1,v=1,a=t,i=1;/wAA/w==\x1b\\");
    terminal.feed("\x1b_Ga=p,i=1,U=1,c=1,r=1\x1b\\");
    terminal.feed("\x1b[38;2;0;0;1m\xf4\x8e\xbb\xae\xcc\x85\xcc\x85\x1b[39m");

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);

    try std.testing.expectEqual(@as(usize, 1), snapshot.images.items.len);
    try std.testing.expectEqual(@as(usize, 1), snapshot.placements.items.len);
    const image = snapshot.images.items[0];
    const placement = snapshot.placements.items[0];
    try std.testing.expectEqual(@as(u32, 1), image.image_id);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, image.pixels);
    try std.testing.expectEqual(@as(i32, 0), placement.viewport_col);
    try std.testing.expectEqual(@as(i32, 0), placement.viewport_row);
    try std.testing.expectEqual(@as(u32, 1), placement.source_width);
    try std.testing.expectEqual(@as(u32, 1), placement.source_height);
    try std.testing.expectEqual(@as(u32, 8), placement.pixel_width);
    try std.testing.expectEqual(@as(u32, 8), placement.pixel_height);
    try std.testing.expectEqual(@as(u32, 0), placement.x_offset);
    try std.testing.expectEqual(@as(u32, 4), placement.y_offset);
    try std.testing.expectEqual(@as(usize, 0), snapshot.cells.items[0].value(&snapshot.rows.items[0], 0, 0).codepoints.len);
}

test "render snapshots widen chunked zlib RGB images to opaque RGBA" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    try terminal.resize(4, 2, 8, 16);
    // As Amp sends images: zlib-compressed RGB in chunks, shown through
    // Unicode placeholders. The pixels are red, then blue.
    terminal.feed("\x1b_Gq=2,a=T,U=1,f=24,o=z,s=2,v=1,i=5,c=2,r=1,m=1;eJz7zwAE\x1b\\\x1b_Gm=0;/wEG/wH/\x1b\\");
    terminal.feed("\x1b[38;2;0;0;5m\xf4\x8e\xbb\xae\xcc\x85\xcc\x85\xf4\x8e\xbb\xae\xcc\x85\xcc\x8d\x1b[39m");

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);

    try std.testing.expectEqual(@as(usize, 1), snapshot.images.items.len);
    try std.testing.expectEqual(@as(u32, 5), snapshot.images.items[0].image_id);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 0, 255, 255 }, snapshot.images.items[0].pixels);
    try std.testing.expectEqual(@as(usize, 2), snapshot.placements.items.len);
}

test "Kitty Unicode placeholders resolve 32-bit image and placement IDs across cells" {
    var terminal = try Terminal.init(4, 3, theme.rasmus);
    defer terminal.deinit();
    try terminal.resize(4, 3, 8, 16);
    terminal.feed("\x1b_Gf=32,s=4,v=2,a=t,i=16777217;/wAA/wD/AP8AAP//////////AP8A/////wD//wAAAP8=\x1b\\");
    terminal.feed("\x1b_Ga=p,i=16777217,p=2,U=1,c=2,r=2\x1b\\");
    terminal.feed("\x1b[38;2;0;0;1;58;2;0;0;2m");
    terminal.feed("\xf4\x8e\xbb\xae\xcc\x85\xcc\x85\xcc\x8d\xf4\x8e\xbb\xae\xcc\x85\xcc\x8d\xcc\x8d\r\n");
    terminal.feed("\xf4\x8e\xbb\xae\xcc\x8d\xcc\x85\xcc\x8d\xf4\x8e\xbb\xae\xcc\x8d\xcc\x8d\xcc\x8d\x1b[39;59m");

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);

    try std.testing.expectEqual(@as(usize, 1), snapshot.images.items.len);
    try std.testing.expectEqual(@as(u32, 16_777_217), snapshot.images.items[0].image_id);
    try std.testing.expectEqual(@as(usize, 4), snapshot.placements.items.len);
    for (snapshot.placements.items, 0..) |placement, index| {
        try std.testing.expectEqual(@as(u32, 2), placement.source_width);
        try std.testing.expectEqual(@as(u32, 1), placement.source_height);
        try std.testing.expectEqual(@as(u32, 8), placement.pixel_width);
        try std.testing.expectEqual(@as(u32, 4), placement.pixel_height);
        try std.testing.expectEqual(@as(i32, @intCast(index % 2)), placement.viewport_col);
        try std.testing.expectEqual(@as(i32, @intCast(index / 2)), placement.viewport_row);
        try std.testing.expectEqual(@as(u32, if (index < 2) 12 else 0), placement.y_offset);
    }
}

test "render snapshots preserve clean rows during incremental capture" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("A\r\nB");

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    terminal.feed("\rC");
    try snapshot.capture(std.testing.allocator, &terminal);

    try std.testing.expect(snapshot.rows.items[1].dirty);
    try std.testing.expectEqual(@as(u32, 'A'), snapshot.cells.items[0].codepoints(&snapshot.rows.items[0])[0]);
    try std.testing.expectEqual(@as(u32, 'C'), snapshot.cells.items[4].codepoints(&snapshot.rows.items[1])[0]);
    try std.testing.expectEqual(@as(usize, 8), snapshot.cells.items.len);
}

test "incremental snapshots follow styled rows while the viewport scrolls" {
    var terminal = try Terminal.init(72, 8, theme.rasmus);
    defer terminal.deinit();

    var incremental = Terminal.RenderSnapshot{};
    defer incremental.deinit(std.testing.allocator);
    try incremental.capture(std.testing.allocator, &terminal);

    const command = "for i in {1..20}; do printf '\\033[34;42m''/mnt/c/Users/Iain/AppData/Roaming/Microsoft/Windows/Network Shortcuts''\\033[0m\\n'; done";
    for (command) |byte| {
        terminal.feed(&.{byte});
        try incremental.capture(std.testing.allocator, &terminal);
    }
    terminal.feed("\r\n");

    for (0..20) |_| {
        terminal.feed(
            "\x1b[34;42m'/mnt/c/Users/Iain/AppData/Roaming/Microsoft/Windows/Network Shortcuts'" ++
                "\x1b[0m\r\n",
        );
        try incremental.capture(std.testing.allocator, &terminal);

        var full = Terminal.RenderSnapshot{};
        defer full.deinit(std.testing.allocator);
        try full.capture(std.testing.allocator, &terminal);
        try expectSnapshotsEqual(&full, &incremental);
    }
}

test "repeated prompt reflow keeps incremental and full snapshots identical" {
    var terminal = try Terminal.init(52, 8, theme.rasmus);
    defer terminal.deinit();
    terminal.feed(
        "\x1b]133;A\x07" ++
            "\x1b[01;32miain@DESKTOP-2P0L7VP\x1b[00m:" ++
            "\x1b[01;34m/mnt/c/Users/Iain/zigonaut\x1b[00m$ " ++
            "\x1b]133;B\x07",
    );

    var incremental = Terminal.RenderSnapshot{};
    defer incremental.deinit(std.testing.allocator);
    try incremental.capture(std.testing.allocator, &terminal);

    var cycle: usize = 0;
    while (cycle < 4) : (cycle += 1) {
        for ([_]struct { columns: u16, rows: u16 }{
            .{ .columns = 13, .rows = 4 },
            .{ .columns = 52, .rows = 8 },
        }) |size| {
            try terminal.resize(size.columns, size.rows, 9, 18);
            try incremental.capture(std.testing.allocator, &terminal);

            var full = Terminal.RenderSnapshot{};
            try full.capture(std.testing.allocator, &terminal);
            defer full.deinit(std.testing.allocator);
            try expectSnapshotsEqual(&full, &incremental);
        }
    }

    var text: [512]u8 = undefined;
    const viewport = try terminal.writeViewportText(&text);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, viewport, "iain@DESKTOP-2P0L7VP"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, viewport, "/mnt/c/Users/Iain/zigonaut"));
}

test "coalesced symlink reflow keeps incremental and full snapshots identical" {
    var terminal = try Terminal.init(160, 30, theme.rasmus);
    defer terminal.deinit();
    for (0..20) |_| {
        terminal.feed(
            "lrwxrwxrwx 1 iain iain 69 Dec 16 2025 " ++
                "\x1b[0m\x1b[01;36mNetHood\x1b[0m -> " ++
                "\x1b[34;42m'/mnt/c/Users/Iain/AppData/Roaming/Microsoft/Windows/Network Shortcuts'" ++
                "\x1b[0m\r\n",
        );
    }

    var incremental = Terminal.RenderSnapshot{};
    defer incremental.deinit(std.testing.allocator);
    try incremental.capture(std.testing.allocator, &terminal);

    // Window paints are coalesced, so multiple terminal resizes can happen
    // before the next snapshot capture. Returning to the original dimensions
    // must not make the stale snapshot eligible for incremental refresh.
    for (0..8) |_| {
        try terminal.resize(96, 24, 9, 18);
        try terminal.resize(44, 11, 9, 18);
        try terminal.resize(120, 36, 9, 18);
        try terminal.resize(54, 12, 9, 18);
        try terminal.resize(160, 30, 9, 18);
    }
    try incremental.capture(std.testing.allocator, &terminal);

    var full = Terminal.RenderSnapshot{};
    defer full.deinit(std.testing.allocator);
    try full.capture(std.testing.allocator, &terminal);
    try expectSnapshotsEqual(&full, &incremental);
}

test "incremental snapshots refresh cursor-only frame changes" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("A");

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    terminal.feed("\x1b[2;3H\x1b[?25l");
    try snapshot.capture(std.testing.allocator, &terminal);

    try std.testing.expect(snapshot.rows.items[0].dirty);
    try std.testing.expect(snapshot.rows.items[1].dirty);
    try std.testing.expectEqual(@as(u16, 2), snapshot.frame.?.cursor_x);
    try std.testing.expectEqual(@as(u16, 1), snapshot.frame.?.cursor_y);
    try std.testing.expect(!snapshot.frame.?.cursor_visible);
    try std.testing.expectEqual(@as(u32, 'A'), snapshot.cells.items[0].codepoints(&snapshot.rows.items[0])[0]);
}

test "OSC 22 preserves accepted mouse shapes and refreshes snapshots without cell changes" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expectEqual(Terminal.MouseShape.text, snapshot.frame.?.mouse_shape);
    const original_hash = snapshot.row_hashes.items[0];
    const original_cursor = snapshot.frame.?.cursor_style;

    terminal.feed("\x1b]22;cross");
    try std.testing.expectEqual(Terminal.MouseShape.text, terminal.mouse_shape);
    terminal.feed("hair\x1b\\");
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expectEqual(Terminal.MouseShape.crosshair, snapshot.frame.?.mouse_shape);
    try std.testing.expectEqual(original_hash, snapshot.row_hashes.items[0]);
    try std.testing.expectEqual(original_cursor, snapshot.frame.?.cursor_style);

    terminal.feed("\x1b]22;not-a-cursor\x07");
    try std.testing.expectEqual(Terminal.MouseShape.crosshair, terminal.mouse_shape);
    terminal.feed("\x1b]22;default\x07");
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expectEqual(Terminal.MouseShape.default, snapshot.frame.?.mouse_shape);
    terminal.feed("\x1b]22;\x07");
    try snapshot.capture(std.testing.allocator, &terminal);
    try std.testing.expectEqual(Terminal.MouseShape.text, snapshot.frame.?.mouse_shape);
}

test "incremental snapshots refresh all cells after global color changes" {
    var terminal = try Terminal.init(4, 2, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("AB");

    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    const previous = snapshot.frame.?;
    terminal.feed("\x1b[?5h");
    try snapshot.capture(std.testing.allocator, &terminal);

    try std.testing.expectEqual(previous.foreground, snapshot.frame.?.background);
    try std.testing.expectEqual(previous.background, snapshot.frame.?.foreground);
    for (snapshot.cells.items) |*cell| {
        try std.testing.expectEqual(snapshot.frame.?.foreground, cell.foreground);
        try std.testing.expectEqual(snapshot.frame.?.background, cell.background);
    }
}

test "libghostty encodes navigation keys" {
    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();

    var buffer: [64]u8 = undefined;
    const encoded = try terminal.encodeKey(.arrow_up, .press, 0, 0, "", 0, &buffer);
    try std.testing.expectEqualStrings("\x1b[A", encoded);
}

test "libghostty encodes physical special and function keys" {
    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();

    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("\x1b", try terminal.encodeKey(.escape, .press, 0, 0, "", 0, &buffer));
    try std.testing.expectEqualStrings("\x1b[2~", try terminal.encodeKey(.insert, .press, 0, 0, "", 0, &buffer));
    try std.testing.expectEqualStrings("\x1bOP", try terminal.encodeKey(.f1, .press, 0, 0, "", 0, &buffer));
    try std.testing.expectEqual(@as(usize, 0), (try terminal.encodeKey(.f1, .release, 0, 0, "", 0, &buffer)).len);
}

test "libghostty emits key releases when the terminal requests them" {
    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("\x1b[>2u");

    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("a", try terminal.encodeKey(.a, .press, 0, 0, "a", 'a', &buffer));
    try std.testing.expectEqualStrings("\x1b[97;1:3u", try terminal.encodeKey(.a, .release, 0, 0, "", 'a', &buffer));
}

test "libghostty preserves shifted punctuation with enhanced keyboard reporting" {
    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("\x1b[>1u");

    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings(":", try terminal.encodeKey(
        .semicolon,
        .press,
        Terminal.Modifier.shift,
        Terminal.Modifier.shift,
        ":",
        ';',
        &buffer,
    ));
}

test "libghostty encodes control from logical text" {
    var terminal = try Terminal.init(20, 3, theme.rasmus);
    defer terminal.deinit();

    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("\x03", try terminal.encodeKey(
        .c,
        .press,
        Terminal.Modifier.control,
        0,
        "c",
        'c',
        &buffer,
    ));
}

const TestRenderer = struct {
    frame: ?Terminal.Frame = null,
    x_foreground: ?theme.Color = null,
    x_underline_color: ?theme.Color = null,
    x_bold: bool = false,
    x_italic: bool = false,
    x_faint: bool = false,
    x_strikethrough: bool = false,
    x_overline: bool = false,
    x_underline: u8 = 0,
    wide_cells: usize = 0,
    wide_tails: usize = 0,

    pub fn beginFrame(self: *TestRenderer, frame: Terminal.Frame) void {
        self.frame = frame;
    }

    pub fn beginRow(_: *TestRenderer, _: u16) void {}

    pub fn drawCell(self: *TestRenderer, cell: Terminal.Cell) void {
        if (cell.codepoints.len == 1 and cell.codepoints[0] == 'X') {
            self.x_foreground = cell.foreground;
            self.x_underline_color = cell.underline_color;
            self.x_bold = cell.bold;
            self.x_italic = cell.italic;
            self.x_faint = cell.faint;
            self.x_strikethrough = cell.strikethrough;
            self.x_overline = cell.overline;
            self.x_underline = cell.underline;
        }
        if (cell.occupancy == .wide) self.wide_cells += 1;
        if (cell.occupancy == .wide_tail) self.wide_tails += 1;
    }

    pub fn endRow(_: *TestRenderer, _: u16) void {}

    pub fn drawImage(_: *TestRenderer, _: Terminal.Image) void {}

    pub fn endFrame(_: *TestRenderer, _: Terminal.Frame) void {}
};

fn expectSnapshotsEqual(expected: *const Terminal.RenderSnapshot, actual: *const Terminal.RenderSnapshot) !void {
    try std.testing.expectEqualDeep(expected.frame, actual.frame);
    try std.testing.expectEqual(expected.rows.items.len, actual.rows.items.len);
    try std.testing.expectEqual(expected.cells.items.len, actual.cells.items.len);
    const columns = expected.columns();
    for (expected.rows.items, actual.rows.items, 0..) |*expected_row, *actual_row, y| {
        for (
            expected.cells.items[y * columns ..][0..columns],
            actual.cells.items[y * columns ..][0..columns],
        ) |expected_cell, actual_cell| {
            try std.testing.expectEqual(expected_cell.codepoint_count, actual_cell.codepoint_count);
            try std.testing.expectEqualSlices(
                u32,
                expected_cell.codepoints(expected_row),
                actual_cell.codepoints(actual_row),
            );
            try std.testing.expectEqual(expected_cell.foreground, actual_cell.foreground);
            try std.testing.expectEqual(expected_cell.background, actual_cell.background);
            try std.testing.expectEqual(expected_cell.underline_color, actual_cell.underline_color);
            try std.testing.expectEqual(expected_cell.attributes, actual_cell.attributes);
        }
    }
}

test "render snapshot shifted replay emits only exposed mismatched and cursor rows" {
    var terminal = try Terminal.init(4, 4, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("aaaa\r\nbbbb\r\ncccc\r\ndddd");
    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);

    // Model a +1 retained shift. Rows 1 and 3 match their shifted source;
    // row 2 is deliberately mismatched. Cursor movement additionally exposes
    // old row 1 and new row 3 (row 1 is already retained and row 3 retained).
    snapshot.previous_row_hashes.items[0] = snapshot.row_hashes.items[1];
    snapshot.previous_row_hashes.items[1] = snapshot.row_hashes.items[1] ^ 1;
    snapshot.previous_row_hashes.items[2] = snapshot.row_hashes.items[3];
    var previous = snapshot.frame.?;
    previous.cursor_visible = true;
    previous.cursor_has_position = true;
    previous.cursor_y = 0; // old cursor maps to new row 1
    snapshot.previous_frame = previous;
    snapshot.frame.?.cursor_visible = true;
    snapshot.frame.?.cursor_has_position = true;
    snapshot.frame.?.cursor_y = 3;

    var shifted = ShiftReplayTestRenderer{};
    snapshot.replayShifted(&shifted, 1);
    try std.testing.expectEqualSlices(u16, &.{ 0, 1, 2, 3 }, shifted.rows[0..shifted.row_count]);

    // With cursors disabled, only the exposed row and hash mismatch remain.
    snapshot.previous_frame.?.cursor_visible = false;
    snapshot.frame.?.cursor_visible = false;
    shifted = .{};
    snapshot.replayShifted(&shifted, 1);
    try std.testing.expectEqualSlices(u16, &.{ 0, 2 }, shifted.rows[0..shifted.row_count]);
    var full = ShiftReplayTestRenderer{};
    snapshot.replay(&full);
    try std.testing.expectEqual(shifted.row_checksums[0], full.row_checksums[0]);
    try std.testing.expectEqual(shifted.row_checksums[1], full.row_checksums[2]);

    try std.testing.expect(snapshot.canShift(1));
    try std.testing.expect(!snapshot.canShift(4));
    try std.testing.expect(!snapshot.canShift(-4));
    snapshot.previous_frame = null;
    try std.testing.expect(!snapshot.canShift(1));
    snapshot.previous_frame = snapshot.frame;
    try snapshot.images.append(std.testing.allocator, .{
        .image_id = 1,
        .generation = 1,
        .width = 1,
        .height = 1,
        .pixels = try std.testing.allocator.dupe(u8, &.{ 0, 0, 0, 0 }),
    });
    try std.testing.expect(!snapshot.canShift(1));
}

test "render snapshot extracts half-open selection context" {
    var terminal = try Terminal.init(6, 4, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("abcdef\r\nghijkl\r\nmnopqr\r\nstuvwx");
    try terminal.setSelection(.{
        .anchor = .{ .x = 2, .y = 0 },
        .focus = .{ .x = 3, .y = 2 },
    });
    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);

    try std.testing.expectEqual(Terminal.RenderSnapshot.SelectionRange{ .start = 2, .end = 6 }, snapshot.rows.items[0].selection.?);
    try std.testing.expectEqual(Terminal.RenderSnapshot.SelectionRange{ .start = 0, .end = 6 }, snapshot.rows.items[1].selection.?);
    try std.testing.expectEqual(Terminal.RenderSnapshot.SelectionRange{ .start = 0, .end = 4 }, snapshot.rows.items[2].selection.?);
    try std.testing.expect(snapshot.rows.items[3].selection == null);

    const first = snapshot.selectionContext(0);
    try std.testing.expect(first.previous == null);
    try std.testing.expect(first.top_clipped);
    try std.testing.expectEqual(snapshot.rows.items[0].selection, first.current);
    try std.testing.expectEqual(snapshot.rows.items[1].selection, first.next);
    const middle = snapshot.selectionContext(1);
    try std.testing.expectEqual(snapshot.rows.items[0].selection, middle.previous);
    try std.testing.expectEqual(snapshot.rows.items[2].selection, middle.next);
    try std.testing.expect(!middle.top_clipped);
    try std.testing.expect(!middle.bottom_clipped);
}

test "selection interval changes invalidate only immediate row neighbours" {
    var terminal = try Terminal.init(6, 5, theme.rasmus);
    defer terminal.deinit();
    terminal.feed("aaaaaa\r\nbbbbbb\r\ncccccc\r\ndddddd\r\neeeeee");
    try terminal.setSelection(.{
        .anchor = .{ .x = 1, .y = 2 },
        .focus = .{ .x = 2, .y = 2 },
    });
    var snapshot = Terminal.RenderSnapshot{};
    defer snapshot.deinit(std.testing.allocator);
    try snapshot.capture(std.testing.allocator, &terminal);
    for (snapshot.rows.items, 0..) |*row, y| {
        snapshot.previous_selection_ranges.items[y] = row.selection;
        row.dirty = false;
    }
    const neighbour_hash = snapshot.row_hashes.items[1];
    snapshot.rows.items[2].selection = .{ .start = 2, .end = 4 };
    snapshot.invalidateSelectionNeighbours();
    snapshot.updateRowHashes();

    try std.testing.expect(!snapshot.rows.items[0].dirty);
    try std.testing.expect(snapshot.rows.items[1].dirty);
    try std.testing.expect(snapshot.rows.items[2].dirty);
    try std.testing.expect(snapshot.rows.items[3].dirty);
    try std.testing.expect(!snapshot.rows.items[4].dirty);
    try std.testing.expect(neighbour_hash != snapshot.row_hashes.items[1]);
}

const ShiftReplayTestRenderer = struct {
    rows: [8]u16 = undefined,
    row_checksums: [8]u64 = @splat(0),
    row_count: usize = 0,

    pub fn beginFrame(_: *ShiftReplayTestRenderer, _: Terminal.Frame) void {}
    pub fn beginRow(self: *ShiftReplayTestRenderer, row: u16) void {
        self.rows[self.row_count] = row;
        self.row_checksums[self.row_count] = 0;
    }
    pub fn drawCell(self: *ShiftReplayTestRenderer, cell: Terminal.Cell) void {
        for (cell.codepoints) |codepoint| self.row_checksums[self.row_count] +%= codepoint;
        self.row_checksums[self.row_count] +%= @intFromBool(cell.selected);
    }
    pub fn endRow(self: *ShiftReplayTestRenderer, _: u16) void {
        self.row_count += 1;
    }
    pub fn drawImage(_: *ShiftReplayTestRenderer, _: Terminal.Image) void {}
    pub fn endFrame(_: *ShiftReplayTestRenderer, _: Terminal.Frame) void {}
};
