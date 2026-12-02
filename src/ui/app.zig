//Screen flow and per-frame game logic shared by the desktop and web frontends.
//
//Everything is drawn into a 1280x720 render texture, which is then scaled to
//fit the window with letterboxing, so the layout never depends on window size.
const std = @import("std");
const rl = @import("rl.zig").c;
const game_mod = @import("../engine/game.zig");
const agent = @import("../ai/agent.zig");
const input = @import("input.zig");
const theme = @import("theme.zig");
const stats = @import("stats.zig");
const fx_mod = @import("fx.zig");
const board_view = @import("board_view.zig");
const screens = @import("screens.zig");

const GameState = game_mod.GameState;
const Move = game_mod.Move;

const Screen = enum { main_menu, difficulty, how_to_play, countdown, playing, paused, results };
const Mode = enum { solo, versus };

/// Seconds a finished board stays on screen before the results appear.
const RESULTS_DELAY: f32 = 1.2;

/// `Ai` computes the opponent's moves without blocking the frame. It must provide:
///   configure(*Ai, agent.Profile) void
///   post(*Ai, *const GameState) void   start thinking about a position
///   poll(*Ai) ??Move                   null while thinking
///   update(*Ai) void                   called once per frame
pub fn App(comptime Ai: type) type {
    return struct {
        const Self = @This();

        screen: Screen = .main_menu,
        mode: Mode = .versus,
        difficulty: agent.Difficulty = .Medium,
        profile: agent.Profile,
        ai_driver: *Ai,
        player: GameState,
        ai: GameState,
        player_fx: fx_mod.BoardFx = .{},
        ai_fx: fx_mod.BoardFx = .{},
        controller: input.Controller = .{},

        main_menu: screens.Menu = .{},
        difficulty_menu: screens.Menu = .{},
        pause_menu: screens.Menu = .{},
        results_menu: screens.Menu = .{},

        /// Game clock in ms: runs only while playing, so pauses freeze gravity,
        /// the AI's pacing and the timers.
        clock_ms: f64 = 0,
        last_gravity: f64 = 0,
        last_ai_step: f64 = 0,
        player_end_ms: ?f64 = null,
        ai_end_ms: ?f64 = null,
        countdown_t: f32 = 0,
        over_t: f32 = 0,
        time: f32 = 0,

        fixed_seed: u64,
        random_seed: *const fn () u64,
        allow_quit: bool,
        should_quit: bool = false,
        target: rl.RenderTexture2D,
        previous: rl.RenderTexture2D,
        drawn_screen: Screen = .main_menu,
        transition_t: f32 = 1,

        /// Call after the window exists.
        pub fn init(ai_driver: *Ai, fixed_seed: u64, random_seed: *const fn () u64, allow_quit: bool) Self {
            theme.loadFonts();
            const target = rl.LoadRenderTexture(theme.VW, theme.VH);
            rl.SetTextureFilter(target.texture, rl.TEXTURE_FILTER_BILINEAR);
            const previous = rl.LoadRenderTexture(theme.VW, theme.VH);
            rl.SetTextureFilter(previous.texture, rl.TEXTURE_FILTER_BILINEAR);
            return .{
                .profile = agent.profileFor(.Medium),
                .ai_driver = ai_driver,
                .player = GameState.init(1),
                .ai = GameState.init(1),
                .fixed_seed = fixed_seed,
                .random_seed = random_seed,
                .allow_quit = allow_quit,
                .target = target,
                .previous = previous,
            };
        }

        pub fn deinit(self: *Self) void {
            rl.UnloadRenderTexture(self.target);
            rl.UnloadRenderTexture(self.previous);
        }

        fn startGame(self: *Self) void {
            self.profile = agent.profileFor(self.difficulty);
            // Player and AI get the same piece sequence, so the race is fair.
            const seed = if (self.fixed_seed != 0) self.fixed_seed else self.random_seed();
            self.player = GameState.init(seed);
            self.ai = GameState.init(seed);
            self.player_fx.reset(&self.player);
            self.ai_fx.reset(&self.ai);
            self.controller = .{};
            self.clock_ms = 0;
            self.last_gravity = 0;
            self.last_ai_step = 0;
            self.player_end_ms = null;
            self.ai_end_ms = null;
            self.countdown_t = 0;
            self.over_t = 0;
            self.pause_menu = .{};
            self.results_menu = .{};
            if (self.mode == .versus) self.ai_driver.configure(self.profile);
            self.screen = .countdown;
        }

        fn readKeys() input.Keys {
            return .{
                .left = rl.IsKeyDown(rl.KEY_LEFT),
                .right = rl.IsKeyDown(rl.KEY_RIGHT),
                .soft_drop = rl.IsKeyDown(rl.KEY_DOWN),
                .rotate_cw = rl.IsKeyDown(rl.KEY_UP) or rl.IsKeyDown(rl.KEY_X),
                .rotate_ccw = rl.IsKeyDown(rl.KEY_Z) or rl.IsKeyDown(rl.KEY_LEFT_CONTROL),
                .hold = rl.IsKeyDown(rl.KEY_C) or rl.IsKeyDown(rl.KEY_LEFT_SHIFT),
                .hard_drop = rl.IsKeyDown(rl.KEY_SPACE),
            };
        }

        fn updatePlayer(self: *Self) void {
            const now: i64 = @intFromFloat(self.clock_ms);
            const actions = self.controller.update(readKeys(), now);
            if (self.player.game_over) return;

            for (actions.slice()) |action| {
                switch (action) {
                    .left => self.player.tryMoveHorizontal(-1),
                    .right => self.player.tryMoveHorizontal(1),
                    .rotate_cw => self.player.tryRotateCW(),
                    .rotate_ccw => self.player.tryRotateCCW(),
                    .hold => self.player.tryHold(),
                    .hard_drop => {
                        const qp = self.player.current_piece;
                        const pa = qp.prob_a;
                        if (!qp.locked_a) self.player_fx.hardDropTrail(0, qp.state_a, self.player.projectGhostPiece(&qp.state_a), pa);
                        if (!qp.locked_b) self.player_fx.hardDropTrail(1, qp.state_b, self.player.projectGhostPiece(&qp.state_b), 1 - pa);
                        self.player.hardDrop();
                    },
                    .soft_drop => {
                        _ = self.player.tickGravity();
                        self.last_gravity = self.clock_ms;
                    },
                }
                self.player_fx.observe(&self.player);
                if (self.player.game_over) return;
            }

            if (self.clock_ms - self.last_gravity >= @as(f64, @floatFromInt(self.player.gravityIntervalMs()))) {
                _ = self.player.tickGravity();
                self.last_gravity = self.clock_ms;
                self.player_fx.observe(&self.player);
            }
        }

        fn updateAi(self: *Self) void {
            self.ai_driver.update();
            if (self.ai.game_over) return;
            if (self.clock_ms - self.last_ai_step < @as(f64, @floatFromInt(self.profile.step_ms))) return;

            const result = self.ai_driver.poll() orelse return;
            self.last_ai_step = self.clock_ms;
            if (result) |move| {
                self.ai.applyMove(&move);
                if (!self.ai.game_over) self.ai_driver.post(&self.ai);
            } else {
                self.ai.game_over = true;
            }
            self.ai_fx.observe(&self.ai);
        }

        fn uiInput(self: *const Self) screens.UiInput {
            const v = self.viewport();
            const m = rl.GetMousePosition();
            return .{
                .mouse = .{ .x = (m.x - v.x) / v.scale, .y = (m.y - v.y) / v.scale },
                .clicked = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT),
                .up = rl.IsKeyPressed(rl.KEY_UP),
                .down = rl.IsKeyPressed(rl.KEY_DOWN),
                .confirm = rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER),
                .back = rl.IsKeyPressed(rl.KEY_ESCAPE) or rl.IsKeyPressed(rl.KEY_BACKSPACE),
            };
        }

        const Viewport = struct { x: f32, y: f32, scale: f32 };

        /// Where the 1280x720 canvas sits in the window (letterboxed).
        fn viewport(_: *const Self) Viewport {
            const sw: f32 = @floatFromInt(rl.GetScreenWidth());
            const sh: f32 = @floatFromInt(rl.GetScreenHeight());
            const scale = @min(sw / @as(f32, theme.VW), sh / @as(f32, theme.VH));
            return .{
                .x = (sw - @as(f32, theme.VW) * scale) / 2,
                .y = (sh - @as(f32, theme.VH) * scale) / 2,
                .scale = scale,
            };
        }

        pub fn frame(self: *Self) void {
            const dt = @min(rl.GetFrameTime(), 0.1);
            self.time += dt;
            if (rl.IsKeyPressed(rl.KEY_M)) theme.reduced_motion = !theme.reduced_motion;
            if (self.drawn_screen != self.screen) {
                // Preserve the last frame for a short crossfade into the new screen.
                rl.BeginTextureMode(self.previous);
                rl.ClearBackground(theme.bg_top);
                rl.DrawTextureRec(self.target.texture, .{ .x = 0, .y = 0, .width = theme.VW, .height = -theme.VH }, .{ .x = 0, .y = 0 }, theme.rgb(0xffffff));
                rl.EndTextureMode();
                self.drawn_screen = self.screen;
                self.transition_t = 0;
                switch (self.screen) {
                    .main_menu => self.main_menu.enter(),
                    .difficulty => self.difficulty_menu.enter(),
                    .paused => self.pause_menu.enter(),
                    .results => self.results_menu.enter(),
                    else => {},
                }
            }
            self.transition_t = if (theme.reduced_motion) 1 else @min(1, self.transition_t + dt / 0.22);
            const ui = self.uiInput();

            rl.BeginTextureMode(self.target);
            const in_game = switch (self.screen) {
                .countdown, .playing, .paused, .results => true,
                else => false,
            };
            screens.drawBackground(self.time, if (in_game) 0.5 else 1);
            if (in_game) self.gameFrame(ui, dt) else self.menuFrame(ui, dt);
            if (self.screen == .playing) {
                theme.text("ARROWS  Move / rotate     SPACE  Drop     C  Hold     ESC  Pause", 28, 697, .{ .size = 14, .color = theme.ink_dim });
            }
            theme.text(if (theme.reduced_motion) "M  MOTION: REDUCED" else "M  MOTION: FULL", theme.VW - 28, 697, .{ .size = 13, .weight = .bold, .color = theme.ink_muted, .spacing = 1, .align_x = .right });
            rl.EndTextureMode();

            const v = self.viewport();
            rl.BeginDrawing();
            rl.ClearBackground(theme.rgb(0x000000));
            rl.DrawTexturePro(
                self.target.texture,
                .{ .x = 0, .y = 0, .width = theme.VW, .height = -theme.VH },
                .{ .x = v.x, .y = v.y, .width = theme.VW * v.scale, .height = theme.VH * v.scale },
                .{ .x = 0, .y = 0 },
                0,
                theme.rgb(0xffffff),
            );
            if (self.transition_t < 1) {
                rl.DrawTexturePro(self.previous.texture, .{ .x = 0, .y = 0, .width = theme.VW, .height = -theme.VH }, .{ .x = v.x, .y = v.y, .width = theme.VW * v.scale, .height = theme.VH * v.scale }, .{ .x = 0, .y = 0 }, 0, theme.alpha(theme.rgb(0xffffff), 1 - theme.easeOut(self.transition_t)));
            }
            rl.EndDrawing();
        }

        fn menuFrame(self: *Self, ui: screens.UiInput, dt: f32) void {
            switch (self.screen) {
                .main_menu => if (screens.mainMenu(&self.main_menu, ui, dt, self.time, self.allow_quit)) |choice| switch (choice) {
                    .solo => {
                        self.mode = .solo;
                        self.startGame();
                    },
                    .versus => {
                        self.mode = .versus;
                        self.difficulty_menu.selected = @intFromEnum(self.difficulty);
                        self.screen = .difficulty;
                    },
                    .how_to_play => self.screen = .how_to_play,
                    .quit => self.should_quit = true,
                },
                .difficulty => if (screens.difficultyMenu(&self.difficulty_menu, ui, dt)) |choice| switch (choice) {
                    .back => self.screen = .main_menu,
                    .pick => |d| {
                        self.difficulty = d;
                        self.startGame();
                    },
                },
                .how_to_play => if (screens.howToPlay(ui, self.time)) {
                    self.screen = .main_menu;
                },
                else => unreachable,
            }
        }

        fn gameFrame(self: *Self, ui: screens.UiInput, dt: f32) void {
            const entry_screen = self.screen;
            switch (self.screen) {
                .countdown => {
                    self.countdown_t += dt;
                    if (ui.back) {
                        self.screen = .paused;
                    } else if (self.countdown_t >= screens.COUNTDOWN_SECONDS) {
                        self.screen = .playing;
                        if (self.mode == .versus) self.ai_driver.post(&self.ai);
                    }
                },
                .playing => {
                    if (ui.back) {
                        self.pause_menu = .{};
                        self.screen = .paused;
                    } else {
                        self.clock_ms += dt * 1000;
                        self.updatePlayer();
                        if (self.mode == .versus) self.updateAi();
                        if (self.player.game_over and self.player_end_ms == null) self.player_end_ms = self.clock_ms;
                        if (self.ai.game_over and self.ai_end_ms == null) self.ai_end_ms = self.clock_ms;
                        const finished = self.player.game_over and (self.mode == .solo or self.ai.game_over);
                        if (finished) {
                            self.over_t += dt;
                            if (self.over_t >= RESULTS_DELAY) self.screen = .results;
                        }
                    }
                },
                else => {},
            }

            if (self.screen != .paused) {
                self.player_fx.update(dt, &self.player);
                if (self.mode == .versus) self.ai_fx.update(dt, &self.ai);
            }
            self.drawBoards();

            const overlay_ui = if (self.screen == entry_screen) ui else ui.idle();
            // Render the screen we entered with. A newly requested overlay
            // starts next frame, allowing the crossfade to capture the board.
            switch (entry_screen) {
                .countdown => screens.countdown(self.countdown_t),
                .paused => if (screens.pauseMenu(&self.pause_menu, overlay_ui, dt)) |choice| switch (choice) {
                    .resume_game => self.screen = if (self.countdown_t >= screens.COUNTDOWN_SECONDS) .playing else .countdown,
                    .restart => self.startGame(),
                    .menu => self.screen = .main_menu,
                },
                .results => self.resultsOverlay(overlay_ui, dt),
                else => {},
            }
        }

        fn elapsed(self: *const Self, end: ?f64) i64 {
            return @intFromFloat(end orelse self.clock_ms);
        }

        fn drawBoards(self: *const Self) void {
            switch (self.mode) {
                .solo => {
                    const x = (@as(f32, theme.VW) - board_view.SIDE_W) / 2;
                    board_view.draw(.{ .x = x, .name = "YOU", .tag = "SOLO", .accent = theme.player_accent, .elapsed_ms = self.elapsed(self.player_end_ms) }, &self.player, &self.player_fx, self.time);
                },
                .versus => {
                    const gap: f32 = 48;
                    const x = (@as(f32, theme.VW) - 2 * board_view.SIDE_W - gap) / 2;
                    board_view.draw(.{ .x = x, .name = "YOU", .tag = "VS AI", .accent = theme.player_accent, .elapsed_ms = self.elapsed(self.player_end_ms) }, &self.player, &self.player_fx, self.time);
                    board_view.draw(.{ .x = x + board_view.SIDE_W + gap, .name = "AI", .tag = difficultyTag(self.difficulty), .accent = theme.ai_accent, .elapsed_ms = self.elapsed(self.ai_end_ms) }, &self.ai, &self.ai_fx, self.time);
                    theme.text("VS", @as(f32, theme.VW) / 2, board_view.BOARD_Y + board_view.BOARD_H / 2 - 20, .{ .size = 34, .weight = .bold, .color = theme.ink_muted, .spacing = 2, .align_x = .center });
                },
            }
        }

        fn resultStats(state: *const GameState, elapsed_ms: i64) screens.ResultStats {
            return .{
                .score = state.score,
                .lines = state.lines_cleared,
                .level = state.level,
                .pieces = stats.piecesPlaced(state),
                .elapsed_ms = elapsed_ms,
            };
        }

        fn resultsOverlay(self: *Self, ui: screens.UiInput, dt: f32) void {
            const player_stats = resultStats(&self.player, self.elapsed(self.player_end_ms));
            const choice = switch (self.mode) {
                .solo => screens.results(&self.results_menu, ui, dt, "GAME OVER", theme.ink, &.{
                    .{ .name = "YOU", .accent = theme.player_accent, .stats = player_stats },
                }),
                .versus => blk: {
                    const ai_stats = resultStats(&self.ai, self.elapsed(self.ai_end_ms));
                    const title: [:0]const u8, const color = if (self.player.score > self.ai.score)
                        .{ "YOU WIN", theme.player_accent }
                    else if (self.ai.score > self.player.score)
                        .{ "AI WINS", theme.ai_accent }
                    else
                        .{ "DRAW", theme.gold };
                    break :blk screens.results(&self.results_menu, ui, dt, title, color, &.{
                        .{ .name = "YOU", .accent = theme.player_accent, .stats = player_stats },
                        .{ .name = "AI", .accent = theme.ai_accent, .stats = ai_stats },
                    });
                },
            } orelse return;
            switch (choice) {
                .again => self.startGame(),
                .menu => self.screen = .main_menu,
            }
        }
    };
}

fn difficultyTag(d: agent.Difficulty) [:0]const u8 {
    return switch (d) {
        .Easy => "EASY",
        .Medium => "MEDIUM",
        .Hard => "HARD",
    };
}

/// Single-threaded AI driver: runs a few root candidates of the search per
/// frame until a time budget is used up, so the frame rate stays smooth.
pub fn IncrementalAi(comptime now_ms: fn () f64) type {
    return struct {
        const Self = @This();

        /// Milliseconds of search per frame (out of ~16.7ms at 60fps).
        budget_ms: f64 = 6.0,
        profile: agent.Profile = undefined,
        search: agent.Search = undefined,
        searching: bool = false,
        result: ?Move = null,
        has_result: bool = false,

        pub fn configure(self: *Self, profile: agent.Profile) void {
            self.profile = profile;
        }

        pub fn post(self: *Self, state: *const GameState) void {
            self.search.init(state, &self.profile.weights, self.profile.search);
            self.searching = true;
            self.has_result = false;
        }

        pub fn update(self: *Self) void {
            if (!self.searching) return;
            const deadline = now_ms() + self.budget_ms;
            // One root candidate per step keeps the overshoot past the budget small.
            while (now_ms() < deadline) {
                if (self.search.step(1)) {
                    self.result = self.search.result();
                    self.has_result = true;
                    self.searching = false;
                    return;
                }
            }
        }

        pub fn poll(self: *Self) ??Move {
            if (!self.has_result) return null;
            self.has_result = false;
            return self.result;
        }
    };
}
