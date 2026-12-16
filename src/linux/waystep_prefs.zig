//! Zigonaut's Preferences under WayStep: a toolkit window, in the look of
//! WayStep's control centre, with the GTK settings window's Appearance,
//! Terminal and Profiles pages. Each change is saved at once through
//! settings.c, which checks the whole file first; an invalid edit shows
//! why and leaves the saved settings as they were, as in GTK.

const std = @import("std");
const c = @import("waystep-c");
const toolkit = @import("toolkit");
const ui = toolkit.ui;
const client = toolkit.client;
const Id = ui.Id;
const Rect = ui.Rect;
const native = @import("images.zig").c;
const Settings = native.Settings;

const gpa = std.heap.c_allocator;

/// Who opened the window: told when saved settings change, and when the
/// window closes (after which the Prefs is gone).
pub const Owner = struct {
    ctx: *anyopaque,
    applied: *const fn (ctx: *anyopaque) void,
    closed: *const fn (ctx: *anyopaque) void,
};

const Page = enum { appearance, terminal, profiles };
const page_titles = [_][]const u8{ "Appearance", "Terminal", "Profiles" };
const error_colour: ui.Color = .{ .r = 0x90, .g = 0, .b = 0 };

/// A choice field's names, from settings.c.
fn choices(key: [*:0]const u8) []const []const u8 {
    const names = native.settings_choices(key) orelse return &.{};
    var n: usize = 0;
    while (names[n] != null) n += 1;
    const out = gpa.alloc([]const u8, n) catch return &.{};
    for (out, 0..) |*o, i| o.* = std.mem.span(names[i]);
    return out;
}

pub const Prefs = struct {
    disp: *client.Display,
    win: *client.Surface,
    ui: ui.Context,
    live: *Settings,
    /// The settings as edited, saved and made live whenever valid.
    draft: Settings,
    owner: Owner,
    page: Page = .appearance,
    message: [512]u8 = undefined,
    message_len: usize = 0,
    // ---- the controls, mirroring `draft` ----
    font: ui.TextField,
    size: f32 = 0,
    line_height: f32 = 0,
    padding_x: f32 = 0,
    padding_y: f32 = 0,
    weight: usize = 0,
    bold_weight: usize = 0,
    position: usize = 0,
    scheme: usize = 0,
    light: usize = 0,
    dark: usize = 0,
    intense: usize = 0,
    scrollback: ui.TextField,
    columns: ui.TextField,
    rows: ui.TextField,
    limit: ui.TextField,
    hold: bool = false,
    clipboard: bool = false,
    profile_list: ui.Context.ListState = .{ .selected = 0 },
    name: ui.TextField,
    shell: ui.TextField,
    command: ui.TextField,
    directory: ui.TextField,
    weights: []const []const u8,
    positions: []const []const u8,
    schemes: []const []const u8,
    themes: []const []const u8,
    intense_styles: []const []const u8,

    /// Opens the window on `settings`, its look from `context`'s fonts
    /// and palette.
    pub fn open(disp: *client.Display, lib: *toolkit.font.Library, config: ui.FontConfig, palette: ui.Palette, settings: *Settings, owner: Owner) !*Prefs {
        const p = try gpa.create(Prefs);
        errdefer gpa.destroy(p);
        var context = try ui.Context.init(gpa, lib, config);
        context.theme.palette = palette;
        const f = context.theme.fonts.normal;
        const field: Rect = .{ .h = context.theme.metrics.field_height };
        p.* = .{
            .disp = disp,
            .win = undefined,
            .ui = context,
            .live = settings,
            .draft = settings.*,
            .owner = owner,
            .font = .init(f, field),
            .scrollback = .init(f, field),
            .columns = .init(f, field),
            .rows = .init(f, field),
            .limit = .init(f, field),
            .name = .init(f, field),
            .shell = .init(f, field),
            .command = .init(f, field),
            .directory = .init(f, field),
            .weights = choices("fontWeight"),
            .positions = choices("contentPosition"),
            .schemes = choices("colourScheme"),
            .themes = choices("lightTheme"),
            .intense_styles = choices("intenseText"),
        };
        p.profile_list.selected = @intCast(settings.default_profile);
        p.load();
        p.win = try disp.window(.{
            .ctx = p,
            .paint = paint,
            .overlay = overlay,
            .ui = &p.ui,
            .input = input,
            .close = close,
        }, "Zigonaut Preferences", "com.spiralpoint.zigonaut", 560, 560);
        p.win.setMinSize(480, 420);
        return p;
    }

    pub fn raise(p: *Prefs) void {
        p.disp.activate(p.win);
    }

    /// The controls from `draft`.
    fn load(p: *Prefs) void {
        const d = &p.draft;
        p.font.setText(gpa, std.mem.sliceTo(&d.font, 0)) catch {};
        p.size = @floatFromInt(d.font_size);
        p.line_height = @floatFromInt(d.line_height);
        p.padding_x = @floatFromInt(d.padding_x);
        p.padding_y = @floatFromInt(d.padding_y);
        p.weight = @intCast(d.font_weight);
        p.bold_weight = @intCast(d.intense_weight);
        p.position = @intCast(d.centred);
        p.scheme = @intCast(d.scheme);
        p.light = @intCast(d.light_theme);
        p.dark = @intCast(d.dark_theme);
        p.intense = @intCast(d.intense);
        p.hold = d.hold_on_exit != 0;
        p.clipboard = d.clipboard != 0;
        setNumber(&p.scrollback, d.scrollback);
        setNumber(&p.columns, d.columns);
        setNumber(&p.rows, d.rows);
        setNumber(&p.limit, d.clipboard_limit);
        p.loadProfile();
    }

    fn loadProfile(p: *Prefs) void {
        const i = @min(p.profile_list.selected orelse 0, @as(usize, @intCast(p.draft.profile_count - 1)));
        p.profile_list.selected = i;
        const profile = &p.draft.profiles[i];
        p.name.setText(gpa, std.mem.sliceTo(&profile.name, 0)) catch {};
        p.shell.setText(gpa, std.mem.sliceTo(&profile.shell, 0)) catch {};
        p.command.setText(gpa, std.mem.sliceTo(&profile.command, 0)) catch {};
        p.directory.setText(gpa, std.mem.sliceTo(&profile.directory, 0)) catch {};
    }

    fn setNumber(field: *ui.TextField, value: c_int) void {
        var buffer: [16]u8 = undefined;
        field.setText(gpa, std.fmt.bufPrint(&buffer, "{d}", .{value}) catch "") catch {};
    }

    fn say(p: *Prefs, text: []const u8) void {
        p.message_len = @min(text.len, p.message.len);
        @memcpy(p.message[0..p.message_len], text[0..p.message_len]);
    }

    /// Saves `draft` when settings.c finds it valid, and makes it live.
    fn commit(p: *Prefs) void {
        var err: ?*native.GError = null;
        if (native.settings_save(&p.draft, &err) == 0) {
            if (err) |e| {
                p.say(std.mem.span(e.message));
                native.g_error_free(e);
            } else p.say("The settings could not be saved.");
            return;
        }
        p.message_len = 0;
        p.live.* = p.draft;
        p.owner.applied(p.owner.ctx);
    }

    /// Copies `text` into a settings string, or says why not.
    fn setString(p: *Prefs, buffer: []u8, text: []const u8) bool {
        if (text.len >= buffer.len) {
            p.say("That is too long.");
            return false;
        }
        @memcpy(buffer[0..text.len], text);
        buffer[text.len] = 0;
        return true;
    }

    fn setInt(p: *Prefs, target: *c_int, field: *const ui.TextField) void {
        target.* = std.fmt.parseInt(c_int, std.mem.trim(u8, field.text.items, " "), 10) catch return p.say("Enter a whole number.");
        p.commit();
    }

    // ---- the pages ----

    fn pass(p: *Prefs) !void {
        const u = &p.ui;
        const pal = &u.theme.palette;
        const w = p.win.width;
        // The pages' tabs, as the terminal window's tabs are drawn.
        const th = u.theme.metrics.button_height + 2;
        const strip = 3 + th + 4;
        u.fill(.{ .x = 0, .y = 0, .w = w, .h = strip }, pal.shade);
        u.fill(.{ .x = 0, .y = strip, .w = w, .h = p.win.height - strip }, pal.gray);
        u.fill(.{ .x = 0, .y = strip - 1, .w = w, .h = 1 }, pal.outline);
        var x: i32 = 8;
        for (page_titles, 0..) |title, i| {
            const chosen = @backingInt(p.page) == i;
            const tw = u.textWidth(null, title) + 28;
            const r: Rect = .{ .x = x, .y = if (chosen) 7 else 9, .w = tw, .h = if (chosen) strip - 7 else strip - 10 };
            if (u.pressIn(Id.of("prefs-page", i), r) != null) p.page = @fromBackingInt(@intCast(i));
            _ = u.released(Id.of("prefs-page", i));
            if (u.painting()) {
                const cv = u.canvas();
                if (chosen) {
                    cv.fill(r, pal.gray);
                    cv.fill(.{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, pal.outline);
                    cv.fill(.{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, pal.outline);
                    cv.fill(.{ .x = r.x + r.w - 1, .y = r.y, .w = 1, .h = r.h }, pal.outline);
                    cv.fill(.{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = 1 }, pal.white);
                } else ui.look.face(cv, pal, r, .normal, .vertical);
                const f = u.theme.fonts.normal;
                u.text(f, r.x + 14, r.y + @divTrunc(r.h - @as(i32, @intCast(f.height)), 2), pal.black, title);
            }
            x += tw + 2;
        }
        const area: Rect = .{ .x = 0, .y = strip, .w = w, .h = p.win.height - strip };
        switch (p.page) {
            .appearance => try p.appearance(area),
            .terminal => try p.terminal(area),
            .profiles => try p.profiles(area),
        }
    }

    /// The note along the foot: why the last edit was not saved, or how
    /// saving works.
    fn note(p: *Prefs, l: *ui.Layout) !ui.Layout.Handle {
        return l.wrapLabel(l.root, p.noteText(), .small, .{});
    }

    fn noteText(p: *const Prefs) []const u8 {
        return if (p.message_len > 0) p.message[0..p.message_len] else "Changes are saved as you make them and apply to every open terminal.";
    }

    fn paintNote(p: *Prefs, r: Rect) void {
        p.ui.label(r, p.noteText(), .{ .font = p.ui.theme.small, .wrap = true, .color = if (p.message_len > 0) error_colour else null });
    }

    /// A slider and its value, as "12 pt".
    fn sliderRow(p: *Prefs, l: *ui.Layout, form: ui.Layout.Handle, title: []const u8, sample: []const u8) ![3]ui.Layout.Handle {
        const u = &p.ui;
        const row = try l.formRow(form, title);
        const bar = try l.slider(row.row, .{ .expand = true, .min_width = 6 * u.theme.metrics.line_height });
        const value = try l.leaf(row.row, .fixed(u.labelWidth(u.theme.small, sample)), .fixed(u.theme.metrics.small_height), .{ .@"align" = .center });
        return .{ row.label, bar, value };
    }

    fn sliderValue(p: *Prefs, r: Rect, value: f32, unit: []const u8) void {
        var buffer: [32]u8 = undefined;
        p.ui.label(r, std.fmt.bufPrint(&buffer, "{d}{s}", .{ @as(i32, @intFromFloat(@round(value))), unit }) catch "", .{ .font = p.ui.theme.small });
    }

    /// Sets `target` from a slider moved to `value`, in steps of `step`.
    fn slid(p: *Prefs, target: *c_int, value: *f32, step: f32) void {
        value.* = @round(value.* / step) * step;
        const v: c_int = @intFromFloat(value.*);
        if (v == target.*) return;
        target.* = v;
        p.commit();
    }

    fn appearance(p: *Prefs, area: Rect) !void {
        const u = &p.ui;
        var l = try u.layout(area, .{ .spacing = .wide, .inset = .wide });
        const text = try l.group(l.root, .{});
        const text_form = try l.form(text, .{});
        const family = try l.formRow(text_form, "Family");
        const family_field = try l.field(family.row, .{ .expand = true });
        const size = try p.sliderRow(&l, text_form, "Size", "40 pt");
        const weight = try l.formRow(text_form, "Weight");
        const weight_pop = try l.popUp(weight.row, p.weights, .{});
        const bold = try l.formRow(text_form, "Bold weight");
        const bold_pop = try l.popUp(bold.row, p.weights, .{});
        const line = try p.sliderRow(&l, text_form, "Line height", "200%");

        const space = try l.group(l.root, .{});
        const space_form = try l.form(space, .{});
        const pad_x = try p.sliderRow(&l, space_form, "Side padding", "64 px");
        const pad_y = try p.sliderRow(&l, space_form, "Top padding", "64 px");
        const position = try l.formRow(space_form, "Content");
        const position_pop = try l.popUp(position.row, p.positions, .{});

        const colours = try l.group(l.root, .{});
        const colour_form = try l.form(colours, .{});
        const scheme = try l.formRow(colour_form, "Colour scheme");
        const scheme_pop = try l.popUp(scheme.row, p.schemes, .{});
        const light = try l.formRow(colour_form, "Light theme");
        const light_pop = try l.popUp(light.row, p.themes, .{});
        const dark = try l.formRow(colour_form, "Dark theme");
        const dark_pop = try l.popUp(dark.row, p.themes, .{});
        const intense = try l.formRow(colour_form, "Intense text");
        const intense_pop = try l.popUp(intense.row, p.intense_styles, .{});
        _ = try l.glue(l.root);
        const note_label = try p.note(&l);
        l.solve();

        const d = &p.draft;
        u.frameBox(l.rect(text), "Text");
        u.label(l.rect(family.label), "Family", .{});
        switch (try u.textField(Id.of("prefs-font", 0), &p.font, l.rect(family_field), .{ .placeholder = "Monospace" })) {
            .edited, .submitted => if (p.setString(&d.font, p.font.text.items)) p.commit(),
            .none => {},
        }
        u.label(l.rect(size[0]), "Size", .{});
        if (u.settingSlider(Id.of("prefs-size", 0), l.rect(size[1]), &p.size, .{ .min = 6, .max = 40 })) p.slid(&d.font_size, &p.size, 1);
        p.sliderValue(l.rect(size[2]), p.size, " pt");
        u.label(l.rect(weight.label), "Weight", .{});
        if (try u.popUp(Id.of("prefs-weight", 0), l.rect(weight_pop), &p.weight, .{ .items = p.weights })) {
            d.font_weight = @intCast(p.weight);
            p.commit();
        }
        u.label(l.rect(bold.label), "Bold weight", .{});
        if (try u.popUp(Id.of("prefs-bold", 0), l.rect(bold_pop), &p.bold_weight, .{ .items = p.weights })) {
            d.intense_weight = @intCast(p.bold_weight);
            p.commit();
        }
        u.label(l.rect(line[0]), "Line height", .{});
        if (u.settingSlider(Id.of("prefs-line", 0), l.rect(line[1]), &p.line_height, .{ .min = 75, .max = 200 })) p.slid(&d.line_height, &p.line_height, 5);
        p.sliderValue(l.rect(line[2]), p.line_height, "%");

        u.frameBox(l.rect(space), "Spacing");
        u.label(l.rect(pad_x[0]), "Side padding", .{});
        if (u.settingSlider(Id.of("prefs-pad-x", 0), l.rect(pad_x[1]), &p.padding_x, .{ .min = 0, .max = 64 })) p.slid(&d.padding_x, &p.padding_x, 1);
        p.sliderValue(l.rect(pad_x[2]), p.padding_x, " px");
        u.label(l.rect(pad_y[0]), "Top padding", .{});
        if (u.settingSlider(Id.of("prefs-pad-y", 0), l.rect(pad_y[1]), &p.padding_y, .{ .min = 0, .max = 64 })) p.slid(&d.padding_y, &p.padding_y, 1);
        p.sliderValue(l.rect(pad_y[2]), p.padding_y, " px");
        u.label(l.rect(position.label), "Content", .{});
        if (try u.popUp(Id.of("prefs-position", 0), l.rect(position_pop), &p.position, .{ .items = p.positions })) {
            d.centred = @intCast(p.position);
            p.commit();
        }

        u.frameBox(l.rect(colours), "Colours");
        u.label(l.rect(scheme.label), "Colour scheme", .{});
        if (try u.popUp(Id.of("prefs-scheme", 0), l.rect(scheme_pop), &p.scheme, .{ .items = p.schemes })) {
            d.scheme = @intCast(p.scheme);
            p.commit();
        }
        u.label(l.rect(light.label), "Light theme", .{});
        if (try u.popUp(Id.of("prefs-light", 0), l.rect(light_pop), &p.light, .{ .items = p.themes })) {
            d.light_theme = @intCast(p.light);
            p.commit();
        }
        u.label(l.rect(dark.label), "Dark theme", .{});
        if (try u.popUp(Id.of("prefs-dark", 0), l.rect(dark_pop), &p.dark, .{ .items = p.themes })) {
            d.dark_theme = @intCast(p.dark);
            p.commit();
        }
        u.label(l.rect(intense.label), "Intense text", .{});
        if (try u.popUp(Id.of("prefs-intense", 0), l.rect(intense_pop), &p.intense, .{ .items = p.intense_styles })) {
            d.intense = @intCast(p.intense);
            p.commit();
        }
        p.paintNote(l.rect(note_label));
    }

    fn terminal(p: *Prefs, area: Rect) !void {
        const u = &p.ui;
        var l = try u.layout(area, .{ .spacing = .wide, .inset = .wide });
        const number_w = 8 * u.theme.metrics.line_height;
        const behaviour = try l.group(l.root, .{});
        const form = try l.form(behaviour, .{});
        const scrollback = try l.formRow(form, "Scrollback lines");
        const scrollback_field = try l.field(scrollback.row, .{ .min_width = number_w });
        const columns = try l.formRow(form, "New window columns");
        const columns_field = try l.field(columns.row, .{ .min_width = number_w });
        const rows = try l.formRow(form, "New window rows");
        const rows_field = try l.field(rows.row, .{ .min_width = number_w });
        const hold = try l.checkBox(behaviour, "Keep tabs open after the shell exits", .{});

        const clip = try l.group(l.root, .{});
        const allow = try l.checkBox(clip, "Let programs write to the clipboard", .{});
        const clip_form = try l.form(clip, .{});
        const limit = try l.formRow(clip_form, "Largest write (bytes)");
        const limit_field = try l.field(limit.row, .{ .min_width = number_w });
        const clip_hint = "Programs write with OSC 52. Copying a selection always works.";
        const hint_label = try l.wrapLabel(clip, clip_hint, .small, .{});
        _ = try l.glue(l.root);
        const note_label = try p.note(&l);
        l.solve();

        const d = &p.draft;
        u.frameBox(l.rect(behaviour), "Terminal");
        inline for (.{ .{ scrollback, scrollback_field, "Scrollback lines", &p.scrollback, &d.scrollback }, .{ columns, columns_field, "New window columns", &p.columns, &d.columns }, .{ rows, rows_field, "New window rows", &p.rows, &d.rows } }, 0..) |entry, i| {
            u.label(l.rect(entry[0].label), entry[2], .{});
            switch (try u.textField(Id.of("prefs-number", i), entry[3], l.rect(entry[1]), .{})) {
                .edited, .submitted => p.setInt(entry[4], entry[3]),
                .none => {},
            }
        }
        if (u.checkBox(Id.of("prefs-hold", 0), l.rect(hold), "Keep tabs open after the shell exits", &p.hold)) {
            d.hold_on_exit = @intFromBool(p.hold);
            p.commit();
        }
        u.frameBox(l.rect(clip), "Clipboard");
        if (u.checkBox(Id.of("prefs-clipboard", 0), l.rect(allow), "Let programs write to the clipboard", &p.clipboard)) {
            d.clipboard = @intFromBool(p.clipboard);
            p.commit();
        }
        u.label(l.rect(limit.label), "Largest write (bytes)", .{});
        switch (try u.textField(Id.of("prefs-limit", 0), &p.limit, l.rect(limit_field), .{})) {
            .edited, .submitted => p.setInt(&d.clipboard_limit, &p.limit),
            .none => {},
        }
        u.label(l.rect(hint_label), clip_hint, .{ .font = u.theme.small, .wrap = true });
        p.paintNote(l.rect(note_label));
    }

    /// The list's rows: each profile's name, the default marked.
    const ProfileRows = struct {
        p: *Prefs,
        pub fn drawRow(r: ProfileRows, u: *ui.Context, row: ui.Context.Row) void {
            const d = &r.p.draft;
            const name = std.mem.sliceTo(&d.profiles[row.index].name, 0);
            var buffer: [160]u8 = undefined;
            const label = if (row.index == d.default_profile) std.fmt.bufPrint(&buffer, "{s} (default)", .{name}) catch name else name;
            u.label(.{ .x = 6, .y = 0, .w = row.rect.w - 12, .h = row.rect.h }, label, .{});
        }
    };

    fn profiles(p: *Prefs, area: Rect) !void {
        const u = &p.ui;
        var l = try u.layout(area, .{ .spacing = .wide, .inset = .wide });
        const top = try l.row(l.root, .{ .spacing = .wide });
        const list = try l.list(top, 6, .{ .expand = true });
        const buttons = try l.column(top, .{ .homogeneous = true });
        const add = try l.button(buttons, "Add", .{});
        const remove = try l.button(buttons, "Remove", .{});
        const default = try l.button(buttons, "Make Default", .{});
        const detail = try l.group(l.root, .{});
        const form = try l.form(detail, .{});
        const fields = [_]struct { []const u8, *ui.TextField, []const u8 }{
            .{ "Name", &p.name, "" },
            .{ "Shell", &p.shell, "/bin/bash" },
            .{ "Command", &p.command, "Empty starts the shell" },
            .{ "Folder", &p.directory, "Empty inherits the launcher's" },
        };
        var rows: [fields.len]ui.Layout.FormRow = undefined;
        var boxes: [fields.len]ui.Layout.Handle = undefined;
        for (fields, 0..) |f, i| {
            rows[i] = try l.formRow(form, f[0]);
            boxes[i] = try l.field(rows[i].row, .{ .expand = true });
        }
        const hint = "Ctrl+Shift+T and new windows start the default profile. Changes apply to new tabs.";
        const hint_label = try l.wrapLabel(detail, hint, .small, .{});
        _ = try l.glue(l.root);
        const note_label = try p.note(&l);
        l.solve();

        const d = &p.draft;
        const count: usize = @intCast(d.profile_count);
        const before = p.profile_list.selected;
        _ = u.list(Id.of("prefs-profiles", 0), l.rect(list), count, &p.profile_list, ProfileRows{ .p = p }, .{});
        if (p.profile_list.selected != before) p.loadProfile();
        const i = p.profile_list.selected orelse 0;
        if (u.button(Id.of("prefs-add", 0), l.rect(add), "Add", .{ .enabled = count < native.ZGTK_MAX_PROFILES })) {
            const n = count;
            d.profiles[n] = d.profiles[@intCast(d.default_profile)];
            var buffer: [32]u8 = undefined;
            var k: usize = n + 1;
            while (k < 1000) : (k += 1) {
                const name = std.fmt.bufPrint(&buffer, "Profile {d}", .{k}) catch break;
                if (!p.nameTaken(name, n)) {
                    _ = p.setString(&d.profiles[n].name, name);
                    break;
                }
            }
            d.profiles[n].command[0] = 0;
            d.profile_count += 1;
            p.profile_list.selected = n;
            p.loadProfile();
            p.commit();
        }
        if (u.button(Id.of("prefs-remove", 0), l.rect(remove), "Remove", .{ .enabled = count > 1 })) {
            std.mem.copyForwards(native.Profile, d.profiles[i .. count - 1], d.profiles[i + 1 .. count]);
            d.profile_count -= 1;
            if (d.default_profile > i or d.default_profile >= d.profile_count) d.default_profile -|= 1;
            p.profile_list.selected = @min(i, count - 2);
            p.loadProfile();
            p.commit();
        }
        if (u.button(Id.of("prefs-default", 0), l.rect(default), "Make Default", .{ .enabled = i != d.default_profile })) {
            d.default_profile = @intCast(i);
            p.commit();
        }
        u.frameBox(l.rect(detail), "Profile");
        const profile = &d.profiles[i];
        const targets = [_][]u8{ &profile.name, &profile.shell, &profile.command, &profile.directory };
        for (fields, 0..) |f, k| {
            u.label(l.rect(rows[k].label), f[0], .{});
            switch (try u.textField(Id.of("prefs-profile", k), f[1], l.rect(boxes[k]), .{ .placeholder = if (f[2].len > 0) f[2] else null })) {
                .edited, .submitted => if (p.setString(targets[k], f[1].text.items)) p.commit(),
                .none => {},
            }
        }
        u.label(l.rect(hint_label), hint, .{ .font = u.theme.small, .wrap = true });
        p.paintNote(l.rect(note_label));
    }

    fn nameTaken(p: *const Prefs, name: []const u8, count: usize) bool {
        for (p.draft.profiles[0..count]) |*profile| {
            if (std.ascii.eqlIgnoreCase(std.mem.sliceTo(&profile.name, 0), name)) return true;
        }
        return false;
    }

    // ---- the window's callbacks ----

    fn paint(ctx: *anyopaque, paint_to: *ui.Paint) ?Rect {
        const p: *Prefs = @ptrCast(@alignCast(ctx));
        p.ui.begin(.none, paint_to.surface());
        p.pass() catch |err| std.log.err("drawing Preferences: {t}", .{err});
        p.ui.end();
        p.ui.changed = false;
        return null;
    }

    fn overlay(ctx: *anyopaque, paint_to: *ui.Paint) ?Rect {
        const p: *Prefs = @ptrCast(@alignCast(ctx));
        return p.ui.overlay(paint_to.surface());
    }

    fn input(ctx: *anyopaque, ev: client.Input) void {
        const p: *Prefs = @ptrCast(@alignCast(ctx));
        const u = &p.ui;
        const e: ui.Event = switch (ev) {
            .motion => |m| blk: {
                u.pointer = .{ .x = m.x, .y = m.y };
                break :blk .motion;
            },
            .leave => blk: {
                u.pointer = .{ .x = -1, .y = -1 };
                break :blk .motion;
            },
            .press => |b| blk: {
                u.pointer = .{ .x = b.x, .y = b.y };
                break :blk .{ .press = .{ .button = b.button, .time = b.time } };
            },
            .release => |b| blk: {
                u.pointer = .{ .x = b.x, .y = b.y };
                break :blk .{ .release = b.button };
            },
            .scroll => |s| .{ .scroll = s.steps },
            .key => |k| blk: {
                // Escape closes the window when no menu is open.
                if (k.sym == c.XKB_KEY_Escape and u.menu == null) return p.disp.closeLater(p.win);
                break :blk .{ .key = .{ .key = .fromKeysym(k.sym, k.utf8), .mods = k.mods } };
            },
            .focus => {
                p.win.redraw();
                return;
            },
        };
        u.begin(e, null);
        p.pass() catch |err| std.log.err("handling input in Preferences: {t}", .{err});
        u.end();
        if (u.changed or e != .motion) p.win.redraw();
        u.changed = false;
    }

    fn close(ctx: *anyopaque) void {
        const p: *Prefs = @ptrCast(@alignCast(ctx));
        const owner = p.owner;
        p.win.destroy();
        for ([_]*ui.TextField{ &p.font, &p.scrollback, &p.columns, &p.rows, &p.limit, &p.name, &p.shell, &p.command, &p.directory }) |f| f.deinit(gpa);
        for ([_][]const []const u8{ p.weights, p.positions, p.schemes, p.themes, p.intense_styles }) |names| gpa.free(names);
        p.ui.deinit();
        gpa.destroy(p);
        owner.closed(owner.ctx);
    }
};
