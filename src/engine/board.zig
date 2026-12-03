const std = @import("std");

pub const Board = struct {
    //dimension of the board (10 x 20)
    pub const WIDTH: usize = 10;
    pub const HEIGHT: usize = 20;

    pub const ROW_MASK: u16 = (@as(u16, 1) << WIDTH) - 1; //ROW_MASK is 0x03FF (11 1111 1111)

    grid: [HEIGHT]u16, //initialize the grid

    //initialize empty board
    pub fn init() Board {
        return Board{
            .grid = [_]u16{0} ** HEIGHT,
        };
    }

    //reset board
    pub fn clear(self: *Board) void {
        self.grid = [_]u16{0} ** HEIGHT;
    }

    /// Rows that are completely filled, as a bitmask (bit r = row r).
    pub fn fullRowsMask(self: *const Board) u32 {
        var mask: u32 = 0;
        for (self.grid, 0..) |row, r| {
            if ((row & ROW_MASK) == ROW_MASK) mask |= @as(u32, 1) << @intCast(r);
        }
        return mask;
    }

    // check if specific row is complete
    // evaluates in O(1) time since you only compare it with the hex
    pub inline fn isLineFull(self: *const Board, row_idx: usize) bool {
        std.debug.assert(row_idx < HEIGHT);
        return (self.grid[row_idx] & ROW_MASK) == ROW_MASK;
    }

    //for multiple lines clear
    pub fn clearFullLines(self: *Board) u8 {
        var write_row: isize = HEIGHT - 1; //where the blocks should fall to
        var read_row: isize = HEIGHT - 1; //which row we evaluating
        var cleared: u8 = 0;

        //scan starting from the ceiling and go down
        while (read_row >= 0) : (read_row -= 1) {
            const r: usize = @as(usize, @intCast(read_row));
            const row = self.grid[r] & ROW_MASK;

            // if
            if (row == ROW_MASK) {
                cleared += 1;
                continue;
            }

            const w: usize = @as(usize, @intCast(write_row));
            self.grid[w] = row;
            write_row -= 1;
        }

        while (write_row >= 0) : (write_row -= 1) {
            const w: usize = @as(usize, @intCast(write_row));
            self.grid[w] = 0;
        }
        return cleared;
    }

    /// Adds a garbage line at the bottom and returns true if the top row overflowed.
    pub fn addPenaltyLine(self: *Board, hole_col: usize) bool {
        std.debug.assert(hole_col < WIDTH);

        const overflow = (self.grid[0] & ROW_MASK) != 0;
        var row: usize = 0;
        while (row + 1 < HEIGHT) : (row += 1) {
            self.grid[row] = self.grid[row + 1] & ROW_MASK;
        }

        var penalty_row: u16 = ROW_MASK;
        penalty_row &= ~(@as(u16, 1) << @as(u4, @intCast(hole_col)));
        self.grid[HEIGHT - 1] = penalty_row;

        return overflow;
    }

    //helper function to visualize
    pub fn debugPrint(self: *const Board) void {
        std.debug.print("\n=== BOARD STATE ===\n", .{});
        for (self.grid) |row| {
            std.debug.print("|", .{});

            // loop through the first 10 bits to render the board
            var col: u4 = 0;
            while (col < 10) : (col += 1) {
                // bitwise AND to check if the specific bit is 1
                const is_block = (row & (@as(u16, 1) << col)) != 0;
                if (is_block) {
                    std.debug.print("[]", .{}); // Locked block
                } else {
                    std.debug.print(" .", .{}); // Empty space
                }
            }
            std.debug.print("|\n", .{});
        }
        std.debug.print("===================\n", .{});
    }
};

test "Board.init creates an empty board" {
    const board = Board.init();

    for (board.grid) |row| {
        try std.testing.expectEqual(@as(u16, 0), row);
    }
}

test "Board.clear resets all rows" {
    var board = Board.init();
    board.grid[0] = 0x0001;
    board.grid[7] = 0x0010;
    board.grid[19] = Board.ROW_MASK;

    board.clear();

    for (board.grid) |row| {
        try std.testing.expectEqual(@as(u16, 0), row);
    }
}

test "Board.isLineFull checks only the lower 10 bits" {
    var board = Board.init();

    board.grid[5] = Board.ROW_MASK;
    try std.testing.expect(board.isLineFull(5));

    board.grid[5] = Board.ROW_MASK | @as(u16, 0xFC00);
    try std.testing.expect(board.isLineFull(5));

    board.grid[5] = Board.ROW_MASK - 1;
    try std.testing.expect(!board.isLineFull(5));
}

test "Board.addPenaltyLine shifts rows up and inserts garbage" {
    var board = Board.init();
    board.grid[18] = 0x0003;
    board.grid[19] = 0x0004;

    const overflow = board.addPenaltyLine(0);

    try std.testing.expect(!overflow);
    try std.testing.expectEqual(@as(u16, 0x0003), board.grid[17]);
    try std.testing.expectEqual(@as(u16, 0x0004), board.grid[18]);
    try std.testing.expectEqual(@as(u16, Board.ROW_MASK & ~@as(u16, 1)), board.grid[19]);
}

test "Board.addPenaltyLine reports overflow when top row occupied" {
    var board = Board.init();
    board.grid[0] = 0x0001;

    const overflow = board.addPenaltyLine(3);

    try std.testing.expect(overflow);
}

test "Board.clearFullLines clears one full row" {
    var board = Board.init();
    board.grid[17] = 0x0001;
    board.grid[18] = 0x0002;
    board.grid[19] = Board.ROW_MASK;

    const cleared = board.clearFullLines();

    try std.testing.expectEqual(@as(u8, 1), cleared);
    try std.testing.expectEqual(@as(u16, 0x0002), board.grid[19]);
    try std.testing.expectEqual(@as(u16, 0x0001), board.grid[18]);
    try std.testing.expectEqual(@as(u16, 0), board.grid[17]);
}

test "Board.clearFullLines clears multiple rows and preserves order" {
    var board = Board.init();
    board.grid[16] = 0x0001;
    board.grid[17] = Board.ROW_MASK;
    board.grid[18] = 0x0002;
    board.grid[19] = Board.ROW_MASK;

    const cleared = board.clearFullLines();

    try std.testing.expectEqual(@as(u8, 2), cleared);
    try std.testing.expectEqual(@as(u16, 0x0002), board.grid[19]);
    try std.testing.expectEqual(@as(u16, 0x0001), board.grid[18]);
    try std.testing.expectEqual(@as(u16, 0), board.grid[17]);
    try std.testing.expectEqual(@as(u16, 0), board.grid[0]);
}

test "Board.clearFullLines handles consecutive full rows" {
    var board = Board.init();
    board.grid[15] = 0x0001;
    board.grid[16] = 0x0002;
    board.grid[17] = 0x0004;
    board.grid[18] = Board.ROW_MASK;
    board.grid[19] = Board.ROW_MASK;

    const cleared = board.clearFullLines();

    try std.testing.expectEqual(@as(u8, 2), cleared);
    try std.testing.expectEqual(@as(u16, 0x0004), board.grid[19]);
    try std.testing.expectEqual(@as(u16, 0x0002), board.grid[18]);
    try std.testing.expectEqual(@as(u16, 0x0001), board.grid[17]);
    try std.testing.expectEqual(@as(u16, 0), board.grid[16]);
}

test "Board.fullRowsMask" {
    var board = Board.init();
    board.grid[3] = Board.ROW_MASK;
    board.grid[19] = Board.ROW_MASK;
    board.grid[18] = Board.ROW_MASK - 1;
    try std.testing.expectEqual(@as(u32, (1 << 3) | (1 << 19)), board.fullRowsMask());
}
