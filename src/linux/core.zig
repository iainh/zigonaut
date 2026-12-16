const std = @import("std");
const shared = @import("shared");
const Terminal = shared.terminal.Terminal;
const allocator = std.heap.c_allocator;
const native = @import("images.zig").c;
const notification_max_bytes = 4096;
const bundled_themes = @import("themes.zig").names;

pub extern fn main(c_int, [*][*:0]u8) c_int;

comptime {
    // gtk.c's main hands over to it when running under WayStep.
    if (@import("linux_options").waystep) _ = @import("waystep.zig");
}

const PaneLayout = struct {
    tree: shared.pane_tree.Tree,
    next_id: u64 = 2,
};
const PaneNode = extern struct {
    id: u64,
    subtree_size: u32,
    ratio: u16,
    split: bool,
    vertical: bool,
};

export fn zgtk_layout_create() ?*PaneLayout {
    const layout = allocator.create(PaneLayout) catch return null;
    layout.* = .{ .tree = shared.pane_tree.Tree.init(allocator, 1) catch {
        allocator.destroy(layout);
        return null;
    } };
    return layout;
}

export fn zgtk_layout_destroy(layout: *PaneLayout) void {
    layout.tree.deinit();
    allocator.destroy(layout);
}

export fn zgtk_layout_split(layout: *PaneLayout, vertical: bool) u64 {
    const id = layout.next_id;
    layout.tree.split(layout.tree.focused orelse return 0, id, id + 1, if (vertical) .top_bottom else .left_right) catch return 0;
    layout.next_id += 2;
    _ = layout.tree.focus(id);
    return id;
}

/// Moves a pane beside another without restarting either terminal.
/// edge: 0 left, 1 right, 2 above, 3 below the target.
export fn zgtk_layout_move(layout: *PaneLayout, source: u64, target: u64, edge: u8) bool {
    if (edge > 3) return false;
    layout.tree.movePane(source, target, layout.next_id, @fromBackingInt(@intCast(edge))) catch return false;
    layout.next_id += 1;
    return true;
}

/// The pane edge nearest a point, as zgtk_layout_move's edge, or -1 outside the pane.
export fn zgtk_layout_drop_edge(x: f64, y: f64, width: f64, height: f64) i8 {
    const edge = shared.pane_tree.nearestDropEdge(x, y, width, height) orelse return -1;
    return @intCast(@backingInt(edge));
}

export fn zgtk_layout_close(layout: *PaneLayout, id: u64) bool {
    return layout.tree.close(id);
}
export fn zgtk_layout_focus(layout: *PaneLayout, id: u64) bool {
    return layout.tree.focus(id);
}
export fn zgtk_layout_focused(layout: *PaneLayout) u64 {
    return layout.tree.focused orelse 0;
}
export fn zgtk_layout_zoomed(layout: *PaneLayout) bool {
    return layout.tree.zoomed != null;
}
export fn zgtk_layout_action(layout: *PaneLayout, action: c_int) bool {
    return switch (action) {
        0...3 => layout.tree.focusDirection(@fromBackingInt(@intCast(action))),
        4, 5 => layout.tree.focusCycle(action == 5),
        6...9 => layout.tree.resizeFocused(@fromBackingInt(@intCast(action - 6)), 3277),
        10 => layout.tree.equalize(),
        11 => layout.tree.toggleZoom(),
        else => false,
    };
}
export fn zgtk_layout_ratio(layout: *PaneLayout, id: u64, ratio: u16) bool {
    layout.tree.setRatio(id, ratio) catch return false;
    return true;
}
export fn zgtk_layout_nodes(layout: *PaneLayout, nodes: [*]PaneNode, capacity: usize) usize {
    const count = layout.tree.presentationNodeCount();
    if (capacity < count) return count;
    const Writer = struct {
        output: []PaneNode,
        index: usize = 0,
        pub fn leaf(self: *@This(), id: u64) !void {
            self.output[self.index] = .{ .id = id, .subtree_size = 1, .ratio = 0, .split = false, .vertical = false };
            self.index += 1;
        }
        pub fn split(self: *@This(), id: u64, axis: shared.pane_tree.Axis, ratio: u16) usize {
            const index = self.index;
            self.output[index] = .{ .id = id, .subtree_size = 0, .ratio = ratio, .split = true, .vertical = axis == .top_bottom };
            self.index += 1;
            return index;
        }
        pub fn finishSplit(self: *@This(), index: usize, size: u32) void {
            self.output[index].subtree_size = size;
        }
    };
    var writer = Writer{ .output = nodes[0..capacity] };
    layout.tree.writePresentation(&writer) catch unreachable;
    return count;
}

extern fn zgtk_write(?*anyopaque, [*]const u8, usize) void;
extern fn zgtk_title(?*anyopaque, [*]const u8, usize) void;
extern fn zgtk_clipboard(?*anyopaque, [*]const u8, usize) void;
extern fn zgtk_bell(?*anyopaque) void;
extern fn zgtk_notify(?*anyopaque, [*]const u8, usize, [*]const u8, usize) void;
extern fn zgtk_progress(?*anyopaque, bool, u8, u8) void;
extern fn zgtk_begin_frame(?*anyopaque, u32, f32, bool) void;
extern fn zgtk_shift_scene(?*anyopaque, i32, u16, u32) bool;
extern fn zgtk_draw_background(?*anyopaque, u16, u16, u16, u32, bool) void;
extern fn zgtk_draw_cell(?*anyopaque, u16, u16, u8, [*]const u8, usize, u32, u32, u32, u16) void;
extern fn zgtk_draw_cursor(?*anyopaque, u16, u16, u8, u8, u32) void;

/// The frontend each terminal reports to and draws through: gtk.c's
/// functions, unless the WayStep frontend (waystep.zig) takes over at
/// startup, before any terminal exists.
pub const Frontend = struct {
    write: *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) void = zgtk_write,
    title: *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) void = zgtk_title,
    clipboard: *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) void = zgtk_clipboard,
    bell: *const fn (?*anyopaque) callconv(.c) void = zgtk_bell,
    notify: *const fn (?*anyopaque, [*]const u8, usize, [*]const u8, usize) callconv(.c) void = zgtk_notify,
    progress: *const fn (?*anyopaque, bool, u8, u8) callconv(.c) void = zgtk_progress,
    begin_frame: *const fn (?*anyopaque, u32, f32, bool) callconv(.c) void = zgtk_begin_frame,
    shift_scene: *const fn (?*anyopaque, i32, u16, u32) callconv(.c) bool = zgtk_shift_scene,
    draw_background: *const fn (?*anyopaque, u16, u16, u16, u32, bool) callconv(.c) void = zgtk_draw_background,
    draw_cell: *const fn (?*anyopaque, u16, u16, u8, [*]const u8, usize, u32, u32, u32, u16) callconv(.c) void = zgtk_draw_cell,
    draw_cursor: *const fn (?*anyopaque, u16, u16, u8, u8, u32) callconv(.c) void = zgtk_draw_cursor,
    draw_image: *const fn (?*anyopaque, *const native.TerminalImage) callconv(.c) void = native.zgtk_draw_image,
};
pub var frontend: Frontend = .{};

pub const Core = struct {
    terminal: Terminal,
    snapshot: Terminal.RenderSnapshot = .{},
    host: ?*anyopaque,
    search: shared.search.State = .{},
    search_cache: Terminal.SearchCache = .{},
    search_failed: bool = false,
    viewport_offset: u64 = 0,
    search_cursor: shared.search.RowCursor = .{ .matches = &.{} },
    search_row: shared.search.RowMatches = .{ .matches = &.{}, .start_index = 0 },
    clipboard_enabled: bool = false,
    clipboard_limit: u32 = 1048576,
    hover: ?Terminal.Link = null,
    link_cache: Terminal.LinkCache = .{},
    visual_dirty: bool = true,
    clear_scene: bool = true,
    // Whether the row being replayed may extend its colours into the top or
    // bottom padding: not shell prompts or rows with default backgrounds.
    row_extends: bool = false,
    progress_value: u8 = 0,
    synchronized_output: shared.synchronized_output.Watchdog = .{},
    hints: ?[]shared.hint.Candidate = null,
    hint_interaction: shared.hint.Interaction = .{},

    fn clipboard(context: ?*anyopaque, operation: Terminal.ClipboardWriteOperation) Terminal.ClipboardWriteResult {
        const self: *Core = @ptrCast(@alignCast(context.?));
        if (!self.clipboard_enabled) return .denied;
        const bytes = switch (operation) {
            .clear => "",
            .text => |text| text,
        };
        Terminal.validateClipboardPayload(bytes, self.clipboard_limit) catch |err| return switch (err) {
            error.TooLarge => .denied,
            error.InvalidData => .invalid_data,
        };
        frontend.clipboard(self.host, bytes.ptr, bytes.len);
        return .success;
    }

    fn invalidateSearch(self: *Core) void {
        self.search_cache.clear(allocator);
        self.search.reset();
    }

    fn searchStatus(self: *Core) SearchStatus {
        return .{
            .matches = @intCast(self.search.matches.items.len),
            .active = if (self.search.active) |active| @intCast(active) else -1,
            .scanning = self.search.scanning,
            .failed = self.search_failed,
        };
    }

    fn scrollTo(self: *Core, target: u64) void {
        const state = self.terminal.scrollbar() catch return;
        const offset = @min(target, state.total -| state.len);
        const delta: isize = if (offset >= state.offset) @intCast(offset - state.offset) else -@as(isize, @intCast(state.offset - offset));
        self.terminal.scrollViewport(delta);
    }

    fn write(context: ?*anyopaque, bytes: []const u8) void {
        const self: *Core = @ptrCast(@alignCast(context.?));
        frontend.write(self.host, bytes.ptr, bytes.len);
    }

    fn title(context: ?*anyopaque, bytes: []const u8) void {
        const self: *Core = @ptrCast(@alignCast(context.?));
        frontend.title(self.host, bytes.ptr, bytes.len);
    }

    fn bell(context: ?*anyopaque) void {
        const self: *Core = @ptrCast(@alignCast(context.?));
        frontend.bell(self.host);
    }

    /// OSC 9/777 and command completion. The same size bound as macOS keeps a
    /// program from flooding the desktop with large payloads.
    fn notify(context: ?*anyopaque, heading: []const u8, body: []const u8) void {
        const self: *Core = @ptrCast(@alignCast(context.?));
        if (heading.len + body.len > notification_max_bytes) return;
        frontend.notify(self.host, heading.ptr, heading.len, body.ptr, body.len);
    }

    /// OSC 9;4. Error and paused reports without a value keep the last one,
    /// as on macOS.
    fn progress(context: ?*anyopaque, update: Terminal.ProgressUpdate) void {
        const self: *Core = @ptrCast(@alignCast(context.?));
        switch (update) {
            .remove => frontend.progress(self.host, false, 0, 0),
            .report => |report| {
                self.progress_value = report.value orelse if (report.state == .normal) 0 else self.progress_value;
                frontend.progress(self.host, true, @backingInt(report.state), self.progress_value);
            },
        }
    }

    pub fn beginFrame(self: *Core, frame: Terminal.Frame) void {
        self.viewport_offset = if (self.terminal.scrollbar()) |state| state.offset else |_| 0;
        self.search_cursor = shared.search.RowCursor.init(self.search.matches.items, self.viewport_offset);
        frontend.begin_frame(self.host, colour(frame.background), frame.scroll_offset, self.clear_scene);
    }

    pub fn rowMetadata(self: *Core, _: u16, metadata: Terminal.RowMetadata) void {
        self.row_extends = !metadata.semantic_prompt and !metadata.never_extend_background;
    }

    pub fn beginRow(self: *Core, y: u16) void {
        self.search_row = self.search_cursor.next(self.viewport_offset + y);
        // Paint the ordinary layer before any glyphs or highlights. This is
        // called only for replayed rows, including default-colour dirty rows.
        const count = self.snapshot.cells.items.len / self.snapshot.rows.items.len;
        var pending: ?shared.background_span.Span = null;
        for (self.snapshot.cells.items[@as(usize, y) * count ..][0..count], 0..) |cell, x| {
            const occupancy: Terminal.Cell.Occupancy = @fromBackingInt(@intCast(cell.attributes.occupancy));
            if (occupancy == .wide_tail) continue;
            const next = shared.background_span.Span{
                .left = @floatFromInt(x),
                .right = @floatFromInt(x + @as(usize, if (occupancy == .wide) 2 else 1)),
                .top = @floatFromInt(y),
                .bottom = @floatFromInt(@as(u32, y) + 1),
                // Hosts draw the default background at the user's opacity.
                .colour = colour(cell.background) | @as(u32, @intFromBool(cell.extension_flags.background_is_default)) << 24,
            };
            if (pending) |*span| {
                if (shared.background_span.zigonaut_background_span_extend(span, &next) != 0) continue;
                frontend.draw_background(self.host, @intFromFloat(span.left), y, @intFromFloat(span.right - span.left), span.colour, self.row_extends);
            }
            pending = next;
        }
        if (pending) |span| frontend.draw_background(self.host, @intFromFloat(span.left), y, @intFromFloat(span.right - span.left), span.colour, self.row_extends);
    }
    pub fn endRow(_: *Core, _: u16) void {}

    pub fn drawCell(self: *Core, cell: Terminal.Cell) void {
        // The wide head paints both columns. Painting its tail would erase
        // the right half of the glyph that Pango just drew.
        if (cell.occupancy == .wide_tail) return;
        var buffer: [64]u8 = undefined;
        var length: usize = 0;
        for (cell.codepoints) |codepoint| {
            const scalar = std.math.cast(u21, codepoint) orelse continue;
            length += std.unicode.utf8Encode(scalar, buffer[length..][0..4]) catch continue;
        }
        const highlight = shared.search.highlightRow(self.search_row, self.search.active, cell.x);
        const hovered = if (self.hover) |link| cell.y == link.row and cell.x >= link.start_column and cell.x < link.end_column else false;
        const flags: u16 = @as(u16, @intFromBool(cell.bold)) |
            (@as(u16, @intFromBool(cell.italic)) << 1) |
            (@as(u16, @intFromBool(cell.underline != 0 or hovered)) << 2) |
            (@as(u16, @intFromBool(cell.strikethrough)) << 3) |
            (@as(u16, @intFromBool(cell.faint)) << 4) |
            (@as(u16, @intFromBool(cell.selected)) << 5) |
            (@as(u16, @intFromBool(cell.overline)) << 6) |
            (@as(u16, highlight) << 7);
        frontend.draw_cell(self.host, cell.x, cell.y, if (cell.occupancy == .wide) 2 else 1, &buffer, length, colour(cell.foreground), colour(cell.background), colour(cell.underline_color), flags);
    }

    pub fn drawImage(self: *Core, image: Terminal.Image) void {
        const borrowed: native.TerminalImage = .{
            .generation = image.generation,
            .pixels = image.pixels.ptr,
            .length = image.pixels.len,
            .image_id = image.image_id,
            .width = image.width,
            .height = image.height,
            .source_x = image.source_x,
            .source_y = image.source_y,
            .source_width = image.source_width,
            .source_height = image.source_height,
            .pixel_width = image.pixel_width,
            .pixel_height = image.pixel_height,
            .viewport_col = image.viewport_col,
            .viewport_row = image.viewport_row,
            .x_offset = image.x_offset,
            .y_offset = image.y_offset,
        };
        frontend.draw_image(self.host, &borrowed);
    }

    pub fn endFrame(self: *Core, frame: Terminal.Frame) void {
        if (frame.cursor_visible) frontend.draw_cursor(self.host, frame.cursor_x, frame.cursor_y, frame.cursor_columns, @backingInt(frame.cursor_style), colour(frame.cursor));
    }
};

fn colour(value: shared.theme.Color) u32 {
    return @as(u32, value.red) << 16 | @as(u32, value.green) << 8 | value.blue;
}

pub export fn zgtk_create(host: ?*anyopaque) ?*Core {
    if (!native.zgtk_install_png_decoder()) return null;
    const core = allocator.create(Core) catch return null;
    core.* = .{ .terminal = Terminal.init(80, 24, shared.theme.rasmus) catch {
        allocator.destroy(core);
        return null;
    }, .host = host };
    core.terminal.setFractionalScrolling(true) catch {
        zgtk_destroy(core);
        return null;
    };
    core.terminal.setWritePty(Core.write, core) catch {
        zgtk_destroy(core);
        return null;
    };
    core.terminal.setTitleChanged(Core.title, core) catch {
        zgtk_destroy(core);
        return null;
    };
    core.terminal.setClipboardWrite(Core.clipboard, core) catch {
        zgtk_destroy(core);
        return null;
    };
    core.terminal.setBell(Core.bell, core) catch {
        zgtk_destroy(core);
        return null;
    };
    core.terminal.setDesktopNotification(Core.notify, core) catch {
        zgtk_destroy(core);
        return null;
    };
    core.terminal.setProgressReport(Core.progress, core) catch {
        zgtk_destroy(core);
        return null;
    };
    core.terminal.enableProgramStatus() catch {
        zgtk_destroy(core);
        return null;
    };
    return core;
}

/// OSC 7501: the state of the most urgent record, as on Windows tabs (0
/// absent, then idle, working, done, blocked, failed), and its label. The
/// generation changes whenever the records do, including on focus.
export fn zgtk_program_status(core: *Core, label: [*]u8, capacity: usize, generation: *u64) u8 {
    const store = &core.terminal.program_status;
    generation.* = store.generation;
    if (capacity == 0) return 0;
    // On overflow the label is a static state name rather than the buffer.
    const text = store.label(label[0 .. capacity - 1]);
    const length = @min(text.len, capacity - 1);
    if (text.ptr != label) @memcpy(label[0..length], text[0..length]);
    label[length] = 0;
    const record = store.selected() orelse return 0;
    return @backingInt(record.state) + 1;
}

/// The latest OSC 7 report, as a NUL-terminated URI. Returns false when none
/// was reported or it does not fit; the host decides whether it is local.
export fn zgtk_working_directory(core: *Core, output: [*]u8, capacity: usize) bool {
    const value = (core.terminal.pwdAlloc(allocator) catch return false) orelse return false;
    defer allocator.free(value);
    if (value.len >= capacity) return false;
    @memcpy(output[0..value.len], value);
    output[value.len] = 0;
    return true;
}

/// The shell exited: transient work and any held frame end, and so does any
/// command in flight.
pub export fn zgtk_program_ended(core: *Core) void {
    endSynchronizedOutput(core);
    core.terminal.program_status.endProgram();
    core.terminal.resetCommandLifecycle();
}

export fn zgtk_set_command_notifications(core: *Core, enabled: bool) void {
    core.terminal.setCommandNotifications(enabled);
}

fn bundledTheme(index: u8) ?shared.theme.Theme {
    if (index > bundled_themes.len) return null;
    return if (index == 0) shared.theme.rasmus else switch (index - 1) {
        inline 0...bundled_themes.len - 1 => |i| shared.theme.parseJson(allocator, @embedFile(bundled_themes[i])) catch null,
        else => unreachable,
    };
}

/// Foreground, background, cursor and the 16 ANSI colours of a bundled theme,
/// in the order of Linux palette overrides.
/// Picks a background tint seed for a new pane, as the Windows frontend does:
/// a hue inside the largest gap between the hues already in use, so
/// neighbouring panes stay easy to tell apart.
export fn zgtk_background_seed(used: ?[*]const u16, count: usize, entropy: u64) u16 {
    const hues = shared.theme.random_accent_count;
    var prng = std.Random.DefaultPrng.init(entropy);
    const random = prng.random();
    var occupied: [hues]bool = @splat(false);
    var occupied_count: usize = 0;
    if (used) |seeds| for (seeds[0..count]) |seed| {
        if (occupied[seed % hues]) continue;
        occupied[seed % hues] = true;
        occupied_count += 1;
    };
    if (occupied_count == 0 or occupied_count == hues) return random.uintLessThan(u16, hues);
    var largest: u16 = 0;
    var largest_count: u16 = 0;
    for (occupied, 0..) |taken, start| {
        if (!taken) continue;
        const gap = gapAfter(&occupied, start);
        if (gap > largest) {
            largest = gap;
            largest_count = 1;
        } else if (gap == largest) largest_count += 1;
    }
    var chosen = random.uintLessThan(u16, largest_count);
    for (occupied, 0..) |taken, start| {
        if (!taken or gapAfter(&occupied, start) != largest) continue;
        if (chosen > 0) {
            chosen -= 1;
            continue;
        }
        const offset = random.intRangeAtMost(u16, @max(1, (largest + 2) / 3), @min(largest - 1, (largest * 2) / 3));
        return @intCast((start + offset) % hues);
    }
    unreachable;
}

fn gapAfter(occupied: *const [shared.theme.random_accent_count]bool, start: usize) u16 {
    var gap: u16 = 1;
    while (gap < occupied.len and !occupied[(start + gap) % occupied.len]) gap += 1;
    return gap;
}

export fn zgtk_theme_colours(index: u8, output: *[19]u32) bool {
    const value = bundledTheme(index) orelse return false;
    output[0] = colour(value.foreground);
    output[1] = colour(value.background);
    output[2] = colour(value.cursor);
    for (value.ansi, 0..) |entry, i| output[3 + i] = colour(entry);
    return true;
}

/// overrides holds 19 colours in zgtk_theme_colours order, each 0xRRGGBB or
/// negative to keep the theme's colour; null keeps the whole theme.
pub export fn zgtk_configure(core: *Core, theme: u8, overrides: ?*const [19]i32, tint: i32, scrollback: u32, intense: u8, clipboard: bool, limit: u32) bool {
    zgtk_clear_hover(core);
    core.visual_dirty = true;
    var palette = bundledTheme(theme) orelse return false;
    if (overrides) |values| {
        var patch: shared.theme.Overrides = .{};
        const rgb = struct {
            fn get(value: i32) ?shared.theme.Color {
                if (value < 0 or value > 0xffffff) return null;
                return .{ .red = @intCast(value >> 16), .green = @intCast((value >> 8) & 255), .blue = @intCast(value & 255) };
            }
        }.get;
        patch.foreground = rgb(values[0]);
        patch.background = rgb(values[1]);
        patch.cursor = rgb(values[2]);
        for (&patch.ansi, values[3..]) |*slot, value| slot.* = rgb(value);
        palette = patch.apply(palette);
    }
    if (tint >= 0) palette = shared.theme.randomizedBackground(palette, @intCast(tint & 0xffff));
    core.terminal.setTheme(palette) catch return false;
    core.terminal.setScrollbackSize(scrollback) catch return false;
    core.terminal.setIntenseTextStyle(switch (intense) {
        1 => .bold,
        2 => .bright,
        else => .all,
    });
    core.clipboard_enabled = clipboard;
    core.clipboard_limit = limit;
    if (core.search.enabled) core.invalidateSearch();
    return true;
}

pub export fn zgtk_destroy(core: *Core) void {
    zgtk_clear_hover(core);
    zgtk_hints_end(core);
    core.link_cache.deinit(allocator);
    core.search.deinit(allocator);
    core.search_cache.deinit(allocator);
    core.snapshot.deinit(allocator);
    core.terminal.deinit();
    allocator.destroy(core);
}

fn nowMs() u64 {
    const now = std.Io.Clock.awake.now(std.Io.Threaded.global_single_threaded.io());
    return @intCast(@max(now.toMilliseconds(), 0));
}

pub export fn zgtk_feed(core: *Core, bytes: [*]const u8, length: usize) void {
    zgtk_clear_hover(core);
    const hold_generation = core.terminal.render_hold_generation;
    core.terminal.feed(bytes[0..length]);
    // Each completed synchronized frame restarts the watchdog, as on Windows.
    if (hold_generation != core.terminal.render_hold_generation) _ = core.synchronized_output.clear();
    _ = core.synchronized_output.update(core.terminal.synchronizedOutput(), nowMs());
    if (core.search.enabled) core.invalidateSearch();
}

/// Milliseconds until a held synchronized-output frame must be released, or
/// -1 when none is held. At zero, ends mode 2026 so later output shows, like
/// the Windows and macOS watchdogs; the host then redraws.
pub export fn zgtk_synchronized_delay(core: *Core) i32 {
    const remaining = core.synchronized_output.remaining(nowMs()) orelse return -1;
    if (remaining != 0) return @intCast(@min(remaining, std.math.maxInt(i32)));
    endSynchronizedOutput(core);
    return -1;
}

fn endSynchronizedOutput(core: *Core) void {
    core.terminal.setSynchronizedOutput(false) catch {};
    _ = core.synchronized_output.clear();
    core.visual_dirty = true;
}

pub export fn zgtk_resize(core: *Core, columns: u16, rows: u16, cell_width: u32, cell_height: u32) bool {
    zgtk_clear_hover(core);
    core.terminal.resize(columns, rows, cell_width, cell_height) catch return false;
    if (core.search.enabled) core.invalidateSearch();
    return true;
}

/// When `text` is one Box Drawing or Block Elements character, writes its
/// coverage, `width` x `height` A8 pixels `stride` bytes apart, to `out`, so
/// it fills the cell exactly instead of drawing the font's glyph.
pub export fn zgtk_pseudographics(text: [*]const u8, length: usize, width: u16, height: u16, stride: usize, out: [*]u8, out_length: usize) bool {
    const bytes = text[0..length];
    if (length == 0 or (std.unicode.utf8ByteSequenceLength(bytes[0]) catch return false) != length) return false;
    const codepoint = std.unicode.utf8Decode(bytes) catch return false;
    if (!shared.pseudographics.covers(codepoint)) return false;
    _ = shared.pseudographics.render(codepoint, .{ .width = width, .height = height }, stride, out[0..out_length]) catch return false;
    return true;
}

pub export fn zgtk_render(core: *Core) bool {
    core.snapshot.capture(allocator, &core.terminal) catch return false;
    core.clear_scene = true;
    core.snapshot.replay(core);
    return true;
}

export fn zgtk_render_retained(core: *Core, force: bool) bool {
    const had_images = core.snapshot.images.items.len != 0;
    const previous_offset = core.viewport_offset;
    core.snapshot.capture(allocator, &core.terminal) catch return false;
    core.clear_scene = force or core.visual_dirty;
    core.visual_dirty = false;
    var changed = core.clear_scene or core.snapshot.images_changed;
    for (core.snapshot.rows.items) |row| changed = changed or row.dirty;
    if (!changed) {
        // Update presentation without touching retained pixels, including images.
        if (core.snapshot.frame) |frame| core.beginFrame(frame);
        return true;
    }
    core.clear_scene = core.clear_scene or had_images or core.snapshot.images.items.len != 0;
    // Search/hover add host visuals absent from the shared row hashes. Keep
    // their conservative replay path, as well as image and selection scenes.
    const offset = if (core.terminal.scrollbar()) |state| state.offset else |_| previous_offset;
    if (!core.clear_scene and !core.search.enabled and core.hover == null and
        !core.terminal.hasSelection() and !core.terminal.render_held and offset != previous_offset)
    {
        const raw = @as(i128, previous_offset) - @as(i128, offset);
        if (std.math.cast(i32, raw)) |delta| {
            if (core.snapshot.canShift(delta) and frontend.shift_scene(core.host, delta, core.terminal.columns, @intCast(core.snapshot.rows.items.len))) {
                core.snapshot.replayShifted(core, delta);
                return true;
            }
        }
    }
    if (core.clear_scene) core.snapshot.replay(core) else core.snapshot.replayDirty(core);
    return true;
}

// GDK key names are layout-aware; consumed modifiers must not become terminal
// modifiers (notably Shift for punctuation and AltGr for international text).
fn keyFromName(name: []const u8) ?Terminal.Key {
    if (name.len == 1) {
        const ch = std.ascii.toLower(name[0]);
        if (ch >= 'a' and ch <= 'z') return @fromBackingInt(@intCast(@backingInt(Terminal.Key.a) + ch - 'a'));
        if (ch >= '0' and ch <= '9') return @fromBackingInt(@intCast(@backingInt(Terminal.Key.digit_0) + ch - '0'));
    }
    const names = .{
        .{ "Return", "enter" },           .{ "Escape", "escape" },              .{ "BackSpace", "backspace" },
        .{ "Tab", "tab" },                .{ "ISO_Left_Tab", "tab" },           .{ "Up", "arrow_up" },
        .{ "Down", "arrow_down" },        .{ "Left", "arrow_left" },            .{ "Right", "arrow_right" },
        .{ "Home", "home" },              .{ "End", "end" },                    .{ "Page_Up", "page_up" },
        .{ "Page_Down", "page_down" },    .{ "Insert", "insert" },              .{ "Delete", "delete" },
        .{ "space", "space" },            .{ "KP_Enter", "numpad_enter" },      .{ "grave", "backquote" },
        .{ "asciitilde", "backquote" },   .{ "minus", "minus" },                .{ "underscore", "minus" },
        .{ "equal", "equal" },            .{ "plus", "equal" },                 .{ "bracketleft", "bracket_left" },
        .{ "braceleft", "bracket_left" }, .{ "bracketright", "bracket_right" }, .{ "braceright", "bracket_right" },
        .{ "backslash", "backslash" },    .{ "bar", "backslash" },              .{ "semicolon", "semicolon" },
        .{ "colon", "semicolon" },        .{ "apostrophe", "quote" },           .{ "quotedbl", "quote" },
        .{ "comma", "comma" },            .{ "less", "comma" },                 .{ "period", "period" },
        .{ "greater", "period" },         .{ "slash", "slash" },                .{ "question", "slash" },
        .{ "exclam", "digit_1" },         .{ "at", "digit_2" },                 .{ "numbersign", "digit_3" },
        .{ "dollar", "digit_4" },         .{ "percent", "digit_5" },            .{ "asciicircum", "digit_6" },
        .{ "ampersand", "digit_7" },      .{ "asterisk", "digit_8" },           .{ "parenleft", "digit_9" },
        .{ "parenright", "digit_0" },
    };
    inline for (names) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return @field(Terminal.Key, entry[1]);
    }
    if (name.len >= 2 and name[0] == 'F') {
        const number = std.fmt.parseInt(u8, name[1..], 10) catch return null;
        if (number >= 1 and number <= 24) return @fromBackingInt(@intCast(@backingInt(Terminal.Key.f1) + number - 1));
    }
    return null;
}

pub export fn zgtk_key(core: *Core, name: [*:0]const u8, modifiers: u16, consumed: u16, text: [*]const u8, length: usize, release: bool) bool {
    zgtk_clear_hover(core);
    const key = keyFromName(std.mem.span(name)) orelse {
        if (!release and length != 0) {
            _ = core.terminal.scrollToBottom() catch return false;
            core.terminal.setSelection(null) catch return false;
            frontend.write(core.host, text, length);
        }
        return true;
    };
    const action: Terminal.KeyAction = if (release) .release else .press;
    if (core.terminal.handleScrollbackKey(key, action, modifiers) catch return false) return true;
    var output: [512]u8 = undefined;
    const bytes = core.terminal.encodeKey(key, action, modifiers, consumed, text[0..length], if (length == 1) std.ascii.toLower(text[0]) else 0, &output) catch return false;
    if (!release and bytes.len != 0) {
        _ = core.terminal.scrollToBottom() catch return false;
        core.terminal.setSelection(null) catch return false;
    }
    frontend.write(core.host, bytes.ptr, bytes.len);
    return true;
}

pub export fn zgtk_paste(core: *Core, text: [*]const u8, length: usize) bool {
    zgtk_clear_hover(core);
    const mutable = allocator.dupe(u8, text[0..length]) catch return false;
    defer allocator.free(mutable);
    const bytes = core.terminal.encodePasteAlloc(allocator, mutable) catch return false;
    defer allocator.free(bytes);
    _ = core.terminal.scrollToBottom() catch return false;
    frontend.write(core.host, bytes.ptr, bytes.len);
    return true;
}

pub export fn zgtk_scroll(core: *Core, lines: c_int) void {
    zgtk_clear_hover(core);
    core.terminal.scrollViewport(lines);
}

export fn zgtk_scroll_fractional(core: *Core, rows: f64) bool {
    if (!std.math.isFinite(rows)) return false;
    zgtk_clear_hover(core);
    return core.terminal.scrollViewportFractional(rows) catch false;
}

pub export fn zgtk_mouse_tracking(core: *Core) bool {
    return core.terminal.mouseTracking();
}

pub export fn zgtk_mouse(core: *Core, action: u8, button: u8, x: i32, y: i32, width: u32, height: u32, cell_width: u32, cell_height: u32, left: u32, top: u32, modifiers: u16, any_pressed: bool) bool {
    if (action > 2 or button > 7 or !core.terminal.mouseTracking()) return false;
    var buffer: [128]u8 = undefined;
    const bytes = core.terminal.encodeMouse(@fromBackingInt(@intCast(action)), @fromBackingInt(@intCast(button)), .{ .x = x, .y = y }, modifiers, .{
        .screen_width = width,
        .screen_height = height,
        .cell_width = cell_width,
        .cell_height = cell_height,
        .padding_top = top,
        .padding_bottom = height -| top -| @as(u32, core.terminal.rows) * cell_height,
        .padding_left = left,
        .padding_right = width -| left -| @as(u32, core.terminal.columns) * cell_width,
    }, any_pressed, &buffer) catch return true;
    frontend.write(core.host, bytes.ptr, bytes.len);
    return true;
}

export fn zgtk_clear_hover(core: *Core) void {
    core.visual_dirty = core.visual_dirty or core.hover != null;
    core.hover = null;
    core.link_cache.invalidate();
}

export fn zgtk_link_at(core: *Core, x: u16, y: u16, length: *usize) ?[*]const u8 {
    length.* = 0;
    const revision = core.link_cache.revision;
    const was_hovered = core.hover != null;
    core.hover = core.link_cache.lookup(allocator, &core.terminal, .{ .x = x, .y = y }) catch null;
    if (core.link_cache.revision != revision and (was_hovered or core.hover != null)) core.visual_dirty = true;
    const link = core.hover orelse return null;
    length.* = link.uri.len;
    return link.uri.ptr;
}

pub export fn zgtk_focus(core: *Core, focused: bool) void {
    core.visual_dirty = true;
    core.terminal.setFocused(focused);
}

pub export fn zgtk_select(core: *Core, x: u16, y: u16, begin: bool, unit: u8, rectangle: bool) bool {
    const selection_unit = std.enums.fromInt(Terminal.SelectionUnit, unit) orelse return false;
    const last_row = core.terminal.rows - @as(u16, @intFromBool(core.terminal.scroll_fraction == 0));
    const point: Terminal.Point = .{ .x = @min(x, core.terminal.columns - 1), .y = @min(y, last_row) };
    if (begin) core.terminal.beginSelectionAnchor(point) catch return false;
    core.terminal.setDerivedSelection(point, selection_unit, rectangle and selection_unit == .cell) catch return false;
    return true;
}

/// The CSS cursor name for the OSC 22 shape the terminal requested. Every
/// libghostty shape name is a CSS name with underscores for hyphens.
export fn zgtk_mouse_shape(core: *Core) [*:0]const u8 {
    switch (core.terminal.mouse_shape) {
        inline else => |shape| {
            const name = comptime blk: {
                var buffer: [@tagName(shape).len:0]u8 = undefined;
                _ = std.mem.replace(u8, @tagName(shape), "_", "-", &buffer);
                buffer[buffer.len] = 0;
                const final = buffer;
                break :blk &final;
            };
            return name;
        },
    }
}

/// Keyboard link hints, as on Windows: label every visible link, then select
/// one by typing its label. Returns the number of links labelled.
export fn zgtk_hints_begin(core: *Core) usize {
    zgtk_hints_end(core);
    const candidates = core.terminal.linkHintsAlloc(allocator) catch return 0;
    if (candidates.len == 0) {
        shared.hint.deinitCandidates(allocator, candidates);
        return 0;
    }
    core.hints = candidates;
    core.hint_interaction = .{};
    return candidates.len;
}

export fn zgtk_hints_end(core: *Core) void {
    if (core.hints) |candidates| shared.hint.deinitCandidates(allocator, candidates);
    core.hints = null;
}

export fn zgtk_hints_active(core: *Core) bool {
    return core.hints != null;
}

/// value is a lowercase label letter, 27 for Escape or 8 for Backspace.
/// Returns 0 ignored, 1 changed, 2 cancelled, 3 no match, 4 selected; on
/// selection, target receives the link, valid until zgtk_hints_end.
export fn zgtk_hints_key(core: *Core, value: u8, target: *[*]const u8, length: *usize) u8 {
    const candidates = core.hints orelse return 0;
    return switch (core.hint_interaction.key(candidates, value)) {
        .ignored => 0,
        .changed => 1,
        .cancelled => 2,
        .no_match => 3,
        .selected => |index| blk: {
            target.* = candidates[index].target.ptr;
            length.* = candidates[index].target.len;
            break :blk 4;
        },
    };
}

/// The untyped rest of a visible hint's label and its viewport cell, for
/// drawing. False when the hint does not match what has been typed.
export fn zgtk_hint_label(core: *Core, index: usize, column: *u16, row: *u16, label: *[*]const u8, length: *usize) bool {
    const candidates = core.hints orelse return false;
    if (index >= candidates.len) return false;
    const candidate = &candidates[index];
    const suffix = core.hint_interaction.visibleLabel(candidate.*) orelse return false;
    if (suffix.length == 0) return false;
    column.* = candidate.start_column;
    row.* = candidate.row;
    label.* = candidate.label[suffix.offset..].ptr;
    length.* = suffix.length;
    return true;
}

export fn zgtk_has_selection(core: *Core) bool {
    return core.terminal.hasSelection();
}

pub export fn zgtk_select_clear(core: *Core) void {
    core.terminal.endSelectionAnchor();
    core.terminal.setSelection(null) catch {};
}

pub export fn zgtk_copy(core: *Core) bool {
    if (!core.terminal.hasSelection()) return false;
    const text = core.terminal.selectedTextAlloc(allocator) catch return false;
    defer allocator.free(text);
    frontend.clipboard(core.host, text.ptr, text.len);
    return true;
}

/// The latest OSC 133 command's plain output in a malloc'd buffer the host
/// frees, or null when none is available.
export fn zgtk_last_command_output(core: *Core, length: *usize) ?[*]u8 {
    const text = (core.terminal.lastCommandOutputAlloc(allocator) catch return null) orelse return null;
    length.* = text.len;
    return text.ptr;
}

export fn zgtk_copy_last_command(core: *Core) bool {
    const text = (core.terminal.lastCommandOutputAlloc(allocator) catch return false) orelse return false;
    defer allocator.free(text);
    frontend.clipboard(core.host, text.ptr, text.len);
    return true;
}

const SearchStatus = extern struct {
    matches: u32,
    active: i32,
    scanning: bool,
    failed: bool,
};

export fn zgtk_search_set(core: *Core, query: [*]const u8, length: usize) bool {
    core.visual_dirty = true;
    if (!core.search.enabled) {
        core.search.saved_offset = if (core.terminal.scrollbar()) |state| state.offset else |_| null;
        core.search.enabled = true;
    }
    core.search.query.clearRetainingCapacity();
    core.search_failed = length > 256 or !std.unicode.utf8ValidateSlice(query[0..length]);
    if (!core.search_failed) core.search.query.appendSlice(allocator, query[0..length]) catch {
        core.search_failed = true;
    };
    core.search.reset();
    return !core.search_failed;
}

// Scan a bounded batch per GTK idle callback, leaving PTY I/O and input live.
export fn zgtk_search_tick(core: *Core) SearchStatus {
    if (!core.search.scanning or core.search_failed) return core.searchStatus();
    core.visual_dirty = true;
    const total = core.terminal.totalRows() catch {
        core.search.scanning = false;
        core.search_failed = true;
        return core.searchStatus();
    };
    const limit = @min(total, @as(u64, core.search.next_row) + 32);
    while (core.search.next_row < limit) : (core.search.next_row += 1) {
        core.terminal.searchRowCached(allocator, &core.search_cache, core.search.next_row, core.search.query.items, &core.search.matches) catch {
            core.search.scanning = false;
            core.search_failed = true;
            break;
        };
    }
    core.search.scanning = !core.search_failed and core.search.next_row < total;
    return core.searchStatus();
}

export fn zgtk_search_navigate(core: *Core, forward: bool) SearchStatus {
    zgtk_clear_hover(core);
    core.visual_dirty = true;
    if (core.search.navigate(forward)) |match| core.scrollTo(match.row);
    return core.searchStatus();
}

export fn zgtk_search_clear(core: *Core) void {
    zgtk_clear_hover(core);
    core.visual_dirty = true;
    if (core.search.saved_offset) |offset| core.scrollTo(offset);
    core.search.deinit(allocator);
    core.search = .{};
    core.search_cache.deinit(allocator);
    core.search_failed = false;
}

export fn zgtk_navigate_prompt(core: *Core, forward: bool) bool {
    zgtk_clear_hover(core);
    core.terminal.setSelection(null) catch return false;
    return core.terminal.navigatePrompt(forward) catch false;
}
