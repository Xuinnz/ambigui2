//Per-board presentation state: which color every locked cell has, plus the
//short-lived effects (flashes, particles, action text, shake) triggered by locks.
//
//The engine's board is a bitboard and does not remember colors (keeping them
//there would slow down the AI's search, which copies the board constantly).
//Instead this replays each lock event onto its own color grid, and checks it
//against the real board every frame so it can never drift.
const std = @import("std");
const rl = @import("rl.zig").c;
const theme = @import("theme.zig");
const stats = @import("stats.zig");
const game_mod = @import("../engine/game.zig");
const physics = @import("../engine/physics.zig");
const Board = @import("../engine/board.zig").Board;
const Piece = @import("../engine/piece.zig").Piece;

const GameState = game_mod.GameState;
const W = Board.WIDTH;
const H = Board.HEIGHT;

pub const CELL: f32 = 30;

const Particle = struct {
    x: f32,
    y: f32,
    vx: f32,
    vy: f32,
    life: f32,
    max_life: f32,
    size: f32,
    color: theme.Color,
};

const MAX_PARTICLES = 384;

const Flash = struct {
    cells: [4][2]i32 = undefined,
    count: usize = 0,
    t: f32 = 0,
};

const Trail = struct {
    /// Column span and the rows the piece fell through, in board cells.
    x0: i32 = 0,
    x1: i32 = 0,
    y_top: i32 = 0,
    y_bottom: i32 = 0,
    color: theme.Color = theme.ink,
    t: f32 = 0,
};

const Popup = struct {
    title: [24]u8 = undefined,
    title_len: usize = 0,
    detail: [32]u8 = undefined,
    detail_len: usize = 0,
    color: theme.Color = theme.ink,
    t: f32 = 0,
};

pub const BoardFx = struct {
    cells: [H][W]u8 = [_][W]u8{[_]u8{0} ** W} ** H,
    seen_locks: u32 = 0,
    last_score: u32 = 0,

    particles: [MAX_PARTICLES]Particle = undefined,
    particle_count: usize = 0,
    lock_flash: Flash = .{},
    clear_rows: u32 = 0,
    clear_t: f32 = 0,
    trails: [2]Trail = .{ .{}, .{} },
    popup: Popup = .{},
    shake: f32 = 0,
    bump: f32 = 0,
    danger: f32 = 0,
    time: f32 = 0,
    rng: std.Random.Xoshiro256 = std.Random.Xoshiro256.init(0x51ED),

    pub fn reset(self: *BoardFx, state: *const GameState) void {
        self.* = .{};
        self.seen_locks = state.lock_count;
        self.last_score = state.score;
        self.sync(&state.board);
    }

    /// Picks up the lock (if any) that happened since the last call.
    /// Call after every action that can lock a piece.
    pub fn observe(self: *BoardFx, state: *const GameState) void {
        if (state.lock_count != self.seen_locks) {
            self.seen_locks = state.lock_count;
            self.applyLock(state);
        }
        self.sync(&state.board);
    }

    /// Makes the color grid agree with the real board: filled cells without a
    /// known color show as garbage, empty cells lose their color.
    fn sync(self: *BoardFx, board: *const Board) void {
        for (0..H) |y| {
            for (0..W) |x| {
                const filled = (board.grid[y] >> @intCast(x)) & 1 == 1;
                if (!filled) {
                    self.cells[y][x] = 0;
                } else if (self.cells[y][x] == 0) {
                    self.cells[y][x] = theme.CELL_GARBAGE;
                }
            }
        }
    }

    fn applyLock(self: *BoardFx, state: *const GameState) void {
        const ev = state.last_lock;
        const code = theme.cellCode(ev.piece.shape_type);

        // 1. Paint the piece where it locked.
        var blocks: [4][2]i32 = undefined;
        var block_count: usize = 0;
        for (0..Piece.BOUND_SIZE) |row| {
            const bits = physics.projectRow(physics.pieceRow(&ev.piece, row), ev.piece.x).on_board;
            const y = @as(i32, ev.piece.y) + @as(i32, @intCast(row));
            if (y < 0 or y >= H) continue;
            var b = bits;
            while (b != 0) : (b &= b - 1) {
                const x: i32 = @ctz(b);
                self.cells[@intCast(y)][@intCast(x)] = code;
                if (block_count < 4) {
                    blocks[block_count] = .{ x, y };
                    block_count += 1;
                }
            }
        }

        // 2. Effects for cleared rows, using their colors before they disappear.
        const cleared = @popCount(ev.cleared_rows);
        if (cleared > 0) {
            for (0..H) |y| {
                if ((ev.cleared_rows >> @intCast(y)) & 1 == 0) continue;
                for (0..W) |x| {
                    const c = theme.cellColor(self.cells[y][x]);
                    self.burst(@as(f32, @floatFromInt(x)) * CELL + CELL / 2, @as(f32, @floatFromInt(y)) * CELL + CELL / 2, c, 3);
                }
            }
            self.clear_rows = ev.cleared_rows;
            self.clear_t = 1;
            self.compactRows(ev.cleared_rows);

            const gained = state.score -| self.last_score;
            const quad = cleared >= 4;
            self.setPopup(stats.clearName(cleared), if (quad) theme.gold else theme.ink, "+{d}", .{gained});
            self.shake = switch (cleared) {
                1 => 1.5,
                2 => 3,
                3 => 5,
                else => 9,
            };
        }

        // 3. Garbage from an overhanging I piece.
        if (ev.penalty) {
            var y: usize = 0;
            while (y + 1 < H) : (y += 1) self.cells[y] = self.cells[y + 1];
            self.cells[H - 1] = [_]u8{theme.CELL_GARBAGE} ** W;
            self.setPopup("OVERHANG", theme.danger, "+1 GARBAGE", .{});
            self.shake = @max(self.shake, 5);
        }

        // 4. Flash the piece's cells where they ended up after the clear.
        self.lock_flash = .{ .t = 1 };
        for (blocks[0..block_count]) |block| {
            const y = block[1];
            if ((ev.cleared_rows >> @intCast(y)) & 1 == 1) continue;
            const below_mask = ev.cleared_rows & ~((@as(u32, 2) << @intCast(y)) - 1);
            const shift: i32 = @popCount(below_mask);
            const final_y = y + shift - @as(i32, @intFromBool(ev.penalty));
            self.lock_flash.cells[self.lock_flash.count] = .{ block[0], final_y };
            self.lock_flash.count += 1;
        }

        self.bump = @max(self.bump, 3);
        self.last_score = state.score;
    }

    fn compactRows(self: *BoardFx, cleared_rows: u32) void {
        var write: i32 = H - 1;
        var read: i32 = H - 1;
        while (read >= 0) : (read -= 1) {
            if ((cleared_rows >> @intCast(read)) & 1 == 1) continue;
            self.cells[@intCast(write)] = self.cells[@intCast(read)];
            write -= 1;
        }
        while (write >= 0) : (write -= 1) self.cells[@intCast(write)] = [_]u8{0} ** W;
    }

    fn setPopup(self: *BoardFx, title: []const u8, color: theme.Color, comptime fmt: []const u8, args: anytype) void {
        const t = @min(title.len, self.popup.title.len);
        @memcpy(self.popup.title[0..t], title[0..t]);
        self.popup.title_len = t;
        const detail = std.fmt.bufPrint(&self.popup.detail, fmt, args) catch "";
        self.popup.detail_len = detail.len;
        self.popup.color = color;
        self.popup.t = 1;
    }

    fn burst(self: *BoardFx, x: f32, y: f32, color: theme.Color, count: usize) void {
        const random = self.rng.random();
        for (0..count) |_| {
            if (self.particle_count >= MAX_PARTICLES) return;
            const angle = random.float(f32) * std.math.tau;
            const speed = 60 + random.float(f32) * 260;
            const life = 0.45 + random.float(f32) * 0.5;
            self.particles[self.particle_count] = .{
                .x = x + (random.float(f32) - 0.5) * CELL,
                .y = y,
                .vx = @cos(angle) * speed,
                .vy = @sin(angle) * speed - 120,
                .life = life,
                .max_life = life,
                .size = 2 + random.float(f32) * 3.5,
                .color = color,
            };
            self.particle_count += 1;
        }
    }

    /// A streak showing where a hard-dropped state fell from and to.
    pub fn hardDropTrail(self: *BoardFx, slot: usize, from: Piece, to: Piece, opacity: f32) void {
        var x0: i32 = std.math.maxInt(i32);
        var x1: i32 = std.math.minInt(i32);
        var top: i32 = std.math.maxInt(i32);
        for (0..Piece.BOUND_SIZE) |row| {
            const bits = physics.projectRow(physics.pieceRow(&from, row), from.x).on_board;
            if (bits == 0) continue;
            x0 = @min(x0, @as(i32, @ctz(bits)));
            x1 = @max(x1, @as(i32, 15 - @clz(bits)));
            top = @min(top, @as(i32, from.y) + @as(i32, @intCast(row)));
        }
        if (x0 > x1) return;
        self.trails[slot] = .{
            .x0 = x0,
            .x1 = x1,
            .y_top = @max(top, 0),
            .y_bottom = @as(i32, to.y) + @as(i32, @intCast(lowestRow(&to))),
            .color = theme.alpha(theme.shapeColor(from.shape_type), opacity),
            .t = 1,
        };
    }

    pub fn update(self: *BoardFx, dt: f32, state: *const GameState) void {
        self.time += dt;
        var i: usize = 0;
        while (i < self.particle_count) {
            var p = &self.particles[i];
            p.life -= dt;
            if (p.life <= 0) {
                self.particle_count -= 1;
                self.particles[i] = self.particles[self.particle_count];
                continue;
            }
            p.vy += 700 * dt;
            p.vx *= @exp(-1.5 * dt);
            p.x += p.vx * dt;
            p.y += p.vy * dt;
            i += 1;
        }
        self.lock_flash.t = @max(0, self.lock_flash.t - dt * 4.5);
        self.clear_t = @max(0, self.clear_t - dt * 3.2);
        for (&self.trails) |*t| t.t = @max(0, t.t - dt * 4);
        self.popup.t = @max(0, self.popup.t - dt * 0.75);
        self.shake = @max(0, self.shake - dt * 30);
        self.bump = @max(0, self.bump - dt * 24);

        var tallest: u8 = 0;
        for (state.eval_cache.col_heights) |h| tallest = @max(tallest, h);
        const target: f32 = if (state.game_over) 0 else std.math.clamp((@as(f32, @floatFromInt(tallest)) - 13) / 5, 0, 1);
        self.danger = theme.approach(self.danger, target, 4, dt);
    }

    /// Board offset for shake and the small downward bump on locks.
    pub fn offset(self: *const BoardFx) rl.Vector2 {
        if (theme.reduced_motion) return .{ .x = 0, .y = 0 };
        const s = self.shake;
        return .{
            .x = @sin(self.time * 91) * s,
            .y = @cos(self.time * 77) * s * 0.6 + self.bump,
        };
    }

    // ── Drawing (origin = top-left of the playfield) ─────────────────────────

    pub fn drawClearFlash(self: *const BoardFx, ox: f32, oy: f32) void {
        if (self.clear_t <= 0) return;
        for (0..H) |y| {
            if ((self.clear_rows >> @intCast(y)) & 1 == 0) continue;
            const grow = if (theme.reduced_motion) 0 else theme.easeOut(1 - self.clear_t) * CELL * 0.6;
            const r = theme.rect(ox - grow * 0.5, oy + @as(f32, @floatFromInt(y)) * CELL - grow * 0.15, CELL * W + grow, CELL + grow * 0.3);
            rl.DrawRectangleRec(r, theme.alpha(theme.player_accent, (if (theme.reduced_motion) @as(f32, 0.18) else 0.4) * self.clear_t * self.clear_t));
            if (!theme.reduced_motion) {
                const sweep = theme.easeOut(1 - self.clear_t) * CELL * W / 2;
                const middle = ox + CELL * W / 2;
                rl.DrawRectangleRec(theme.rect(middle - sweep, r.y + CELL / 2, sweep * 2, 2), theme.alpha(theme.ink, self.clear_t));
            }
        }
    }

    pub fn drawLockFlash(self: *const BoardFx, ox: f32, oy: f32) void {
        if (self.lock_flash.t <= 0) return;
        for (self.lock_flash.cells[0..self.lock_flash.count]) |c| {
            if (c[1] < 0 or c[1] >= H) continue;
            const x = ox + @as(f32, @floatFromInt(c[0])) * CELL;
            const y = oy + @as(f32, @floatFromInt(c[1])) * CELL;
            const opacity = (if (theme.reduced_motion) @as(f32, 0.16) else 0.45) * self.lock_flash.t * self.lock_flash.t;
            rl.DrawRectangleRec(theme.rect(x + 1, y + 1, CELL - 2, CELL - 2), theme.alpha(theme.ink, opacity));
            rl.DrawRectangleLinesEx(theme.rect(x + 1, y + 1, CELL - 2, CELL - 2), 1, theme.alpha(theme.ink, self.lock_flash.t * 0.6));
        }
    }

    pub fn drawTrails(self: *const BoardFx, ox: f32, oy: f32) void {
        if (theme.reduced_motion) return;
        for (self.trails) |t| {
            if (t.t <= 0 or t.y_bottom <= t.y_top) continue;
            const x = ox + @as(f32, @floatFromInt(t.x0)) * CELL;
            const w = @as(f32, @floatFromInt(t.x1 - t.x0 + 1)) * CELL;
            const top = oy + @as(f32, @floatFromInt(t.y_top)) * CELL;
            const bottom = oy + @as(f32, @floatFromInt(t.y_bottom + 1)) * CELL;
            const a = theme.alpha(t.color, 0.35 * t.t);
            rl.DrawRectangleGradientV(@intFromFloat(x), @intFromFloat(top), @intFromFloat(w), @intFromFloat(bottom - top), theme.alpha(t.color, 0), a);
            rl.DrawRectangleRec(theme.rect(x, bottom - 2, w, 2), theme.alpha(theme.ink, 0.7 * t.t * t.t));
        }
    }

    pub fn drawParticles(self: *const BoardFx, ox: f32, oy: f32) void {
        if (theme.reduced_motion) return;
        for (self.particles[0..self.particle_count]) |p| {
            const k = p.life / p.max_life;
            const size = p.size * (0.4 + 0.6 * k);
            rl.DrawLineEx(.{ .x = ox + p.x - p.vx * 0.018, .y = oy + p.y - p.vy * 0.018 }, .{ .x = ox + p.x, .y = oy + p.y }, @max(1, size * 0.5), theme.alpha(p.color, k * 0.35));
            rl.DrawRectangleRec(theme.rect(ox + p.x - size / 2, oy + p.y - size / 2, size, size), theme.alpha(p.color, k));
        }
    }

    /// Clear name and score, right-aligned at (right_x, y), rising and fading.
    pub fn drawPopup(self: *const BoardFx, right_x: f32, y: f32) void {
        if (self.popup.t <= 0) return;
        const t = self.popup.t;
        const rise = if (theme.reduced_motion) 0 else theme.easeOut(1 - t) * 18;
        const pop = if (theme.reduced_motion) 1 else 1 + @max(0, t - 0.85) * 1.6;
        var title_buf: [25]u8 = undefined;
        @memcpy(title_buf[0..self.popup.title_len], self.popup.title[0..self.popup.title_len]);
        title_buf[self.popup.title_len] = 0;
        const title: [:0]const u8 = title_buf[0..self.popup.title_len :0];
        theme.text(title, right_x, y - rise, .{ .size = 34 * pop, .weight = .bold, .color = theme.alpha(self.popup.color, @min(1, t * 2)), .spacing = 2, .align_x = .right });
        var detail_buf: [33]u8 = undefined;
        @memcpy(detail_buf[0..self.popup.detail_len], self.popup.detail[0..self.popup.detail_len]);
        detail_buf[self.popup.detail_len] = 0;
        const detail: [:0]const u8 = detail_buf[0..self.popup.detail_len :0];
        theme.text(detail, right_x, y + 36 - rise, .{ .size = 20, .weight = .bold, .color = theme.alpha(theme.ink_dim, @min(1, t * 2)), .align_x = .right });
    }
};

fn lowestRow(piece: *const Piece) usize {
    var row: usize = Piece.BOUND_SIZE;
    while (row > 0) {
        row -= 1;
        if (physics.pieceRow(piece, row) != 0) return row;
    }
    return 0;
}
