//Menus, the animated background and full-screen overlays.
const std = @import("std");
const rl = @import("rl.zig").c;
const theme = @import("theme.zig");
const board_view = @import("board_view.zig");
const piece_mod = @import("../engine/piece.zig");
const Piece = piece_mod.Piece;
const ShapeType = piece_mod.ShapeType;

/// Menu input for one frame, in virtual (1280x720) coordinates.
pub const UiInput = struct {
    mouse: rl.Vector2,
    clicked: bool,
    up: bool,
    down: bool,
    confirm: bool,
    back: bool,

    /// Same mouse position, but no presses: for the frame a screen opens, so
    /// the key that opened it is not read again by the new screen.
    pub fn idle(self: UiInput) UiInput {
        return .{ .mouse = self.mouse, .clicked = false, .up = false, .down = false, .confirm = false, .back = false };
    }
};

// ── Background ────────────────────────────────────────────────────────────────

/// Deep gradient with slowly rising pairs of overlapping pieces: the
/// superposition motif, kept faint so it never competes with the game.
pub fn drawBackground(time: f32, intensity: f32) void {
    rl.DrawRectangleGradientV(0, 0, theme.VW, theme.VH, theme.bg_top, theme.bg_bottom);

    const shapes = [_]ShapeType{ .T, .I, .S, .L, .O, .Z, .J };
    var rng = std.Random.Xoshiro256.init(0xBAC6);
    const random = rng.random();
    for (0..16) |i| {
        const a = shapes[i % shapes.len];
        const b = shapes[(i * 3 + 2) % shapes.len];
        const speed = 8 + random.float(f32) * 14;
        const x = random.float(f32) * @as(f32, theme.VW);
        const span = @as(f32, theme.VH) + 200;
        const y = @mod(random.float(f32) * span - time * speed, span) - 100;
        const cell = 14 + random.float(f32) * 16;
        const sway = @sin(time * 0.4 + @as(f32, @floatFromInt(i))) * 10;
        var pa = Piece.init(a);
        var pb = Piece.init(b);
        for (0..i % 4) |_| pa.rotateCW();
        for (0..(i + 1) % 4) |_| pb.rotateCW();
        const op = (0.05 + random.float(f32) * 0.05) * intensity;
        board_view.drawMini(&pa, x + sway, y, cell, op);
        board_view.drawMini(&pb, x + sway + cell * 0.6, y + cell * 0.6, cell, op * 0.7);
    }

    // Vignette towards the edges.
    rl.DrawRectangleGradientV(0, theme.VH - 160, theme.VW, 160, theme.alpha(theme.rgb(0x000000), 0), theme.alpha(theme.rgb(0x000000), 0.45));
    rl.DrawRectangleGradientV(0, 0, theme.VW, 120, theme.alpha(theme.rgb(0x000000), 0.35), theme.alpha(theme.rgb(0x000000), 0));
}

// ── Card menus ────────────────────────────────────────────────────────────────

pub const Item = struct {
    title: [:0]const u8,
    detail: [:0]const u8 = "",
    accent: theme.Color = theme.player_accent,
};

pub const Menu = struct {
    selected: usize = 0,
    /// Per-item hover animation, 0..1.
    hover: [8]f32 = [_]f32{0} ** 8,

    /// Draws `items` as stacked cards and returns the index chosen this frame.
    pub fn run(self: *Menu, items: []const Item, x: f32, y: f32, w: f32, h: f32, ui: UiInput, dt: f32) ?usize {
        if (ui.up) self.selected = (self.selected + items.len - 1) % items.len;
        if (ui.down) self.selected = (self.selected + 1) % items.len;

        var chosen: ?usize = null;
        for (items, 0..) |item, i| {
            const r = theme.rect(x, y + @as(f32, @floatFromInt(i)) * (h + 12), w, h);
            if (rl.CheckCollisionPointRec(ui.mouse, r)) {
                self.selected = i;
                if (ui.clicked) chosen = i;
            }
            const target: f32 = if (self.selected == i) 1 else 0;
            self.hover[i] += (target - self.hover[i]) * @min(1, dt * 14);
            drawCard(item, r, self.hover[i]);
        }
        if (ui.confirm) chosen = self.selected;
        return chosen;
    }
};

fn drawCard(item: Item, r: rl.Rectangle, hover: f32) void {
    const shifted = theme.rect(r.x + hover * 14, r.y, r.width, r.height);
    rl.DrawRectangleRounded(shifted, 0.12, 8, theme.alpha(theme.mix(theme.panel_fill, item.accent, 0.10 + 0.12 * hover), 0.92));
    rl.DrawRectangleRoundedLinesEx(shifted, 0.12, 8, 1.5, theme.alpha(theme.mix(theme.panel_edge, item.accent, hover), 0.9));
    rl.DrawRectangleRec(theme.rect(shifted.x, shifted.y + 10, 5 + hover * 3, shifted.height - 20), item.accent);

    const has_detail = item.detail.len > 0;
    const title_y = if (has_detail) shifted.y + shifted.height / 2 - 30 else shifted.y + shifted.height / 2 - 18;
    theme.text(item.title, shifted.x + 28, title_y, .{ .size = 36, .weight = .bold, .color = theme.ink, .spacing = 3 });
    if (has_detail) {
        theme.text(item.detail, shifted.x + 30, shifted.y + shifted.height / 2 + 6, .{ .size = 19, .color = theme.mix(theme.ink_dim, theme.ink, hover) });
    }
    theme.text(">", shifted.x + shifted.width - 34, shifted.y + shifted.height / 2 - 18, .{ .size = 34, .weight = .bold, .color = theme.alpha(item.accent, 0.3 + 0.7 * hover) });
}

fn hint(str: [:0]const u8) void {
    theme.text(str, @as(f32, theme.VW) / 2, theme.VH - 40, .{ .size = 16, .weight = .bold, .color = theme.ink_muted, .spacing = 2, .align_x = .center });
}

// ── Screens ───────────────────────────────────────────────────────────────────

pub const MainChoice = enum { solo, versus, how_to_play, quit };

pub fn mainMenu(menu: *Menu, ui: UiInput, dt: f32, time: f32, allow_quit: bool) ?MainChoice {
    drawTitle(120, 96, time);

    const all = [_]Item{
        .{ .title = "SOLO", .detail = "Clear lines at your own pace", .accent = theme.player_accent },
        .{ .title = "VERSUS AI", .detail = "Race an expectimax AI on the same pieces", .accent = theme.ai_accent },
        .{ .title = "HOW TO PLAY", .detail = "Superposition, controls and the AI", .accent = theme.gold },
        .{ .title = "QUIT", .accent = theme.ink_muted },
    };
    const items = if (allow_quit) all[0..] else all[0..3];
    const choice = menu.run(items, 120, 300, 540, if (allow_quit) 84 else 96, ui, dt) orelse return null;
    return @enumFromInt(choice);
}

fn drawTitle(x: f32, y: f32, time: f32) void {
    // Two offset copies of the title in the player and AI colors, drifting
    // apart and together: the title itself in superposition.
    const drift = 3 + 2 * @sin(time * 1.3);
    const style = theme.TextStyle{ .size = 96, .weight = .bold, .spacing = 10 };
    var a = style;
    a.color = theme.alpha(theme.player_accent, 0.55);
    theme.text("AMBIGUI2", x - drift, y - drift * 0.5, a);
    var b = style;
    b.color = theme.alpha(theme.ai_accent, 0.55);
    theme.text("AMBIGUI2", x + drift, y + drift * 0.5, b);
    var c = style;
    c.color = theme.ink;
    theme.text("AMBIGUI2", x, y, c);
    theme.text("QUANTUM TETRIS  /  EXPECTIMAX AI", x + 6, y + 104, .{ .size = 20, .weight = .bold, .color = theme.ink_dim, .spacing = 5 });
}

pub const Difficulty = @import("../ai/agent.zig").Difficulty;

pub const DifficultyChoice = union(enum) { pick: Difficulty, back };

pub fn difficultyMenu(menu: *Menu, ui: UiInput, dt: f32) ?DifficultyChoice {
    theme.text("VERSUS AI", 120, 80, .{ .size = 64, .weight = .bold, .spacing = 6 });
    theme.text("Same seed, same pieces. Highest score when both have topped out wins.", 124, 152, .{ .size = 20, .color = theme.ink_dim });

    const items = [_]Item{
        .{ .title = "EASY", .detail = "No board sense, grabs any line clear. One move per second.", .accent = theme.rgb(0x5be37d) },
        .{ .title = "MEDIUM", .detail = "Trained evaluation, looks at the current piece only. Two moves per second.", .accent = theme.gold },
        .{ .title = "HARD", .detail = "Expectimax over current, next and hold. As fast as it can think.", .accent = theme.danger },
    };
    if (ui.back) return .back;
    const choice = menu.run(&items, 120, 220, 760, 96, ui, dt) orelse {
        hint("ENTER  SELECT     ESC  BACK");
        return null;
    };
    return .{ .pick = @enumFromInt(choice) };
}

pub fn howToPlay(ui: UiInput, time: f32) bool {
    theme.text("HOW TO PLAY", 120, 64, .{ .size = 64, .weight = .bold, .spacing = 6 });

    // Superposition explainer with a live example piece.
    const left = theme.rect(120, 160, 500, 470);
    theme.panel(left, null);
    theme.label("SUPERPOSITION", left.x + 24, left.y + 20, theme.player_accent);
    const lines = [_][:0]const u8{
        "Every piece is two shapes at once.",
        "Both fall side by side; the odds of each",
        "are shown in the COLLAPSE panel and on",
        "the outlines where each would land.",
        "",
        "When the piece lands it collapses into",
        "one shape. Place it so that both",
        "outcomes are safe.",
        "",
        "An I piece may hang over a wall, but",
        "locking it there adds a garbage line.",
    };
    for (lines, 0..) |line, i| {
        theme.text(line, left.x + 24, left.y + 52 + @as(f32, @floatFromInt(i)) * 25, .{ .size = 20, .color = theme.ink_dim });
    }
    const pulse = 0.5 + 0.5 * @sin(time * 2);
    var a = Piece.init(.T);
    const b = Piece.init(.L);
    a.rotateCW();
    a.rotateCW();
    board_view.drawMini(&a, left.x + 170, left.y + 400, 26, 0.45 + 0.5 * pulse);
    board_view.drawMini(&b, left.x + 330, left.y + 400, 26, 0.95 - 0.5 * pulse);
    theme.text("70%", left.x + 170, left.y + 430, .{ .size = 22, .weight = .bold, .align_x = .center });
    theme.text("30%", left.x + 330, left.y + 430, .{ .size = 22, .weight = .bold, .align_x = .center });

    // Controls.
    const right = theme.rect(650, 160, 510, 470);
    theme.panel(right, null);
    theme.label("CONTROLS", right.x + 24, right.y + 20, theme.gold);
    const controls = [_][2][:0]const u8{
        .{ "LEFT / RIGHT", "Move (hold to repeat)" },
        .{ "DOWN", "Soft drop" },
        .{ "SPACE", "Hard drop" },
        .{ "UP  or  X", "Rotate clockwise" },
        .{ "Z  or  CTRL", "Rotate counter-clockwise" },
        .{ "C  or  SHIFT", "Hold" },
        .{ "ESC", "Pause" },
    };
    for (controls, 0..) |c, i| {
        const y = right.y + 56 + @as(f32, @floatFromInt(i)) * 38;
        keycap(c[0], right.x + 24, y);
        theme.text(c[1], right.x + 220, y + 4, .{ .size = 20, .color = theme.ink_dim });
    }
    theme.label("THE AI", right.x + 24, right.y + 336, theme.ai_accent);
    theme.text("Searches every placement and both collapses,", right.x + 24, right.y + 364, .{ .size = 19, .color = theme.ink_dim });
    theme.text("weighting each outcome by its odds. It only", right.x + 24, right.y + 388, .{ .size = 19, .color = theme.ink_dim });
    theme.text("sees what you see: current, next and hold.", right.x + 24, right.y + 412, .{ .size = 19, .color = theme.ink_dim });

    hint("ESC / ENTER  BACK");
    return ui.back or ui.confirm or ui.clicked;
}

fn keycap(str: [:0]const u8, x: f32, y: f32) void {
    const w = theme.measure(str, .{ .size = 16, .weight = .bold, .spacing = 1.5 }) + 20;
    const r = theme.rect(x, y, w, 30);
    rl.DrawRectangleRounded(r, 0.25, 6, theme.alpha(theme.panel_edge, 0.7));
    rl.DrawRectangleRounded(theme.rect(x, y, w, 27), 0.25, 6, theme.mix(theme.panel_fill, theme.panel_edge, 0.6));
    theme.text(str, x + 10, y + 5, .{ .size = 16, .weight = .bold, .spacing = 1.5 });
}

// ── Overlays ──────────────────────────────────────────────────────────────────

pub fn dim(amount: f32) void {
    rl.DrawRectangle(0, 0, theme.VW, theme.VH, theme.alpha(theme.rgb(0x05060c), amount));
}

/// 3, 2, 1, GO over the boards. `t` counts up from 0 in seconds.
pub fn countdown(t: f32) void {
    const step: f32 = 0.7;
    const index: usize = @intFromFloat(@min(3, @floor(t / step)));
    const local = (t - @as(f32, @floatFromInt(index)) * step) / step;
    const labels = [_][:0]const u8{ "3", "2", "1", "GO" };
    const scale = 1.4 - 0.4 * @min(1, local * 3);
    const fade = if (index == 3) 1 - local else 1;
    dim(0.35 * (if (index == 3) 1 - local else 1));
    theme.text(labels[index], @as(f32, theme.VW) / 2, @as(f32, theme.VH) / 2 - 70 * scale, .{
        .size = 140 * scale,
        .weight = .bold,
        .color = theme.alpha(if (index == 3) theme.gold else theme.ink, fade),
        .align_x = .center,
    });
}

pub const COUNTDOWN_SECONDS: f32 = 2.8;

pub const PauseChoice = enum { resume_game, restart, menu };

pub fn pauseMenu(menu: *Menu, ui: UiInput, dt: f32) ?PauseChoice {
    dim(0.72);
    theme.text("PAUSED", @as(f32, theme.VW) / 2, 150, .{ .size = 72, .weight = .bold, .spacing = 8, .align_x = .center });
    if (ui.back) return .resume_game;
    const items = [_]Item{
        .{ .title = "RESUME", .accent = theme.player_accent },
        .{ .title = "RESTART", .accent = theme.gold },
        .{ .title = "QUIT TO MENU", .accent = theme.ai_accent },
    };
    const choice = menu.run(&items, @as(f32, theme.VW) / 2 - 220, 270, 440, 72, ui, dt) orelse return null;
    return @enumFromInt(choice);
}

pub const ResultChoice = enum { again, menu };

pub const ResultStats = struct {
    score: u32,
    lines: u32,
    level: u32,
    pieces: u32,
    elapsed_ms: i64,
};

pub fn results(menu: *Menu, ui: UiInput, dt: f32, title: [:0]const u8, title_color: theme.Color, sides: []const struct { name: [:0]const u8, accent: theme.Color, stats: ResultStats }) ?ResultChoice {
    dim(0.75);
    const cx = @as(f32, theme.VW) / 2;
    theme.text(title, cx, 80, .{ .size = 80, .weight = .bold, .spacing = 8, .color = title_color, .align_x = .center });

    const card_w: f32 = 330;
    const total = card_w * @as(f32, @floatFromInt(sides.len)) + 30 * @as(f32, @floatFromInt(sides.len - 1));
    for (sides, 0..) |side, i| {
        const r = theme.rect(cx - total / 2 + @as(f32, @floatFromInt(i)) * (card_w + 30), 200, card_w, 290);
        theme.panel(r, side.accent);
        theme.label(side.name, r.x + 24, r.y + 18, side.accent);
        statsTable(r.x + 24, r.y + 50, r.width - 48, side.stats);
    }

    if (ui.back) return .menu;
    const items = [_]Item{
        .{ .title = "PLAY AGAIN", .accent = theme.player_accent },
        .{ .title = "MENU", .accent = theme.ink_muted },
    };
    const choice = menu.run(&items, cx - 200, 520, 400, 64, ui, dt) orelse return null;
    return @enumFromInt(choice);
}

fn statsTable(x: f32, y: f32, w: f32, s: ResultStats) void {
    var buf: [32]u8 = undefined;
    const pps = @import("stats.zig").piecesPerSecond(s.pieces, s.elapsed_ms);
    const rows = [_]struct { name: [:0]const u8, value: [:0]const u8 }{
        .{ .name = "SCORE", .value = std.fmt.bufPrintZ(buf[0..16], "{d}", .{s.score}) catch "" },
    };
    theme.text(rows[0].name, x, y + 6, .{ .size = 16, .weight = .bold, .color = theme.ink_muted, .spacing = 2 });
    theme.text(rows[0].value, x + w, y - 4, .{ .size = 44, .weight = .bold, .align_x = .right });

    var time_buf: [24]u8 = undefined;
    var line_buf: [16]u8 = undefined;
    var level_buf: [16]u8 = undefined;
    var pieces_buf: [24]u8 = undefined;
    const small = [_]struct { name: [:0]const u8, value: [:0]const u8 }{
        .{ .name = "LINES", .value = std.fmt.bufPrintZ(&line_buf, "{d}", .{s.lines}) catch "" },
        .{ .name = "LEVEL", .value = std.fmt.bufPrintZ(&level_buf, "{d}", .{s.level}) catch "" },
        .{ .name = "TIME", .value = @import("stats.zig").formatTime(&time_buf, s.elapsed_ms) },
        .{ .name = "PIECES", .value = std.fmt.bufPrintZ(&pieces_buf, "{d}  ({d:.2}/s)", .{ s.pieces, pps }) catch "" },
    };
    for (small, 0..) |row, i| {
        const ry = y + 70 + @as(f32, @floatFromInt(i)) * 40;
        rl.DrawRectangleRec(theme.rect(x, ry - 8, w, 1), theme.alpha(theme.panel_edge, 0.8));
        theme.text(row.name, x, ry + 4, .{ .size = 16, .weight = .bold, .color = theme.ink_muted, .spacing = 2 });
        theme.text(row.value, x + w, ry, .{ .size = 24, .weight = .bold, .align_x = .right });
    }
}
