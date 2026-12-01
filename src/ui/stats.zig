//Per-game numbers shown in the HUD and on the results screen.
//Pure functions (no raylib) so they can be unit tested.
const std = @import("std");
const GameState = @import("../engine/game.zig").GameState;

/// Pieces locked so far. Every piece gets a serial when generated; the highest
/// serial in play counts the pieces taken from the queue, minus the one sitting in hold.
pub fn piecesPlaced(state: *const GameState) u32 {
    var newest = state.current_piece.serial;
    var held: u32 = 0;
    if (state.held_piece) |h| {
        newest = @max(newest, h.serial);
        held = 1;
    }
    return newest - held;
}

pub fn piecesPerSecond(pieces: u32, elapsed_ms: i64) f32 {
    if (elapsed_ms <= 0) return 0;
    return @as(f32, @floatFromInt(pieces)) / (@as(f32, @floatFromInt(elapsed_ms)) / 1000.0);
}

/// Formats milliseconds as m:ss.cc.
pub fn formatTime(buf: []u8, ms: i64) [:0]const u8 {
    const total: u64 = @intCast(@max(ms, 0));
    const minutes = total / 60_000;
    const seconds = (total % 60_000) / 1000;
    const centis = (total % 1000) / 10;
    return std.fmt.bufPrintZ(buf, "{d}:{d:0>2}.{d:0>2}", .{ minutes, seconds, centis }) catch "0:00.00";
}

/// Name of a clear for the action text, by number of lines.
pub fn clearName(lines: u32) [:0]const u8 {
    return switch (lines) {
        1 => "SINGLE",
        2 => "DOUBLE",
        3 => "TRIPLE",
        4 => "QUAD",
        else => "",
    };
}

test "formatTime" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("1:05.43", formatTime(&buf, 65_432));
    try std.testing.expectEqualStrings("0:00.00", formatTime(&buf, -5));
}

test "piecesPlaced counts locks, including through hold" {
    var state = GameState.init(4);
    try std.testing.expectEqual(@as(u32, 0), piecesPlaced(&state));
    state.hardDrop();
    try std.testing.expectEqual(@as(u32, 1), piecesPlaced(&state));
    state.tryHold();
    try std.testing.expectEqual(@as(u32, 1), piecesPlaced(&state));
    state.hardDrop();
    try std.testing.expectEqual(@as(u32, 2), piecesPlaced(&state));
    state.tryHold();
    state.hardDrop();
    try std.testing.expectEqual(@as(u32, 3), piecesPlaced(&state));
}

test "piecesPerSecond" {
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), piecesPerSecond(10, 5000), 1e-6);
    try std.testing.expectEqual(@as(f32, 0), piecesPerSecond(3, 0));
}
