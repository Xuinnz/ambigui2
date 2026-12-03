//Desktop entry point: raylib window, AI searching on a background thread.
const std = @import("std");
const rl = @import("ui/rl.zig").c;
const theme = @import("ui/theme.zig");
const app_mod = @import("ui/app.zig");
const agent = @import("ai/agent.zig");
const ai_worker_mod = @import("ai/worker.zig");
const config = @import("config");

const GameState = agent.GameState;
const AiWorker = ai_worker_mod.AiWorker;

/// Adapts the threaded worker to the interface `App` expects.
const ThreadedAi = struct {
    worker: AiWorker,

    pub fn configure(self: *ThreadedAi, profile: agent.Profile) void {
        self.worker.reconfigure(profile.search, profile.weights);
    }

    pub fn post(self: *ThreadedAi, state: *const GameState) void {
        self.worker.post(state);
    }

    pub fn poll(self: *ThreadedAi) ??agent.Move {
        return self.worker.poll();
    }

    pub fn update(_: *ThreadedAi) void {}
};

fn randomSeed() u64 {
    return std.crypto.random.int(u64);
}

pub fn main() !void {
    rl.SetConfigFlags(rl.FLAG_WINDOW_RESIZABLE | rl.FLAG_VSYNC_HINT | rl.FLAG_MSAA_4X_HINT);
    rl.InitWindow(theme.VW, theme.VH, "ambigui2");
    defer rl.CloseWindow();
    rl.SetWindowMinSize(640, 360);
    rl.SetTargetFPS(60);
    // Esc opens the pause menu instead of closing the window.
    rl.SetExitKey(rl.KEY_NULL);

    const medium = agent.profileFor(.Medium);
    var ai = ThreadedAi{ .worker = AiWorker.init(medium.search, medium.weights) };
    const ai_thread = try std.Thread.spawn(.{}, ai_worker_mod.aiThreadEntry, .{&ai.worker});
    defer {
        ai.worker.stop();
        ai_thread.join();
    }

    var app = app_mod.App(ThreadedAi).init(&ai, config.seed, randomSeed, true);
    defer app.deinit();
    while (!rl.WindowShouldClose() and !app.should_quit) {
        app.frame();
    }
}
