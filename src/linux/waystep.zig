//! The frontend Zigonaut uses under WayStep: one window drawn with WayStep's
//! toolkit, in the look of WayStep's own programs, with a row of tabs over
//! the terminal shown once there are two. The terminals are the engine the
//! GTK frontend drives (core.zig); this file is their host in place of
//! gtk.c.
//!
//! gtk.c's main asks zws_wanted, then loads the settings and calls zws_run,
//! and starts GTK only when that returns a negative value.
//!
//! Ctrl+Shift+N opens another window, in a process of its own.
//! Ctrl+Shift+T opens a tab and Ctrl+Shift+W closes one; Ctrl+Page Down and
//! Ctrl+Page Up change tabs, and Ctrl+1 to Ctrl+9 choose one. Ctrl+Shift+C
//! and Ctrl+Insert copy, Ctrl+Shift+V and Shift+Insert paste, and selecting
//! with the mouse copies too. Ctrl+= and Ctrl+- change the font size and
//! Ctrl+0 restores it.
//!
//! Not here yet, unlike in GTK: splits, search, link hints and opening
//! links, the settings window, input methods, notifications and progress.

const std = @import("std");
const c = @import("waystep-c");
const toolkit = @import("toolkit");
const ui = toolkit.ui;
const client = toolkit.client;
const core = @import("core.zig");
const native = @import("images.zig").c;
const Settings = native.Settings;
const prefs = @import("waystep_prefs.zig");

const gpa = std.heap.c_allocator;
const Rect = ui.Rect;
const Id = ui.Id;
/// The tabs over the window, as WayStep's other programs draw them: the
/// terminal sits in a well in the chosen tab's page.
const page_tabs: ui.tabs.Options = .{ .inset = 3, .well = true, .new_button = true };
/// Bits of zgtk_key's and zgtk_mouse's modifiers.
const shift_bit = 1;
const ctrl_bit = 2;
const alt_bit = 4;
const super_bit = 8;

fn getenv(name: [*:0]const u8) ?[]const u8 {
    const value = c.getenv(name);
    return if (value == null) null else std.mem.span(value);
}

/// Whether the Wayland display is WayStep's: WayStep names its control
/// socket ($WAYSTEP_SOCKET) after the display. ZIGONAUT_UI=gtk or
/// ZIGONAUT_UI=waystep chooses either frontend instead.
export fn zws_wanted() bool {
    if (getenv("ZIGONAUT_UI")) |choice| {
        if (std.mem.eql(u8, choice, "gtk")) return false;
        if (std.mem.eql(u8, choice, "waystep")) return true;
    }
    const socket = getenv("WAYSTEP_SOCKET") orelse return false;
    var buffer: [256]u8 = undefined;
    const name = std.fmt.bufPrint(&buffer, "/waystep-{s}.sock", .{getenv("WAYLAND_DISPLAY") orelse "wayland-0"}) catch return false;
    return std.mem.endsWith(u8, socket, name);
}

export fn zws_run(settings: *Settings) c_int {
    const app = App.create(settings) catch |err| {
        std.log.err("the WayStep frontend could not start ({t}); using GTK", .{err});
        return -1;
    };
    app.newTab(@intCast(settings.default_profile));
    app.disp.run();
    return 0;
}

/// One terminal and the shell on its pseudo-terminal.
const Pane = struct {
    app: *App,
    core: *core.Core,
    master: i32 = -1,
    child: c.pid_t = 0,
    pidfd: i32 = -1,
    /// The program's own title (OSC 0/2).
    title: std.ArrayList(u8) = .empty,
    /// The shell's name, the title until the program sets one.
    shell_name: []u8 = &.{},
    /// Bytes for the shell that its pseudo-terminal has not taken yet.
    pending: std.ArrayList(u8) = .empty,
    /// The master is polled for writing as well, while `pending` waits.
    polling_out: bool = false,
    output_ended: bool = false,
    child_done: bool = false,
    child_succeeded: bool = false,
    columns: u16 = 0,
    rows: u16 = 0,
    /// The default background and the fractional scroll, of the frame
    /// being drawn.
    background: u32 = 0,
    scroll_px: i32 = 0,
    /// The terminal's Kitty images as the toolkit draws them, most recently
    /// used last.
    images: std.ArrayList(CachedImage) = .empty,

    const CachedImage = struct { id: u32, generation: u64, width: u32, height: u32, image: *toolkit.raster.Image };
    /// As many images as GTK keeps per pane.
    const max_images = 8;

    /// `image`'s pixels as a toolkit image, converted once per generation.
    fn imageFor(pane: *Pane, image: *const TerminalImage) ?*toolkit.raster.Image {
        for (pane.images.items, 0..) |entry, i| {
            if (entry.id != image.image_id) continue;
            if (entry.generation == image.generation and entry.width == image.width and entry.height == image.height) {
                _ = pane.images.orderedRemove(i);
                pane.images.appendAssumeCapacity(entry);
                return entry.image;
            }
            entry.image.release();
            _ = pane.images.orderedRemove(i);
            break;
        }
        if (pane.images.items.len == max_images) pane.images.orderedRemove(0).image.release();
        pane.images.ensureTotalCapacity(gpa, max_images) catch return null;
        const img = toolkit.raster.Image.create(gpa, image.width, image.height, true) catch return null;
        @memcpy(img.pixels(), image.pixels[0..image.length]);
        pane.images.appendAssumeCapacity(.{ .id = image.image_id, .generation = image.generation, .width = image.width, .height = image.height, .image = img });
        return img;
    }

    fn create(app: *App, profile: *const native.Profile) !*Pane {
        const pane = try gpa.create(Pane);
        errdefer gpa.destroy(pane);
        pane.* = .{ .app = app, .core = core.zgtk_create(pane) orelse return error.TerminalFailed };
        errdefer core.zgtk_destroy(pane.core);
        if (!pane.configure()) return error.TerminalFailed;
        const shell = std.mem.sliceTo(&profile.shell, 0);
        pane.shell_name = try gpa.dupe(u8, if (std.mem.lastIndexOfScalar(u8, shell, '/')) |slash| shell[slash + 1 ..] else shell);
        errdefer gpa.free(pane.shell_name);
        pane.fit(app.terminalRect());
        try pane.spawn(profile);
        return pane;
    }

    /// Gives the terminal the settings' colours, scrollback and clipboard
    /// rules. WayStep's toolkit has no dark appearance, so the System
    /// scheme takes the light theme.
    fn configure(pane: *Pane) bool {
        const s = pane.app.settings;
        const theme: u8 = @intCast(if (s.scheme == 2) s.dark_theme else s.light_theme);
        return core.zgtk_configure(pane.core, theme, @ptrCast(&s.palette), -1, @intCast(s.scrollback), @intCast(s.intense), s.clipboard != 0, @intCast(s.clipboard_limit));
    }

    /// Starts the profile's shell on a new pseudo-terminal, through
    /// `zigonaut --pty-child` as GTK does, so it gets the same shell
    /// integration.
    fn spawn(pane: *Pane, profile: *const native.Profile) !void {
        var slave: c_int = -1;
        var size: c.struct_winsize = .{ .ws_row = pane.rows, .ws_col = pane.columns, .ws_xpixel = 0, .ws_ypixel = 0 };
        if (c.openpty(&pane.master, &slave, null, null, &size) < 0) return error.NoPty;
        defer _ = c.close(slave);
        errdefer {
            _ = c.close(pane.master);
            pane.master = -1;
        }
        _ = c.fcntl(pane.master, c.F_SETFD, c.FD_CLOEXEC);
        _ = c.fcntl(slave, c.F_SETFD, c.FD_CLOEXEC);
        var actions: c.posix_spawn_file_actions_t = undefined;
        _ = c.posix_spawn_file_actions_init(&actions);
        defer _ = c.posix_spawn_file_actions_destroy(&actions);
        for (0..3) |fd| _ = c.posix_spawn_file_actions_adddup2(&actions, slave, @intCast(fd));
        const argv = [_:null]?[*:0]const u8{ "zigonaut", "--pty-child", @ptrCast(&profile.shell), @ptrCast(&profile.directory), @ptrCast(&profile.command) };
        pane.child = try spawnSelf(&argv, &actions);
        _ = c.fcntl(pane.master, c.F_SETFL, c.O_NONBLOCK);
        pane.app.disp.watch(pane.master, pane, onIo);
        const pidfd: c_long = c.syscall(c.SYS_pidfd_open, pane.child, @as(c_int, 0));
        if (pidfd >= 0) {
            pane.pidfd = @intCast(pidfd);
            pane.app.disp.watch(pane.pidfd, pane, onChild);
        }
    }

    /// Sizes the grid to the terminal's rectangle.
    fn fit(pane: *Pane, area: Rect) void {
        const app = pane.app;
        const s = app.settings;
        const columns: u16 = @intCast(std.math.clamp(@divTrunc(area.w - 2 * s.padding_x, app.cell_w), 1, 65535));
        const rows: u16 = @intCast(std.math.clamp(@divTrunc(area.h - 2 * s.padding_y, app.cell_h), 1, 65535));
        if (columns == pane.columns and rows == pane.rows) return;
        if (!core.zgtk_resize(pane.core, columns, rows, @intCast(app.cell_w), @intCast(app.cell_h))) return;
        pane.columns = columns;
        pane.rows = rows;
        var size: c.struct_winsize = .{ .ws_row = rows, .ws_col = columns, .ws_xpixel = 0, .ws_ypixel = 0 };
        if (pane.master >= 0) _ = c.ioctl(pane.master, c.TIOCSWINSZ, &size);
    }

    /// Where the grid starts in `area`: past the padding, and centred when
    /// the settings ask.
    fn origin(pane: *const Pane, area: Rect) [2]i32 {
        const app = pane.app;
        const s = app.settings;
        if (s.centred == 0) return .{ area.x + s.padding_x, area.y + s.padding_y };
        return .{
            area.x + @max(s.padding_x, @divTrunc(area.w - @as(i32, pane.columns) * app.cell_w, 2)),
            area.y + @max(s.padding_y, @divTrunc(area.h - @as(i32, pane.rows) * app.cell_h, 2)),
        };
    }

    fn name(pane: *const Pane) []const u8 {
        return if (pane.title.items.len > 0) pane.title.items else pane.shell_name;
    }

    /// The shell's output, read as it comes.
    fn onIo(ctx: *anyopaque, fd: i32) void {
        const pane: *Pane = @ptrCast(@alignCast(ctx));
        pane.flush();
        var buffer: [65536]u8 = undefined;
        var total: usize = 0;
        // Up to a megabyte at a time, so a flood still lets input through.
        while (total < 1 << 20) {
            const n = c.read(fd, &buffer, buffer.len);
            if (n > 0) {
                core.zgtk_feed(pane.core, &buffer, @intCast(n));
                total += @intCast(n);
                continue;
            }
            const err = std.c._errno().*;
            if (n < 0 and (err == @backingInt(std.c.E.AGAIN) or err == @backingInt(std.c.E.INTR))) break;
            // EOF, or EIO once the shell and everything it started have gone.
            pane.app.disp.unwatch(fd);
            pane.output_ended = true;
            pane.pending.clearRetainingCapacity();
            pane.ended();
            return;
        }
        if (total == 0) return;
        pane.app.armSynchronized();
        if (pane.app.shown() == pane) pane.app.win.redraw();
    }

    fn onChild(ctx: *anyopaque, fd: i32) void {
        const pane: *Pane = @ptrCast(@alignCast(ctx));
        var status: c_int = 0;
        if (c.waitpid(pane.child, &status, c.WNOHANG) != pane.child) return;
        pane.app.disp.unwatch(fd);
        _ = c.close(fd);
        pane.pidfd = -1;
        pane.child_done = true;
        // Exited by itself (no signal) with status 0.
        pane.child_succeeded = status & 0x7f == 0 and (status >> 8) & 0xff == 0;
        pane.ended();
    }

    /// Once both the output and the shell have ended, the tab closes, unless
    /// the shell failed or the settings keep it open.
    fn ended(pane: *Pane) void {
        if (!pane.output_ended or !pane.child_done) return;
        core.zgtk_program_ended(pane.core);
        const app = pane.app;
        if (pane.child_succeeded and app.settings.hold_on_exit == 0) {
            if (app.indexOf(pane)) |i| app.closeTab(i);
            return;
        }
        pane.title.clearRetainingCapacity();
        pane.title.appendSlice(gpa, if (pane.child_succeeded) "Shell exited" else "Shell failed") catch {};
        app.titleChanged(pane);
    }

    /// Writes what the shell has not taken yet, and polls for room for the
    /// rest.
    fn flush(pane: *Pane) void {
        while (pane.pending.items.len > 0 and !pane.output_ended) {
            const n = c.write(pane.master, pane.pending.items.ptr, pane.pending.items.len);
            if (n > 0) {
                pane.pending.replaceRangeAssumeCapacity(0, @intCast(n), &.{});
                continue;
            }
            const err = std.c._errno().*;
            if (n < 0 and err == @backingInt(std.c.E.INTR)) continue;
            if (n < 0 and err == @backingInt(std.c.E.AGAIN)) break;
            pane.pending.clearRetainingCapacity();
        }
        const want = pane.pending.items.len > 0 and !pane.output_ended;
        if (want == pane.polling_out or pane.output_ended) return;
        pane.polling_out = want;
        pane.app.disp.unwatch(pane.master);
        pane.app.disp.watchEvents(pane.master, @intCast(c.POLLIN | if (want) c.POLLOUT else 0), pane, onIo);
    }

    fn destroy(pane: *Pane) void {
        const disp = pane.app.disp;
        if (pane.master >= 0) {
            if (!pane.output_ended) disp.unwatch(pane.master);
            _ = c.close(pane.master);
        }
        // The hangup ends the shell; a reaper collects it.
        if (!pane.child_done and pane.child > 0) {
            _ = c.kill(pane.child, c.SIGHUP);
            if (pane.pidfd >= 0) {
                disp.unwatch(pane.pidfd);
                Reaper.start(disp, pane.child, pane.pidfd);
            }
        }
        core.zgtk_destroy(pane.core);
        for (pane.images.items) |entry| entry.image.release();
        pane.images.deinit(gpa);
        pane.title.deinit(gpa);
        gpa.free(pane.shell_name);
        pane.pending.deinit(gpa);
        gpa.destroy(pane);
    }
};

/// Starts this program again with `argv`, with default signal handling and
/// nothing blocked.
fn spawnSelf(argv: [*:null]const ?[*:0]const u8, actions: ?*const c.posix_spawn_file_actions_t) !c.pid_t {
    var attributes: c.posix_spawnattr_t = undefined;
    _ = c.posix_spawnattr_init(&attributes);
    defer _ = c.posix_spawnattr_destroy(&attributes);
    var signals: c.sigset_t = undefined;
    _ = c.sigfillset(&signals);
    _ = c.posix_spawnattr_setsigdefault(&attributes, &signals);
    _ = c.sigemptyset(&signals);
    _ = c.posix_spawnattr_setsigmask(&attributes, &signals);
    _ = c.posix_spawnattr_setflags(&attributes, c.POSIX_SPAWN_SETSIGDEF | c.POSIX_SPAWN_SETSIGMASK);
    var child: c.pid_t = 0;
    if (c.posix_spawn(&child, "/proc/self/exe", actions, &attributes, @ptrCast(argv), c.environ) != 0) return error.SpawnFailed;
    return child;
}

/// Waits for the shell of a closed tab, or a window started with
/// Ctrl+Shift+N, so it does not linger as a zombie.
const Reaper = struct {
    disp: *client.Display,
    child: c.pid_t,

    fn start(disp: *client.Display, child: c.pid_t, pidfd: i32) void {
        const r = gpa.create(Reaper) catch return;
        r.* = .{ .disp = disp, .child = child };
        disp.watch(pidfd, r, ready);
    }

    fn ready(ctx: *anyopaque, fd: i32) void {
        const r: *Reaper = @ptrCast(@alignCast(ctx));
        var status: c_int = 0;
        if (c.waitpid(r.child, &status, c.WNOHANG) != r.child) return;
        r.disp.unwatch(fd);
        _ = c.close(fd);
        gpa.destroy(r);
    }
};

/// What an entry of the context menu does.
const MenuAction = union(enum) { copy, paste, new_window, new_tab: usize, close_tab, select: usize, preferences };
const context_menu_id = Id.of("context-menu", 0);

const App = struct {
    settings: *Settings,
    disp: *client.Display,
    win: *client.Surface,
    ui: ui.Context,
    lib: *toolkit.font.Library,
    /// The terminal's font: regular, bold, italic, and bold italic.
    fonts: [4]*toolkit.font.WMFont = undefined,
    /// The font each character outside ASCII is drawn in, by character and
    /// style (`character << 2 | style`): the terminal's own, or another
    /// that has it, as Pango falls back in GTK.
    font_for: std.AutoHashMapUnmanaged(u32, *toolkit.font.WMFont) = .empty,
    /// The other fonts in `font_for`, released when the size changes.
    fallbacks: std.ArrayList(*toolkit.font.WMFont) = .empty,
    font_size: i32,
    cell_w: i32 = 1,
    cell_h: i32 = 1,
    /// Centres the font's own line in a taller cell.
    text_offset: i32 = 0,
    tabs: std.ArrayList(*Pane) = .empty,
    current: usize = 0,
    tab_state: ui.tabs.State = .{},
    /// Fires when a held synchronized-output frame must be shown.
    synchronized_timer: i32 = -1,
    /// A copied selection shows in swapped colours while this is set, as
    /// on Windows, macOS, and in GTK; `copy_flash_timer` clears it.
    copy_flash: bool = false,
    copy_flash_timer: i32 = -1,
    /// While a frame is drawn: its canvas, clipped to the terminal, and
    /// where the grid starts.
    canvas: ?ui.Canvas = null,
    /// The frame's paint, which draws images sharp on a scaled output.
    frame_paint: ?*ui.Paint = null,
    left: i32 = 0,
    top: i32 = 0,
    // ---- the pointer over the terminal ----
    selecting: bool = false,
    selection_moved: bool = false,
    selection_cell: [2]u16 = .{ 0, 0 },
    selection_unit: u8 = 0,
    rectangle: bool = false,
    click_count: u8 = 0,
    last_click: u32 = 0,
    /// Buttons pressed while the program asked for the mouse, as bits
    /// 1 << button, so their releases go to it too.
    reported: u32 = 0,
    /// The controls' font, for the Preferences window too.
    config: ui.FontConfig,
    prefs: ?*prefs.Prefs = null,
    /// What each entry of the open context menu does.
    menu_actions: std.ArrayList(MenuAction) = .empty,
    /// The context menu opened on this event's press, which the toolkit
    /// must not then take as a click outside it.
    menu_opened: bool = false,
    fonts_open: bool = false,

    fn create(settings: *Settings) !*App {
        const io = std.Io.Threaded.global_single_threaded.io();
        var env = std.process.Environ.Map.init(gpa);
        defer env.deinit();
        var entry: [*c]const [*c]u8 = c.environ;
        while (entry.* != null) : (entry += 1) {
            const pair = std.mem.span(entry.*);
            const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
            try env.put(pair[0..equals], pair[equals + 1 ..]);
        }
        const lib = try gpa.create(toolkit.font.Library);
        lib.* = try .init(gpa, .{});
        // The controls' font is the desktop's, as in WayStep's own programs.
        const config = toolkit.gtk_settings.fontConfig(gpa, io, &env, getenv("HOME") orelse "/") orelse ui.FontConfig{};
        var context = try ui.Context.init(gpa, lib, config);
        context.theme.palette = .withAccent(ui.readAccent(gpa, io, &env));
        const app = try gpa.create(App);
        app.* = .{
            .settings = settings,
            .disp = undefined,
            .win = undefined,
            .ui = context,
            .lib = lib,
            .font_size = settings.font_size,
            .config = config,
        };
        try app.openFonts(settings.font_size);
        app.disp = try client.Display.connect();
        // Children get the terminal's type; this process never reads it.
        _ = c.setenv("TERM", "xterm-256color", 1);
        _ = c.setenv("COLORTERM", "truecolor", 1);
        // The window opens with one tab, so without the tabs.
        const width = settings.columns * app.cell_w + 2 * settings.padding_x;
        const height = settings.rows * app.cell_h + 2 * settings.padding_y;
        app.win = try app.disp.window(.{
            .ctx = app,
            .paint = paint,
            .overlay = overlay,
            .ui = &app.ui,
            .input = input,
            .precise = precise,
            .close = onWindowClose,
        }, "Zigonaut", "com.spiralpoint.zigonaut", width, height);
        app.win.setMinSize(160, 120);
        app.synchronized_timer = c.timerfd_create(c.CLOCK_MONOTONIC, c.TFD_NONBLOCK | c.TFD_CLOEXEC);
        if (app.synchronized_timer >= 0) app.disp.watch(app.synchronized_timer, app, onSynchronizedTimer);
        app.copy_flash_timer = c.timerfd_create(c.CLOCK_MONOTONIC, c.TFD_NONBLOCK | c.TFD_CLOEXEC);
        if (app.copy_flash_timer >= 0) app.disp.watch(app.copy_flash_timer, app, onCopyFlashTimer);
        // Host the terminals from here on.
        core.frontend = .{
            .write = hostWrite,
            .title = hostTitle,
            .clipboard = hostClipboard,
            .bell = hostIgnore,
            .notify = hostNotify,
            .progress = hostProgress,
            .begin_frame = beginFrame,
            .shift_scene = shiftScene,
            .draw_background = drawBackground,
            .draw_cell = drawCell,
            .draw_cursor = drawCursor,
            .draw_image = drawImage,
        };
        return app;
    }

    /// Opens the settings' font at `points`, in the four styles, and sizes
    /// the cells from it as GTK does: an M's advance wide, and the line
    /// height setting's share of the font's line tall.
    fn openFonts(app: *App, points: i32) !void {
        var fonts: [4]*toolkit.font.WMFont = undefined;
        for (&fonts, 0..) |*f, style| {
            var buffer: [512]u8 = undefined;
            f.* = try app.lib.getFont(try app.fontName(&buffer, points, style, null));
        }
        if (app.fonts_open) for (app.fonts) |f| f.release();
        app.fonts = fonts;
        app.fonts_open = true;
        app.font_size = points;
        for (app.fallbacks.items) |f| f.release();
        app.fallbacks.clearRetainingCapacity();
        app.font_for.clearRetainingCapacity();
        const natural: i32 = @intCast(fonts[0].height);
        app.cell_w = @max(1, fonts[0].widthOfString("M") catch 1);
        app.cell_h = @max(1, @divTrunc(natural * app.settings.line_height + 99, 100));
        app.text_offset = @divTrunc(app.cell_h - natural, 2);
    }

    /// Ctrl+=, Ctrl+- and Ctrl+0: the font a point larger or smaller, or as
    /// the settings have it, between 6 and 40 points as in GTK.
    fn setFontSize(app: *App, points: i32) void {
        const size = std.math.clamp(points, 6, 40);
        if (size == app.font_size) return;
        app.openFonts(size) catch return;
        // Cell sizes changed: every grid is fitted again.
        for (app.tabs.items) |pane| {
            pane.columns = 0;
            pane.fit(app.terminalRect());
        }
        app.win.redraw();
    }

    /// The fontconfig name of the settings' font at `points`, in `style`
    /// (1 bold, 2 italic), and with `character` when it must have it.
    fn fontName(app: *const App, buffer: []u8, points: i32, style: usize, character: ?u21) ![]const u8 {
        const s = app.settings;
        // Points at GTK's 96 dots per inch.
        const pixels = @divTrunc(points * 96 + 36, 72);
        const weight = weightName(if (style & 1 != 0) s.intense_weight else s.font_weight);
        var charset: [32]u8 = undefined;
        return std.fmt.bufPrint(buffer, "{s}:pixelsize={d}:weight={s}{s}{s}", .{
            std.mem.sliceTo(&s.font, 0),
            pixels,
            weight,
            if (style & 2 != 0) ":slant=italic" else "",
            if (character) |ch| try std.fmt.bufPrint(&charset, ":charset={x}", .{ch}) else "",
        }) catch error.FontName;
    }

    fn hasGlyph(f: *toolkit.font.WMFont, character: u21) bool {
        return (f.font.charIndex(character) catch 0) != 0;
    }

    /// The font to draw `text` in, by its first character: the terminal's
    /// in `style`, or the font fontconfig finds with that character.
    fn fontFor(app: *App, style: usize, text: []const u8) *toolkit.font.WMFont {
        const base = app.fonts[style];
        if (text.len == 0 or text[0] < 0x80) return base;
        const view = std.unicode.Utf8View.init(text) catch return base;
        var it = view.iterator();
        const character = it.nextCodepoint() orelse return base;
        const slot = app.font_for.getOrPut(gpa, @as(u32, character) << 2 | @as(u32, @intCast(style))) catch return base;
        if (slot.found_existing) return slot.value_ptr.*;
        slot.value_ptr.* = base;
        if (hasGlyph(base, character)) return base;
        var buffer: [512]u8 = undefined;
        const name = app.fontName(&buffer, app.font_size, style, character) catch return base;
        const found = (app.lib.createFont(name) catch return base) orelse return base;
        if (!hasGlyph(found, character)) {
            found.release();
            return base;
        }
        app.fallbacks.append(gpa, found) catch {
            found.release();
            return base;
        };
        slot.value_ptr.* = found;
        return found;
    }

    fn weightName(index: c_int) []const u8 {
        const names = [_][]const u8{ "thin", "extralight", "light", "semilight", "regular", "medium", "semibold", "bold", "extrabold", "black" };
        return names[@intCast(std.math.clamp(index, 0, names.len - 1))];
    }

    fn defaultProfile(app: *const App) usize {
        return @intCast(app.settings.default_profile);
    }

    // ---- preferences ----

    /// Ctrl+, and the context menu: the Preferences window, or brings it
    /// forward when it is open.
    fn openPreferences(app: *App) void {
        if (app.prefs) |p| return p.raise();
        app.prefs = prefs.Prefs.open(app.disp, app.lib, app.config, app.ui.theme.palette, app.settings, .{
            .ctx = app,
            .applied = onApplied,
            .closed = onPreferencesClosed,
        }) catch |err| {
            std.log.err("could not open Preferences: {t}", .{err});
            return;
        };
    }

    /// Saved settings changed: every terminal takes them at once, as in
    /// GTK, the font back at its saved size.
    fn onApplied(ctx: *anyopaque) void {
        const app: *App = @ptrCast(@alignCast(ctx));
        app.openFonts(app.settings.font_size) catch |err| std.log.err("could not open the font: {t}", .{err});
        for (app.tabs.items) |pane| {
            _ = pane.configure();
            pane.columns = 0;
            pane.fit(app.terminalRect());
        }
        app.win.redraw();
    }

    fn onPreferencesClosed(ctx: *anyopaque) void {
        const app: *App = @ptrCast(@alignCast(ctx));
        app.prefs = null;
    }

    // ---- the context menu ----

    /// Opens the context menu at (x, y), drawn by the toolkit over the
    /// window: copy and paste, a new window, new tabs by profile, the open
    /// tabs with the shown one checked, and Preferences.
    fn openMenu(app: *App, x: i32, y: i32) void {
        const u = &app.ui;
        app.menu_actions.clearRetainingCapacity();
        var labels: std.ArrayList([]u8) = .empty;
        var checked: usize = std.math.maxInt(usize);
        const add = struct {
            fn f(a: *App, list: *std.ArrayList([]u8), text: []const u8, action: ?MenuAction) !void {
                try list.append(a.ui.gpa, try a.ui.gpa.dupe(u8, text));
                // A separator does nothing, but keeps the indices in step.
                try a.menu_actions.append(gpa, action orelse .copy);
            }
        }.f;
        const built = blk: {
            add(app, &labels, "Copy", .copy) catch break :blk false;
            add(app, &labels, "Paste", .paste) catch break :blk false;
            add(app, &labels, "", null) catch break :blk false;
            add(app, &labels, "New Window", .new_window) catch break :blk false;
            add(app, &labels, "New Tab", .{ .new_tab = app.defaultProfile() }) catch break :blk false;
            const count: usize = @intCast(app.settings.profile_count);
            if (count > 1) for (0..count) |i| {
                var buffer: [160]u8 = undefined;
                const name = std.mem.sliceTo(&app.settings.profiles[i].name, 0);
                const text = std.fmt.bufPrint(&buffer, "New {s} Tab", .{name}) catch continue;
                add(app, &labels, text, .{ .new_tab = i }) catch break :blk false;
            };
            add(app, &labels, "Close Tab", .close_tab) catch break :blk false;
            add(app, &labels, "", null) catch break :blk false;
            for (app.tabs.items, 0..) |pane, i| {
                if (i == app.current) checked = labels.items.len;
                var buffer: [256]u8 = undefined;
                add(app, &labels, ui.fit(u.theme.fonts.normal, pane.name(), 320, &buffer), .{ .select = i }) catch break :blk false;
            }
            add(app, &labels, "", null) catch break :blk false;
            add(app, &labels, "Preferences…", .preferences) catch break :blk false;
            break :blk true;
        };
        if (!built) {
            for (labels.items) |l| u.gpa.free(l);
            labels.deinit(u.gpa);
            return;
        }
        var w: i32 = 0;
        for (labels.items) |l| w = @max(w, u.textWidth(null, l));
        // Room for the toolkit's check mark before the text (22 pixels).
        w += 22 + 24;
        const item_h = u.theme.metrics.row_height;
        const h = ui.Context.menuHeight(item_h, labels.items);
        // A little off the pointer, so the release of the press that opened
        // it chooses nothing; and inside the window.
        const mx = std.math.clamp(x + 2, 0, @max(0, app.win.width - w));
        const my = std.math.clamp(y + 2, 0, @max(0, app.win.height - h));
        if (u.menu) |*old| {
            for (old.items.items) |l| u.gpa.free(l);
            old.items.deinit(u.gpa);
        }
        u.menu = .{
            .id = context_menu_id,
            .rect = .{ .x = mx, .y = my, .w = w, .h = item_h },
            .items = labels,
            .selected = checked,
            .highlighted = null,
            .dragging = true,
        };
        app.menu_opened = true;
        app.endPointer();
        app.win.redraw();
    }

    /// Runs the context menu entry the toolkit says was chosen.
    fn menuChosen(app: *App) void {
        const ch = app.ui.chosen orelse return;
        if (ch.id != context_menu_id) return;
        app.ui.chosen = null;
        if (ch.index >= app.menu_actions.items.len) return;
        switch (app.menu_actions.items[ch.index]) {
            .copy => if (app.shown()) |pane| app.copy(pane),
            .paste => app.paste(),
            .new_window => app.newWindow(),
            .new_tab => |i| app.newTab(i),
            .close_tab => app.closeTab(app.current),
            .select => |i| if (i < app.tabs.items.len) app.select(i),
            .preferences => app.openPreferences(),
        }
    }

    // ---- tabs ----

    fn shown(app: *const App) ?*Pane {
        return if (app.current < app.tabs.items.len) app.tabs.items[app.current] else null;
    }

    fn indexOf(app: *const App, pane: *const Pane) ?usize {
        for (app.tabs.items, 0..) |p, i| if (p == pane) return i;
        return null;
    }

    /// Opens a tab with profile `profile`'s shell after the others, and
    /// shows it.
    fn newTab(app: *App, profile: usize) void {
        const pane = Pane.create(app, &app.settings.profiles[profile]) catch |err| {
            std.log.err("could not start a terminal: {t}", .{err});
            if (app.tabs.items.len == 0) app.disp.quit();
            return;
        };
        app.tabs.append(gpa, pane) catch {
            pane.destroy();
            return;
        };
        app.select(app.tabs.items.len - 1);
    }

    fn select(app: *App, i: usize) void {
        if (app.shown()) |old| core.zgtk_focus(old.core, false);
        app.current = i;
        app.endPointer();
        const pane = app.shown() orelse return;
        core.zgtk_focus(pane.core, app.win.focused);
        pane.fit(app.terminalRect());
        app.win.setTitle(pane.name());
        app.win.redraw();
    }

    /// Ctrl+Shift+N and the context menu: another window. Each process
    /// draws one window, so this starts another, which loads the settings
    /// and opens the default profile's tab as this one did.
    fn newWindow(app: *App) void {
        const argv = [_:null]?[*:0]const u8{"zigonaut"};
        const child = spawnSelf(&argv, null) catch |err| {
            std.log.err("could not open a window: {t}", .{err});
            return;
        };
        const pidfd: c_long = c.syscall(c.SYS_pidfd_open, child, @as(c_int, 0));
        if (pidfd >= 0) Reaper.start(app.disp, child, @intCast(pidfd));
    }

    /// Closes tab `i`, and the window with its last tab.
    fn closeTab(app: *App, i: usize) void {
        const pane = app.tabs.orderedRemove(i);
        pane.destroy();
        if (app.tabs.items.len == 0) return app.disp.quit();
        if (i < app.current or app.current >= app.tabs.items.len) app.current -|= 1;
        app.select(app.current);
    }

    fn cycle(app: *App, step: isize) void {
        const n: isize = @intCast(app.tabs.items.len);
        if (n == 0) return;
        app.select(@intCast(@mod(@as(isize, @intCast(app.current)) + step, n)));
    }

    fn titleChanged(app: *App, pane: *Pane) void {
        if (app.shown() == pane) app.win.setTitle(pane.name());
        app.win.redraw();
    }

    // ---- laying out ----

    /// Where the terminal is: the whole window with one tab, else in the
    /// well in the tabs' page.
    fn terminalRect(app: *const App) Rect {
        if (app.tabs.items.len <= 1) return .{ .x = 0, .y = 0, .w = app.win.width, .h = app.win.height };
        const r = ui.tabs.content(&app.ui, .{ .w = app.win.width, .h = app.win.height }, page_tabs);
        return .{ .x = r.x, .y = r.y, .w = @max(0, r.w), .h = @max(0, r.h) };
    }

    /// Lays out and handles the tabs, and draws the terminal shown.
    fn pass(app: *App) void {
        const u = &app.ui;
        app.tabBar();
        app.menuChosen();
        const pane = app.shown() orelse return;
        const area = app.terminalRect();
        if (area.contains(u.pointer) and u.menu == null) u.cursor = .text;
        if (!u.painting()) return;
        pane.fit(area);
        const grid = pane.origin(area);
        app.left = grid[0];
        app.top = grid[1];
        app.canvas = u.canvas().within(area);
        defer app.canvas = null;
        if (!core.zgtk_render(pane.core)) std.log.warn("could not draw the terminal", .{});
    }

    /// The tabs across the window, and the new tab button, when there is
    /// more than one tab.
    fn tabBar(app: *App) void {
        const u = &app.ui;
        if (app.tabs.items.len <= 1) return;
        // Out of memory, this pass goes without the tabs and the page's
        // frame; the next one draws them.
        const titles = u.arena.allocator().alloc([]const u8, app.tabs.items.len) catch return;
        for (titles, app.tabs.items) |*t, pane| t.* = pane.name();
        switch (ui.tabs.tabs(u, .of("tabs", 0), .{ .w = app.win.width, .h = app.win.height }, titles, app.current, &app.tab_state, page_tabs)) {
            .none => {},
            .select => |i| app.select(i),
            .close => |i| app.closeTab(i),
            .new => app.newTab(app.defaultProfile()),
        }
    }

    // ---- synchronized output ----

    /// Arms the timer for the soonest held frame any terminal must show.
    fn armSynchronized(app: *App) void {
        if (app.synchronized_timer < 0) return;
        var soonest: i32 = -1;
        for (app.tabs.items) |pane| {
            const delay = core.zgtk_synchronized_delay(pane.core);
            if (delay >= 0 and (soonest < 0 or delay < soonest)) soonest = delay;
        }
        const ms: i64 = if (soonest < 0) 0 else @max(soonest, 1);
        var spec: c.struct_itimerspec = std.mem.zeroes(c.struct_itimerspec);
        spec.it_value.tv_sec = @intCast(@divTrunc(ms, 1000));
        spec.it_value.tv_nsec = @intCast(@mod(ms, 1000) * std.time.ns_per_ms);
        _ = c.timerfd_settime(app.synchronized_timer, 0, &spec, null);
    }

    fn onSynchronizedTimer(ctx: *anyopaque, fd: i32) void {
        const app: *App = @ptrCast(@alignCast(ctx));
        client.drain(fd);
        app.armSynchronized();
        app.win.redraw();
    }

    // ---- the keyboard ----

    const modifier_names = .{ .{ "Shift", shift_bit }, .{ "Control", ctrl_bit }, .{ "Mod1", alt_bit }, .{ "Mod4", super_bit } };

    /// The modifiers held, as zgtk_key and zgtk_mouse take them.
    fn modifiers(app: *const App) u16 {
        const state = app.disp.xkb_state orelse return 0;
        var bits: u16 = 0;
        inline for (modifier_names) |entry| {
            if (c.xkb_state_mod_name_is_active(state, entry[0], c.XKB_STATE_MODS_EFFECTIVE) > 0) bits |= entry[1];
        }
        return bits;
    }

    /// The modifiers that went into choosing evdev key `code`'s keysym,
    /// such as Shift for punctuation, as GDK reports them.
    fn consumed(app: *const App, code: u32) u16 {
        const state = app.disp.xkb_state orelse return 0;
        const keymap = app.disp.keymap orelse return 0;
        var bits: u16 = 0;
        inline for (modifier_names) |entry| {
            const index = c.xkb_keymap_mod_get_index(keymap, entry[0]);
            if (index != c.XKB_MOD_INVALID and c.xkb_state_mod_index_is_consumed2(state, code + 8, index, c.XKB_CONSUMED_MODE_GTK) > 0) bits |= entry[1];
        }
        return bits;
    }

    /// The window's shortcuts, as GTK has them, and the rest to the
    /// terminal shown.
    fn key(app: *App, sym: u32, code: u32) void {
        const pane = app.shown() orelse return;
        const mods = app.modifiers();
        if (mods & (ctrl_bit | shift_bit) == ctrl_bit | shift_bit) switch (c.xkb_keysym_to_lower(sym)) {
            c.XKB_KEY_t => return app.newTab(app.defaultProfile()),
            c.XKB_KEY_n => return app.newWindow(),
            c.XKB_KEY_w => return app.closeTab(app.current),
            c.XKB_KEY_c => return app.copy(pane),
            c.XKB_KEY_v => return app.paste(),
            else => {},
        };
        if (sym == c.XKB_KEY_Menu or (sym == c.XKB_KEY_F10 and mods & shift_bit != 0)) {
            const grid = pane.origin(app.terminalRect());
            return app.openMenu(grid[0], grid[1]);
        }
        if (sym == c.XKB_KEY_Insert and mods & shift_bit != 0) return app.paste();
        if (sym == c.XKB_KEY_Insert and mods & ctrl_bit != 0) return app.copy(pane);
        if (mods & (ctrl_bit | shift_bit | alt_bit) == ctrl_bit) switch (sym) {
            c.XKB_KEY_Page_Up => return app.cycle(-1),
            c.XKB_KEY_Page_Down => return app.cycle(1),
            c.XKB_KEY_1...c.XKB_KEY_9 => if (sym - c.XKB_KEY_1 < app.tabs.items.len) return app.select(sym - c.XKB_KEY_1),
            c.XKB_KEY_plus, c.XKB_KEY_equal => return app.setFontSize(app.font_size + 1),
            c.XKB_KEY_minus => return app.setFontSize(app.font_size - 1),
            c.XKB_KEY_0 => return app.setFontSize(app.settings.font_size),
            c.XKB_KEY_comma => return app.openPreferences(),
            else => {},
        };
        // The character the key stands for, without Control's changes, as
        // GDK gives it.
        var text: [4]u8 = undefined;
        var length: usize = 0;
        const unicode = c.xkb_keysym_to_utf32(sym);
        if (unicode >= 32 and unicode != 127) length = std.unicode.utf8Encode(@intCast(unicode), &text) catch 0;
        var name: [64:0]u8 = undefined;
        keyName(sym, &name);
        _ = core.zgtk_key(pane.core, &name, mods, app.consumed(code), &text, length, false);
        app.win.redraw();
    }

    /// Every copy of a selection flashes it for 150 ms.
    fn copy(app: *App, pane: *Pane) void {
        if (!core.zgtk_copy(pane.core)) return;
        if (app.copy_flash_timer >= 0) {
            var spec: c.struct_itimerspec = std.mem.zeroes(c.struct_itimerspec);
            spec.it_value.tv_nsec = 150 * std.time.ns_per_ms;
            if (c.timerfd_settime(app.copy_flash_timer, 0, &spec, null) == 0) app.copy_flash = true;
        }
        app.win.redraw();
    }

    fn onCopyFlashTimer(ctx: *anyopaque, fd: i32) void {
        const app: *App = @ptrCast(@alignCast(ctx));
        client.drain(fd);
        app.copy_flash = false;
        app.win.redraw();
    }

    /// Pastes the clipboard's text into the terminal shown.
    fn paste(app: *App) void {
        const mimes = [_][:0]const u8{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain" };
        const mime = for (mimes) |m| {
            if (app.disp.ownsSelection() or app.disp.selectionHas(m)) break m;
        } else return;
        app.disp.readSelection(mime, app, pasted);
    }

    fn pasted(ctx: ?*anyopaque, data: []const u8) void {
        const app: *App = @ptrCast(@alignCast(ctx.?));
        const pane = app.shown() orelse return;
        if (data.len == 0) return;
        _ = core.zgtk_paste(pane.core, data.ptr, data.len);
        app.win.redraw();
    }

    // ---- the pointer ----

    /// The terminal's button for an evdev button.
    fn terminalButton(button: u32) ?u8 {
        return switch (button) {
            c.BTN_LEFT => 1,
            c.BTN_MIDDLE => 2,
            c.BTN_RIGHT => 3,
            else => null,
        };
    }

    /// Mouse reports for a program that asked for them, unless Shift is
    /// held; otherwise a drag selects, wider with each repeated click, and
    /// the wheel scrolls back through the output.
    fn pointer(app: *App, pane: *Pane, ev: client.Input) void {
        const area = app.terminalRect();
        const mods = app.modifiers();
        switch (ev) {
            .press => |p| {
                if (!area.contains(.{ .x = p.x, .y = p.y })) return;
                const button = terminalButton(p.button) orelse return;
                const bit = @as(u32, 1) << @intCast(button);
                if (mods & shift_bit == 0) {
                    app.reported |= bit;
                    if (app.report(pane, 0, button, p.x, p.y)) return;
                    app.reported &= ~bit;
                }
                if (button == 3) return app.openMenu(p.x, p.y);
                if (button != 1) return;
                app.selection_unit = app.clickUnit(pane, p.x, p.y, p.time, mods);
                app.selecting = true;
                app.rectangle = mods & alt_bit != 0;
                app.selectAt(pane, p.x, p.y, true);
            },
            .release => |r| {
                const button = terminalButton(r.button) orelse return;
                const bit = @as(u32, 1) << @intCast(button);
                if (app.reported & bit != 0) {
                    app.reported &= ~bit;
                    _ = app.report(pane, 1, button, r.x, r.y);
                } else if (button == 1 and app.selecting) {
                    app.selectAt(pane, r.x, r.y, false);
                    app.selecting = false;
                    // Copy on select. A plain click selects nothing, so it
                    // neither leaves a highlighted cell nor replaces the
                    // clipboard.
                    if (app.selection_moved or app.selection_unit != select_cell) {
                        app.copy(pane);
                    } else core.zgtk_select_clear(pane.core);
                    app.win.redraw();
                }
            },
            .motion => |m| {
                if (app.selecting) return app.selectAt(pane, m.x, m.y, false);
                if (mods & shift_bit != 0 or !area.contains(.{ .x = m.x, .y = m.y })) return;
                var held: u8 = 0;
                for (1..4) |b| if (app.reported & (@as(u32, 1) << @intCast(b)) != 0) {
                    held = @intCast(b);
                    break;
                };
                // A local press must never become a reported drag.
                if (held != 0 or app.disp.buttons_held == 0) _ = app.report(pane, 2, held, m.x, m.y);
            },
            .scroll => |s| {
                if (!area.contains(.{ .x = s.x, .y = s.y }) or s.steps == 0) return;
                if (mods & shift_bit == 0 and core.zgtk_mouse_tracking(pane.core)) {
                    const button: u8 = if (s.horizontal) (if (s.steps < 0) 6 else 7) else if (s.steps < 0) 4 else 5;
                    for (0..@abs(s.steps)) |_| _ = app.report(pane, 0, button, s.x, s.y);
                } else if (!s.horizontal) core.zgtk_scroll(pane.core, s.steps * 3);
                app.win.redraw();
            },
            else => {},
        }
    }

    /// Reports a mouse action to the program; false when it did not ask
    /// for the mouse.
    fn report(app: *App, pane: *Pane, action: u8, button: u8, x: i32, y: i32) bool {
        const area = app.terminalRect();
        const grid = pane.origin(area);
        return core.zgtk_mouse(pane.core, action, button, x - area.x, y - area.y, @intCast(area.w), @intCast(area.h), @intCast(app.cell_w), @intCast(app.cell_h), @intCast(grid[0] - area.x), @intCast(grid[1] - area.y), app.modifiers(), app.reported != 0);
    }

    /// The cell under (x, y), held inside the grid.
    fn cellAt(app: *const App, pane: *const Pane, x: i32, y: i32) [2]u16 {
        const grid = pane.origin(app.terminalRect());
        return .{
            @intCast(std.math.clamp(@divFloor(x - grid[0], app.cell_w), 0, @as(i32, pane.columns) - 1)),
            @intCast(std.math.clamp(@divFloor(y - grid[1] + pane.scroll_px, app.cell_h), 0, @as(i32, pane.rows) - 1)),
        };
    }

    fn selectAt(app: *App, pane: *Pane, x: i32, y: i32, begin: bool) void {
        const cell = app.cellAt(pane, x, y);
        if (begin) {
            app.selection_cell = cell;
            app.selection_moved = false;
        } else if (cell[0] != app.selection_cell[0] or cell[1] != app.selection_cell[1]) app.selection_moved = true;
        _ = core.zgtk_select(pane.core, cell[0], cell[1], begin, app.selection_unit, app.rectangle);
        app.win.redraw();
    }

    /// Repeated clicks on one cell widen the selection, as in GTK: a word
    /// (up to whitespace with Shift), then quoted text, then the logical
    /// line.
    fn clickUnit(app: *App, pane: *const Pane, x: i32, y: i32, time: u32, mods: u16) u8 {
        const cell = app.cellAt(pane, x, y);
        const again = app.click_count > 0 and cell[0] == app.selection_cell[0] and cell[1] == app.selection_cell[1] and
            time -% app.last_click <= double_click_ms;
        app.click_count = if (again) @min(app.click_count + 1, 4) else 1;
        app.last_click = time;
        return switch (app.click_count) {
            1 => select_cell,
            2 => if (mods & shift_bit != 0) select_whitespace else select_word,
            3 => select_quote,
            else => select_logical_line,
        };
    }

    /// Forgets a drag or presses in progress, as when the tab changes.
    fn endPointer(app: *App) void {
        app.selecting = false;
        app.reported = 0;
        app.click_count = 0;
    }

    // ---- the window's callbacks ----

    fn paint(ctx: *anyopaque, p: *ui.Paint) ?Rect {
        const app: *App = @ptrCast(@alignCast(ctx));
        app.frame_paint = p;
        defer app.frame_paint = null;
        app.ui.begin(.none, p.surface());
        app.pass();
        app.ui.end();
        app.ui.changed = false;
        return null;
    }

    /// The context menu, over everything.
    fn overlay(ctx: *anyopaque, p: *ui.Paint) ?Rect {
        const app: *App = @ptrCast(@alignCast(ctx));
        return app.ui.overlay(p.surface());
    }

    fn onWindowClose(ctx: *anyopaque) void {
        const app: *App = @ptrCast(@alignCast(ctx));
        while (app.tabs.items.len > 0) app.tabs.pop().?.destroy();
        app.disp.quit();
    }
};

// ---- the terminals' host ----

fn paneOf(host: ?*anyopaque) *Pane {
    return @ptrCast(@alignCast(host.?));
}

fn rgb(colour: u32) ui.Color {
    return .hex(@truncate(colour));
}

fn hostWrite(host: ?*anyopaque, bytes: [*]const u8, length: usize) callconv(.c) void {
    const pane = paneOf(host);
    if (pane.output_ended or length == 0) return;
    pane.pending.appendSlice(gpa, bytes[0..length]) catch return;
    pane.flush();
}

fn hostTitle(host: ?*anyopaque, bytes: [*]const u8, length: usize) callconv(.c) void {
    const pane = paneOf(host);
    // Window titles are UTF-8.
    if (!std.unicode.utf8ValidateSlice(bytes[0..length])) return;
    pane.title.clearRetainingCapacity();
    pane.title.appendSlice(gpa, bytes[0..length]) catch {};
    pane.app.titleChanged(pane);
}

fn hostClipboard(host: ?*anyopaque, bytes: [*]const u8, length: usize) callconv(.c) void {
    const text = bytes[0..length];
    paneOf(host).app.disp.setSelection(.{ .items = &.{
        .{ .mime = "text/plain;charset=utf-8", .data = text },
        .{ .mime = "UTF8_STRING", .data = text },
        .{ .mime = "text/plain", .data = text },
    } });
}

fn hostIgnore(_: ?*anyopaque) callconv(.c) void {}
fn hostNotify(_: ?*anyopaque, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {}
fn hostProgress(_: ?*anyopaque, _: bool, _: u8, _: u8) callconv(.c) void {}
const TerminalImage = native.TerminalImage;

/// Draws the crop of a Kitty image the terminal places, scaled to its
/// cells, clipped to the grid as GTK clips it. The toolkit draws whole
/// images, so the whole image is drawn at the crop's scale where the crop
/// lands, and clipped to the crop.
fn drawImage(host: ?*anyopaque, image: *const TerminalImage) callconv(.c) void {
    const pane = paneOf(host);
    const app = pane.app;
    const p = app.frame_paint orelse return;
    const cv = app.canvas orelse return;
    if (image.pixels == null or image.width == 0 or image.height == 0 or
        image.length != @as(usize, image.width) * image.height * 4 or
        image.source_width == 0 or image.source_height == 0 or image.pixel_width == 0 or image.pixel_height == 0 or
        image.source_x > image.width or image.source_width > image.width - image.source_x or
        image.source_y > image.height or image.source_height > image.height - image.source_y) return;
    const left = app.left + image.viewport_col * app.cell_w + @as(i32, @intCast(image.x_offset));
    const top = app.top + image.viewport_row * app.cell_h + @as(i32, @intCast(image.y_offset)) - pane.scroll_px;
    const crop: Rect = .{ .x = left, .y = top, .w = @intCast(image.pixel_width), .h = @intCast(image.pixel_height) };
    // The grid, with the row that fractional scrolling brings in.
    const grid: Rect = .{ .x = app.left, .y = app.top, .w = @as(i32, pane.columns) * app.cell_w, .h = (@as(i32, pane.rows) + 1) * app.cell_h };
    const sx = @as(f64, @floatFromInt(image.pixel_width)) / @as(f64, @floatFromInt(image.source_width));
    const sy = @as(f64, @floatFromInt(image.pixel_height)) / @as(f64, @floatFromInt(image.source_height));
    const whole: Rect = .{
        .x = left - @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(image.source_x)) * sx))),
        .y = top - @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(image.source_y)) * sy))),
        .w = @intFromFloat(@round(@as(f64, @floatFromInt(image.width)) * sx)),
        .h = @intFromFloat(@round(@as(f64, @floatFromInt(image.height)) * sy)),
    };
    const img = pane.imageFor(image) orelse return;
    p.drawImage(cv.within(grid).within(crop), img, whole);
}

/// Each frame is drawn whole, so there is no retained scene to shift.
fn shiftScene(_: ?*anyopaque, _: i32, _: u16, _: u32) callconv(.c) bool {
    return false;
}

/// Cell (x, y)'s rectangle, `columns` wide, on the frame's canvas.
fn cellRect(pane: *const Pane, x: u16, y: u16, columns: u16) Rect {
    const app = pane.app;
    return .{
        .x = app.left + @as(i32, x) * app.cell_w,
        .y = app.top + @as(i32, y) * app.cell_h - pane.scroll_px,
        .w = @as(i32, columns) * app.cell_w,
        .h = app.cell_h,
    };
}

fn beginFrame(host: ?*anyopaque, background: u32, scroll_offset: f32, _: bool) callconv(.c) void {
    const pane = paneOf(host);
    const app = pane.app;
    pane.background = background & 0xffffff;
    pane.scroll_px = @intFromFloat(@round(scroll_offset * @as(f32, @floatFromInt(app.cell_h))));
    // The whole terminal, padding too: each frame is drawn from nothing.
    const cv = app.canvas orelse return;
    cv.fill(app.terminalRect(), rgb(background));
}

fn drawBackground(host: ?*anyopaque, x: u16, y: u16, columns: u16, background: u32, _: bool) callconv(.c) void {
    const pane = paneOf(host);
    const cv = pane.app.canvas orelse return;
    cv.fill(cellRect(pane, x, y, columns), rgb(background));
}

/// flags: 1 bold, 2 italic, 4 underline, 8 strikethrough, 16 faint,
/// 32 selected, 64 overline, 128 and 256 search matches (the current one
/// 256), as core.zig sets them; colours as gtk.c draws them.
fn drawCell(host: ?*anyopaque, x: u16, y: u16, columns: u8, text: [*]const u8, length: usize, foreground: u32, background: u32, underline: u32, flags: u16) callconv(.c) void {
    const pane = paneOf(host);
    const app = pane.app;
    const r = cellRect(pane, x, y, columns);
    // Glyphs stay inside their cells, as in GTK.
    const cv = (app.canvas orelse return).within(r);
    // A copied selection briefly swaps its colours.
    const flash = flags & 32 != 0 and app.copy_flash;
    var behind = background;
    if (flash) {
        behind = foreground;
        cv.fill(r, rgb(behind));
    } else if (flags & (32 | 256 | 128) != 0) {
        behind = if (flags & 32 != 0) 0x365880 else if (flags & 256 != 0) 0xc8a15a else 0x625022;
        cv.fill(r, rgb(behind));
    }
    if (length > 0) {
        var colour = rgb(if (flash) background else if (flags & 256 != 0 and flags & 32 == 0) 0x141414 else foreground);
        if (flags & 16 != 0) colour = ui.Color.mix(rgb(behind), colour, 1, 2);
        // On the terminal font's baseline, whichever font has the glyph.
        if (!drawPseudographics(cv, r, text[0..length], colour)) {
            const f = app.fontFor(flags & 3, text[0..length]);
            cv.text(f, .{ .x = r.x, .y = r.y + app.text_offset + app.fonts[flags & 3].y - f.y }, colour, text[0..length]);
        }
    }
    const line = rgb(underline);
    if (flags & 4 != 0) cv.fill(.{ .x = r.x, .y = r.y + r.h - 2, .w = r.w, .h = 1 }, line);
    if (flags & 8 != 0) cv.fill(.{ .x = r.x, .y = r.y + @divTrunc(r.h, 2), .w = r.w, .h = 1 }, line);
    if (flags & 64 != 0) cv.fill(.{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, line);
}

/// Box Drawing and Block Elements fill cell `r` exactly in `colour`,
/// instead of the font's glyphs, which leave seams between rows. False for
/// any other text.
fn drawPseudographics(cv: ui.Canvas, r: Rect, text: []const u8, colour: ui.Color) bool {
    // U+2500 to U+259F are E2 94..96 xx in UTF-8; anything else is text.
    if (text.len != 3 or text[0] != 0xe2 or text[1] < 0x94 or text[1] > 0x96) return false;
    if (r.w <= 0 or r.h <= 0 or r.w > 4096 or r.h > 4096) return false;
    const w: usize = @intCast(r.w);
    const h: usize = @intCast(r.h);
    const mask = gpa.alloc(u8, w * h) catch return false;
    defer gpa.free(mask);
    if (!core.zgtk_pseudographics(text.ptr, text.len, @intCast(w), @intCast(h), w, mask.ptr, mask.len)) return false;
    for (0..h) |y| for (0..w) |x| {
        const a = mask[y * w + x];
        if (a == 0) continue;
        const p: ui.Point = .{ .x = r.x + @as(i32, @intCast(x)), .y = r.y + @as(i32, @intCast(y)) };
        if (cv.sets(p)) cv.put(p, if (a == 255) colour else ui.Color.mix(cv.get(p), colour, a, 255));
    };
    return true;
}

/// style: 0 bar, 1 block, 2 underline, 3 hollow; hollow whenever the
/// window does not have the keyboard, as in GTK.
fn drawCursor(host: ?*anyopaque, x: u16, y: u16, columns: u8, style: u8, colour: u32) callconv(.c) void {
    const pane = paneOf(host);
    const app = pane.app;
    const cv = app.canvas orelse return;
    const r = cellRect(pane, x, y, columns);
    const col = rgb(colour);
    switch (if (app.win.focused) style else 3) {
        0 => cv.fill(.{ .x = r.x, .y = r.y, .w = 2, .h = r.h }, col),
        2 => cv.fill(.{ .x = r.x, .y = r.y + r.h - 2, .w = r.w, .h = 2 }, col),
        3 => cv.outline(r, col),
        // A block lets the glyph show through it, as in GTK.
        else => {
            var py = r.y;
            while (py < r.y + r.h) : (py += 1) {
                var px = r.x;
                while (px < r.x + r.w) : (px += 1) {
                    const p: ui.Point = .{ .x = px, .y = py };
                    if (cv.sets(p)) cv.put(p, ui.Color.mix(cv.get(p), col, 45, 100));
                }
            }
        },
    }
}

// ---- input ----

const select_cell = 0;
const select_word = 1;
const select_whitespace = 3;
const select_quote = 4;
const select_logical_line = 5;
/// How soon a second click must follow for a double click, in
/// milliseconds.
const double_click_ms = 400;

fn input(ctx: *anyopaque, ev: client.Input) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    const menu_open = app.ui.menu != null;
    switch (ev) {
        // An open menu takes the keys: arrows, Return and Escape.
        .key => |k| if (!menu_open) return app.key(k.sym, k.code),
        .focus => |on| {
            if (app.shown()) |pane| core.zgtk_focus(pane.core, on);
            app.win.redraw();
            return;
        },
        else => {},
    }
    if (!menu_open) if (app.shown()) |pane| app.pointer(pane, ev);
    const u = &app.ui;
    if (app.menu_opened) {
        // The press that opened the menu is not a click outside it.
        app.menu_opened = false;
        if (ev == .press) u.pointer = .{ .x = ev.press.x, .y = ev.press.y };
        return;
    }
    // Then the tabs, and the menu.
    const e: ui.Event = switch (ev) {
        .motion => |m| blk: {
            u.pointer = .{ .x = m.x, .y = m.y };
            break :blk .motion;
        },
        .leave => blk: {
            u.pointer = .{ .x = -1, .y = -1 };
            break :blk .motion;
        },
        .press => |p| blk: {
            u.pointer = .{ .x = p.x, .y = p.y };
            break :blk .{ .press = .{ .button = p.button, .time = p.time } };
        },
        .release => |r| blk: {
            u.pointer = .{ .x = r.x, .y = r.y };
            break :blk .{ .release = r.button };
        },
        .scroll => |s| .{ .scroll = s.steps },
        .key => |k| .{ .key = .{ .key = .fromKeysym(k.sym, k.utf8), .mods = k.mods } },
        .focus => unreachable,
    };
    u.begin(e, null);
    app.pass();
    u.end();
    if (u.changed or e != .motion) app.win.redraw();
    u.changed = false;
}

fn precise(ctx: *anyopaque, ev: client.Precise) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    const k = switch (ev) {
        .key_release => |k| k,
        .axis => return,
    };
    const pane = app.shown() orelse return;
    var name: [64:0]u8 = undefined;
    keyName(k.sym, &name);
    _ = core.zgtk_key(pane.core, &name, app.modifiers(), 0, "", 0, true);
}

/// The keysym's name, which is GDK's key name too.
fn keyName(sym: u32, name: *[64:0]u8) void {
    if (c.xkb_keysym_get_name(sym, name, name.len) < 0) name[0] = 0;
}
