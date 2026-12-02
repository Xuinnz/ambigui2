//One player's side of the screen: playfield, hold, next, collapse odds and stats.
const std = @import("std");
const rl = @import("rl.zig").c;
const theme = @import("theme.zig");
const stats = @import("stats.zig");
const fx_mod = @import("fx.zig");
const game_mod = @import("../engine/game.zig");
const physics = @import("../engine/physics.zig");
const Board = @import("../engine/board.zig").Board;
const piece_mod = @import("../engine/piece.zig");

const GameState = game_mod.GameState;
const Piece = piece_mod.Piece;
const QuantumPiece = piece_mod.QuantumPiece;
const CELL = fx_mod.CELL;

pub const BOARD_W: f32 = CELL * Board.WIDTH;
pub const BOARD_H: f32 = CELL * Board.HEIGHT;
pub const COLUMN_W: f32 = 136;
pub const GAP: f32 = 12;
/// Width of a whole side: left column, playfield, right column.
pub const SIDE_W: f32 = COLUMN_W + GAP + BOARD_W + GAP + COLUMN_W;
pub const BOARD_Y: f32 = 84;

pub const Side = struct {
    /// Left edge of the side.
    x: f32,
    name: [:0]const u8,
    tag: [:0]const u8,
    accent: theme.Color,
    elapsed_ms: i64,
    /// "TOPPED OUT" overlay text when the game is over.
    over_text: [:0]const u8 = "TOPPED OUT",

    fn boardX(self: Side) f32 {
        return self.x + COLUMN_W + GAP;
    }
    fn rightX(self: Side) f32 {
        return self.boardX() + BOARD_W + GAP;
    }
};

pub fn draw(side: Side, state: *const GameState, fx: *const fx_mod.BoardFx, time: f32) void {
    const off = fx.offset();
    const bx = side.boardX() + off.x;
    const by = BOARD_Y + off.y;

    drawHeader(side);
    drawHold(side, state);
    drawCollapse(side, state);
    drawStats(side, state);
    drawNext(side, state);
    drawLevel(side, state);

    // Playfield
    const pulse: f32 = if (theme.reduced_motion) 1 else 0.7 + 0.3 * @sin(time * 4);
    const accent = theme.mix(side.accent, theme.danger, fx.danger * pulse);
    theme.glowFrame(theme.rect(bx, by, BOARD_W, BOARD_H), accent, 0.45 + fx.danger * 0.5);
    rl.DrawRectangleRec(theme.rect(bx, by, BOARD_W, BOARD_H), theme.alpha(theme.well, 0.94));
    drawGrid(bx, by);
    rl.DrawRectangleGradientV(@intFromFloat(bx), @intFromFloat(by), @intFromFloat(BOARD_W), 110, theme.alpha(side.accent, 0.045), theme.alpha(side.accent, 0));
    if (fx.danger > 0.01) {
        rl.DrawRectangleGradientV(@intFromFloat(bx), @intFromFloat(by), @intFromFloat(BOARD_W), @intFromFloat(BOARD_H / 2), theme.alpha(theme.danger, 0.12 * fx.danger), theme.alpha(theme.danger, 0));
    }

    drawStack(bx, by, state, fx);
    fx.drawTrails(bx, by);
    fx.drawClearFlash(bx, by);
    if (!state.game_over) {
        drawGhosts(bx, by, state);
        drawActive(bx, by, state, time);
    }
    fx.drawLockFlash(bx, by);
    fx.drawParticles(bx, by);
    fx.drawPopup(side.boardX() - GAP - 4, BOARD_Y + 262);

    if (state.game_over) {
        rl.DrawRectangleRec(theme.rect(bx, by, BOARD_W, BOARD_H), theme.alpha(theme.rgb(0x000000), 0.6));
        theme.text(side.over_text, bx + BOARD_W / 2, by + BOARD_H / 2 - 24, .{ .size = 40, .weight = .bold, .color = theme.danger, .spacing = 3, .align_x = .center });
    }
}

fn drawHeader(side: Side) void {
    const bx = side.boardX();
    rl.DrawRectangleRec(theme.rect(bx, BOARD_Y - 34, 4, 22), side.accent);
    theme.text(side.name, bx + 14, BOARD_Y - 40, .{ .size = 30, .weight = .bold, .color = theme.ink, .spacing = 2 });
    const name_w = theme.measure(side.name, .{ .size = 30, .weight = .bold, .spacing = 2 });
    theme.text(side.tag, bx + 26 + name_w, BOARD_Y - 30, .{ .size = 17, .weight = .bold, .color = side.accent, .spacing = 2 });
}

fn drawGrid(bx: f32, by: f32) void {
    for (1..Board.WIDTH) |x| {
        const gx = bx + @as(f32, @floatFromInt(x)) * CELL;
        rl.DrawLineEx(.{ .x = gx, .y = by }, .{ .x = gx, .y = by + BOARD_H }, 1, theme.alpha(theme.grid_line, 0.7));
    }
    for (1..Board.HEIGHT) |y| {
        const gy = by + @as(f32, @floatFromInt(y)) * CELL;
        rl.DrawLineEx(.{ .x = bx, .y = gy }, .{ .x = bx + BOARD_W, .y = gy }, 1, theme.alpha(theme.grid_line, 0.7));
    }
}

fn drawStack(bx: f32, by: f32, state: *const GameState, fx: *const fx_mod.BoardFx) void {
    const dim: f32 = if (state.game_over) 0.55 else 1;
    for (0..Board.HEIGHT) |y| {
        const row = state.board.grid[y];
        if (row == 0) continue;
        for (0..Board.WIDTH) |x| {
            if ((row >> @intCast(x)) & 1 == 0) continue;
            theme.mino(bx + @as(f32, @floatFromInt(x)) * CELL, by + @as(f32, @floatFromInt(y)) * CELL, CELL, theme.cellColor(fx.cells[y][x]), dim);
        }
    }
}

/// Calls visit(x, y) for every on-board block of the piece.
fn forEachBlock(piece: *const Piece, ctx: anytype, comptime visit: fn (@TypeOf(ctx), i32, i32) void) void {
    for (0..Piece.BOUND_SIZE) |row| {
        const y = @as(i32, piece.y) + @as(i32, @intCast(row));
        if (y < 0 or y >= Board.HEIGHT) continue;
        var bits = physics.projectRow(physics.pieceRow(piece, row), piece.x).on_board;
        while (bits != 0) : (bits &= bits - 1) visit(ctx, @ctz(bits), y);
    }
}

const BlockDraw = struct { bx: f32, by: f32, color: theme.Color, opacity: f32, ghost: bool };

fn drawPiece(bx: f32, by: f32, piece: *const Piece, color: theme.Color, opacity: f32, ghost: bool) void {
    forEachBlock(piece, BlockDraw{ .bx = bx, .by = by, .color = color, .opacity = opacity, .ghost = ghost }, struct {
        fn visit(d: BlockDraw, x: i32, y: i32) void {
            const px = d.bx + @as(f32, @floatFromInt(x)) * CELL;
            const py = d.by + @as(f32, @floatFromInt(y)) * CELL;
            if (d.ghost) theme.ghostMino(px, py, CELL, d.color, d.opacity) else theme.mino(px, py, CELL, d.color, d.opacity);
        }
    }.visit);
}

fn topLeftBlock(piece: *const Piece) ?[2]i32 {
    const Best = struct { v: ?[2]i32 = null };
    var best = Best{};
    forEachBlock(piece, &best, struct {
        fn visit(b: *Best, x: i32, y: i32) void {
            if (b.v) |v| {
                if (y > v[1] or (y == v[1] and x >= v[0])) return;
            }
            b.v = .{ x, y };
        }
    }.visit);
    return best.v;
}

/// Where each possible state lands, outlined and labelled with its odds.
fn drawGhosts(bx: f32, by: f32, state: *const GameState) void {
    const qp = &state.current_piece;
    const ghosts = [2]struct { piece: Piece, prob: f32 }{
        .{ .piece = state.projectGhostPiece(&qp.state_a), .prob = qp.prob_a },
        .{ .piece = state.projectGhostPiece(&qp.state_b), .prob = 1 - qp.prob_a },
    };
    for (ghosts) |g| drawPiece(bx, by, &g.piece, theme.shapeColor(g.piece.shape_type), 0.5 + 0.5 * g.prob, true);
    for (ghosts) |g| {
        const at = topLeftBlock(&g.piece) orelse continue;
        const px = bx + @as(f32, @floatFromInt(at[0])) * CELL + 4;
        const py = by + @as(f32, @floatFromInt(at[1])) * CELL + 3;
        theme.textf(px, py, .{ .size = 15, .weight = .bold, .color = theme.ink }, "{d}%", .{@as(u32, @intFromFloat(@round(g.prob * 100)))});
    }
}

/// Both superposed states, each as solid as it is likely, gently shimmering.
fn drawActive(bx: f32, by: f32, state: *const GameState, time: f32) void {
    const qp = &state.current_piece;
    const shimmer: f32 = if (theme.reduced_motion) 0 else 0.06 * @sin(time * 3);
    const pa = qp.prob_a;
    if (!qp.locked_a) drawPiece(bx, by, &qp.state_a, theme.shapeColor(qp.state_a.shape_type), std.math.clamp(0.45 + 0.55 * pa + shimmer, 0.3, 1), false);
    if (!qp.locked_b) drawPiece(bx, by, &qp.state_b, theme.shapeColor(qp.state_b.shape_type), std.math.clamp(0.45 + 0.55 * (1 - pa) - shimmer, 0.3, 1), false);
}

/// A piece drawn small and centered on (cx, cy).
pub fn drawMini(piece: *const Piece, cx: f32, cy: f32, cell: f32, opacity: f32) void {
    var min_c: i32 = 4;
    var max_c: i32 = -1;
    var min_r: i32 = 4;
    var max_r: i32 = -1;
    for (0..Piece.BOUND_SIZE) |r| {
        const bits = physics.pieceRow(piece, r);
        if (bits == 0) continue;
        min_r = @min(min_r, @as(i32, @intCast(r)));
        max_r = @max(max_r, @as(i32, @intCast(r)));
        min_c = @min(min_c, @as(i32, @ctz(bits)));
        max_c = @max(max_c, @as(i32, 15 - @clz(bits)));
    }
    if (max_r < 0) return;
    const w = @as(f32, @floatFromInt(max_c - min_c + 1)) * cell;
    const h = @as(f32, @floatFromInt(max_r - min_r + 1)) * cell;
    const ox = cx - w / 2 - @as(f32, @floatFromInt(min_c)) * cell;
    const oy = cy - h / 2 - @as(f32, @floatFromInt(min_r)) * cell;
    const color = theme.shapeColor(piece.shape_type);
    for (0..Piece.BOUND_SIZE) |r| {
        const bits = physics.pieceRow(piece, r);
        for (0..Piece.BOUND_SIZE) |c| {
            if ((bits >> @intCast(c)) & 1 == 0) continue;
            theme.mino(ox + @as(f32, @floatFromInt(c)) * cell, oy + @as(f32, @floatFromInt(r)) * cell, cell, color, opacity);
        }
    }
}

/// Both states of a quantum piece side by side, A left and B right, with a small "/" between.
fn drawQuantumMini(qp: *const QuantumPiece, x: f32, y: f32, w: f32, h: f32, opacity: f32) void {
    const cell: f32 = 13;
    drawMini(&qp.state_a, x + w * 0.27, y + h / 2, cell, opacity);
    drawMini(&qp.state_b, x + w * 0.73, y + h / 2, cell, opacity);
    theme.text("/", x + w / 2, y + h / 2 - 12, .{ .size = 22, .weight = .bold, .color = theme.ink_muted, .align_x = .center });
}

fn drawHold(side: Side, state: *const GameState) void {
    const r = theme.rect(side.x, BOARD_Y, COLUMN_W, 96);
    theme.panel(r, null);
    theme.label("HOLD", r.x + 12, r.y + 8, theme.ink_muted);
    if (state.held_piece) |*held| {
        drawQuantumMini(held, r.x, r.y + 22, r.width, r.height - 22, if (state.hold_used) 0.35 else 1);
    } else {
        theme.text("C / SHIFT", r.x + r.width / 2, r.y + 43, .{ .size = 19, .weight = .bold, .color = theme.ink_dim, .align_x = .center });
        theme.text("Store a piece", r.x + r.width / 2, r.y + 66, .{ .size = 15, .color = theme.ink_muted, .align_x = .center });
    }
}

fn drawCollapse(side: Side, state: *const GameState) void {
    const r = theme.rect(side.x, BOARD_Y + 108, COLUMN_W, 132);
    theme.panel(r, null);
    theme.label("COLLAPSE", r.x + 12, r.y + 8, theme.ink_muted);
    const qp = &state.current_piece;
    const pa = qp.prob_a;
    const rows = [2]struct { piece: *const Piece, prob: f32 }{
        .{ .piece = &qp.state_a, .prob = pa },
        .{ .piece = &qp.state_b, .prob = 1 - pa },
    };
    for (rows, 0..) |row, i| {
        const y = r.y + 46 + @as(f32, @floatFromInt(i)) * 38;
        drawMini(row.piece, r.x + 34, y, 11, 1);
        theme.textf(r.x + COLUMN_W - 12, y - 14, .{ .size = 26, .weight = .bold, .color = theme.ink, .align_x = .right }, "{d}%", .{@as(u32, @intFromFloat(@round(row.prob * 100)))});
    }
    // Split bar: how the odds divide between A and B.
    const bar = theme.rect(r.x + 12, r.y + r.height - 16, COLUMN_W - 24, 6);
    const split = bar.width * pa;
    rl.DrawRectangleRec(theme.rect(bar.x, bar.y, split, bar.height), theme.shapeColor(qp.state_a.shape_type));
    rl.DrawRectangleRec(theme.rect(bar.x + split, bar.y, bar.width - split, bar.height), theme.shapeColor(qp.state_b.shape_type));
}

fn drawNext(side: Side, state: *const GameState) void {
    const r = theme.rect(side.rightX(), BOARD_Y, COLUMN_W, 96);
    theme.panel(r, null);
    theme.label("NEXT", r.x + 12, r.y + 8, theme.ink_muted);
    drawQuantumMini(&state.next_piece, r.x, r.y + 22, r.width, r.height - 22, 1);
}

fn drawLevel(side: Side, state: *const GameState) void {
    const r = theme.rect(side.rightX(), BOARD_Y + 108, COLUMN_W, 74);
    theme.panel(r, null);
    theme.label("LEVEL", r.x + 12, r.y + 8, theme.ink_muted);
    theme.textf(r.x + 12, r.y + 24, .{ .size = 32, .weight = .bold, .color = theme.ink }, "{d}", .{state.level});
    const into = state.lines_cleared % 10;
    theme.textf(r.x + COLUMN_W - 12, r.y + 34, .{ .size = 17, .weight = .medium, .color = theme.ink_dim, .align_x = .right }, "{d}/10", .{into});
    const bar = theme.rect(r.x + 12, r.y + r.height - 13, COLUMN_W - 24, 5);
    rl.DrawRectangleRec(bar, theme.alpha(theme.panel_edge, 0.8));
    rl.DrawRectangleRec(theme.rect(bar.x, bar.y, bar.width * @as(f32, @floatFromInt(into)) / 10, bar.height), side.accent);
}

fn drawStats(side: Side, state: *const GameState) void {
    const x = side.x + COLUMN_W - 12;
    var y = BOARD_Y + BOARD_H - 232;
    theme.panel(theme.rect(side.x, y - 10, COLUMN_W, 242), null);
    const pieces = stats.piecesPlaced(state);
    var time_buf: [24]u8 = undefined;

    const entries = [_]struct { name: [:0]const u8, value: [:0]const u8 }{
        .{ .name = "TIME", .value = stats.formatTime(&time_buf, side.elapsed_ms) },
    };
    for (entries) |e| {
        statBlock(x, y, e.name, e.value, null);
        y += 58;
    }
    var buf: [32]u8 = undefined;
    var sub_buf: [32]u8 = undefined;
    statBlock(x, y, "PIECES", std.fmt.bufPrintZ(&buf, "{d}", .{pieces}) catch "", std.fmt.bufPrintZ(&sub_buf, "{d:.2}/S", .{stats.piecesPerSecond(pieces, side.elapsed_ms)}) catch null);
    y += 58;
    statBlock(x, y, "LINES", std.fmt.bufPrintZ(&buf, "{d}", .{state.lines_cleared}) catch "", null);
    y += 58;
    statBlock(x, y, "SCORE", std.fmt.bufPrintZ(&buf, "{d}", .{state.score}) catch "", null);
}

/// Right-aligned stat: small label above a large value, optional small suffix.
fn statBlock(right_x: f32, y: f32, name: [:0]const u8, value: [:0]const u8, sub: ?[:0]const u8) void {
    theme.text(name, right_x, y, .{ .size = 15, .weight = .bold, .color = theme.ink_muted, .spacing = 2.5, .align_x = .right });
    var vx = right_x;
    if (sub) |s| {
        theme.text(s, right_x, y + 26, .{ .size = 17, .weight = .medium, .color = theme.ink_dim, .align_x = .right });
        vx -= theme.measure(s, .{ .size = 17 }) + 8;
    }
    theme.text(value, vx, y + 16, .{ .size = 29, .weight = .bold, .color = theme.ink, .align_x = .right });
}
