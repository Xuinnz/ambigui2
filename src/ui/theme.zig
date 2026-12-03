//Visual language shared by every screen: palette, fonts, text, minos and panels.
//Everything is drawn into a fixed 1280x720 virtual canvas that app.zig scales
//to the window, so sizes here are in virtual pixels.
const std = @import("std");
const rl = @import("rl.zig").c;
const ShapeType = @import("../engine/piece.zig").ShapeType;

pub const VW: i32 = 1280;
pub const VH: i32 = 720;

pub const Color = rl.Color;

pub fn rgb(hex: u24) Color {
    return .{ .r = @truncate(hex >> 16), .g = @truncate(hex >> 8), .b = @truncate(hex), .a = 255 };
}

pub fn alpha(c: Color, a: f32) Color {
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = @intFromFloat(std.math.clamp(a, 0, 1) * @as(f32, @floatFromInt(c.a))) };
}

pub fn mix(a: Color, b: Color, t: f32) Color {
    const k = std.math.clamp(t, 0, 1);
    return .{
        .r = @intFromFloat(@as(f32, @floatFromInt(a.r)) * (1 - k) + @as(f32, @floatFromInt(b.r)) * k),
        .g = @intFromFloat(@as(f32, @floatFromInt(a.g)) * (1 - k) + @as(f32, @floatFromInt(b.g)) * k),
        .b = @intFromFloat(@as(f32, @floatFromInt(a.b)) * (1 - k) + @as(f32, @floatFromInt(b.b)) * k),
        .a = @intFromFloat(@as(f32, @floatFromInt(a.a)) * (1 - k) + @as(f32, @floatFromInt(b.a)) * k),
    };
}

// ── Palette ───────────────────────────────────────────────────────────────────
pub const bg_top = rgb(0x080f1c);
pub const bg_bottom = rgb(0x111329);
pub const well = rgb(0x080d17);
pub const grid_line = rgb(0x172234);
pub const panel_fill = rgb(0x111e30);
pub const panel_edge = rgb(0x2b3b51);
pub const ink = rgb(0xf2f3ff);
pub const ink_dim = rgb(0xa9adc9);
pub const ink_muted = rgb(0x8b9bb4);
pub const player_accent = rgb(0x60e5d2);
pub const ai_accent = rgb(0xc397ff);
pub const gold = rgb(0xffd23f);
pub const danger = rgb(0xff3b5c);
pub const garbage = rgb(0x6d7086);

/// Shared presentation preference; never affects game timing or input.
pub var reduced_motion = false;

pub fn easeOut(t: f32) f32 {
    const k = 1 - std.math.clamp(t, 0, 1);
    return 1 - k * k * k;
}

pub fn approach(value: f32, target: f32, speed: f32, dt: f32) f32 {
    if (reduced_motion) return target;
    return value + (target - value) * (1 - @exp(-speed * dt));
}

pub fn shapeColor(shape: ShapeType) Color {
    return switch (shape) {
        .I => rgb(0x3fd7ff),
        .O => rgb(0xffd23f),
        .T => rgb(0xb45bff),
        .S => rgb(0x5be37d),
        .Z => rgb(0xff4a6b),
        .J => rgb(0x4a7dff),
        .L => rgb(0xff9a3c),
    };
}

/// Cell codes used by the UI's color grid: 0 empty, 1..7 shapes, 8 garbage.
pub const CELL_GARBAGE: u8 = 8;

pub fn cellCode(shape: ShapeType) u8 {
    return @as(u8, @intFromEnum(shape)) + 1;
}

pub fn cellColor(code: u8) Color {
    if (code >= 1 and code <= 7) return shapeColor(@enumFromInt(code - 1));
    return garbage;
}

// ── Fonts ─────────────────────────────────────────────────────────────────────
// Rajdhani (SIL Open Font License, see fonts/OFL.txt), subset to Latin and
// embedded so neither platform needs font files at runtime.
const medium_ttf = @embedFile("fonts/Rajdhani-Medium.ttf");
const bold_ttf = @embedFile("fonts/Rajdhani-Bold.ttf");

pub const Weight = enum { medium, bold };

// Each weight is rasterized at a few sizes; text picks the closest larger one
// and scales down with bilinear filtering, which stays crisp.
const ATLAS_SIZES = [_]i32{ 24, 48, 96 };
var fonts: [2][ATLAS_SIZES.len]rl.Font = undefined;
var fonts_loaded = false;

pub fn loadFonts() void {
    for ([_]Weight{ .medium, .bold }) |weight| {
        const data = if (weight == .medium) medium_ttf else bold_ttf;
        for (ATLAS_SIZES, 0..) |size, i| {
            const font = rl.LoadFontFromMemory(".ttf", data.ptr, @intCast(data.len), size, null, 0);
            rl.SetTextureFilter(font.texture, rl.TEXTURE_FILTER_BILINEAR);
            fonts[@intFromEnum(weight)][i] = font;
        }
    }
    fonts_loaded = true;
}

fn fontFor(size: f32, weight: Weight) rl.Font {
    if (!fonts_loaded) return rl.GetFontDefault();
    for (ATLAS_SIZES, 0..) |atlas, i| {
        if (size <= @as(f32, @floatFromInt(atlas))) return fonts[@intFromEnum(weight)][i];
    }
    return fonts[@intFromEnum(weight)][ATLAS_SIZES.len - 1];
}

pub const TextStyle = struct {
    size: f32 = 20,
    weight: Weight = .medium,
    color: Color = ink,
    /// Extra pixels between letters; labels use it for a spaced-caps look.
    spacing: f32 = 0,
    align_x: enum { left, center, right } = .left,
};

pub fn measure(str: [:0]const u8, style: TextStyle) f32 {
    return rl.MeasureTextEx(fontFor(style.size, style.weight), str.ptr, style.size, style.spacing).x;
}

pub fn text(str: [:0]const u8, x: f32, y: f32, style: TextStyle) void {
    const w = measure(str, style);
    const left = switch (style.align_x) {
        .left => x,
        .center => x - w / 2,
        .right => x - w,
    };
    rl.DrawTextEx(fontFor(style.size, style.weight), str.ptr, .{ .x = @round(left), .y = @round(y) }, style.size, style.spacing, style.color);
}

/// Formats into a small stack buffer and draws, for numbers and stats.
pub fn textf(x: f32, y: f32, style: TextStyle, comptime fmt: []const u8, args: anytype) void {
    var buf: [96]u8 = undefined;
    const str = std.fmt.bufPrintZ(&buf, fmt, args) catch return;
    text(str, x, y, style);
}

/// Small spaced-caps heading used above panels and stats ("HOLD", "NEXT").
pub fn label(str: [:0]const u8, x: f32, y: f32, color: Color) void {
    text(str, x, y, .{ .size = 15, .weight = .bold, .color = color, .spacing = 2.5 });
}

// ── Shapes ────────────────────────────────────────────────────────────────────
pub fn rect(x: f32, y: f32, w: f32, h: f32) rl.Rectangle {
    return .{ .x = x, .y = y, .width = w, .height = h };
}

pub fn fillRect(r: rl.Rectangle, c: Color) void {
    rl.DrawRectangleRec(r, c);
}

/// Inset tiles with a fine rim and a quiet highlight, readable at small sizes.
pub fn mino(x: f32, y: f32, s: f32, c: Color, opacity: f32) void {
    if (opacity <= 0.01) return;
    const inset = @max(0.8, s * 0.045);
    const r = rect(x + inset, y + inset, s - inset * 2, s - inset * 2);
    rl.DrawRectangleRec(r, alpha(mix(c, well, 0.22), opacity));
    rl.DrawRectangleRec(rect(r.x + 2, r.y + 2, r.width - 4, r.height * 0.45), alpha(c, 0.65 * opacity));
    rl.DrawRectangleLinesEx(r, 1, alpha(mix(c, ink, 0.25), 0.8 * opacity));
    rl.DrawRectangleRec(rect(r.x + 1, r.y + 1, r.width - 2, @max(1, s * 0.06)), alpha(ink, 0.35 * opacity));
}

/// Outline-only mino, for ghost pieces.
pub fn ghostMino(x: f32, y: f32, s: f32, c: Color, opacity: f32) void {
    rl.DrawRectangleRec(rect(x + 1, y + 1, s - 2, s - 2), alpha(c, 0.10 * opacity));
    rl.DrawRectangleLinesEx(rect(x + 1, y + 1, s - 2, s - 2), 2, alpha(c, 0.75 * opacity));
}

/// A rounded translucent panel with a hairline edge.
pub fn panel(r: rl.Rectangle, accent: ?Color) void {
    rl.DrawRectangleRounded(rect(r.x, r.y + 4, r.width, r.height), 0.10, 8, alpha(well, 0.5));
    rl.DrawRectangleRounded(r, 0.10, 8, alpha(panel_fill, 0.94));
    rl.DrawRectangleRoundedLinesEx(r, 0.10, 8, 1, alpha(accent orelse panel_edge, if (accent != null) 0.5 else 1.0));
    rl.DrawRectangleRec(rect(r.x + 10, r.y + 1, r.width - 20, 1), alpha(ink, 0.04));
}

/// A border with a soft outer glow, used for the playfield frame.
pub fn glowFrame(r: rl.Rectangle, c: Color, intensity: f32) void {
    var i: f32 = 4;
    while (i >= 1) : (i -= 1) {
        const grow = i * 3;
        rl.DrawRectangleLinesEx(rect(r.x - grow, r.y - grow, r.width + 2 * grow, r.height + 2 * grow), 3, alpha(c, 0.07 * intensity * (5 - i)));
    }
    rl.DrawRectangleLinesEx(rect(r.x - 2, r.y - 2, r.width + 4, r.height + 4), 2, alpha(c, 0.9));
}
