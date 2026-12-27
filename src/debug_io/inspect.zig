//! Structured JSON inspect serializers (`snapshot`, `ui`, `render`, `world`) for `--debug-io`.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");

const components = gravity_sniper.components;
const world_mod = gravity_sniper.world;

pub fn writeScenesJson(session: anytype, jw: *std.json.Stringify) !void {
    try jw.objectField("scenes");
    try jw.beginArray();
    for (session.host.stack.slice()) |*scene| {
        try jw.write(@tagName(std.meta.activeTag(scene.*)));
    }
    try jw.endArray();
}

pub fn writeSnapshotJson(session: anytype, jw: *std.json.Stringify) !void {
    const s = session.host.activeSnapshot();
    try jw.objectField("snapshot");
    try jw.beginObject();
    try jw.objectField("tick");
    try jw.write(s.tick);
    try jw.objectField("stage_time");
    try jw.write(s.stage_time);
    try jw.objectField("phase");
    try jw.write(@tagName(s.phase));
    try jw.objectField("play_mode");
    try jw.write(@tagName(s.play_mode));
    try jw.objectField("pack_id");
    try jw.write(s.packIdSlice());
    try jw.objectField("pack_name");
    try jw.write(s.packNameSlice());
    try jw.objectField("hole_count");
    try jw.write(s.hole_count);
    try jw.objectField("hole_index");
    try jw.write(s.hole_index);
    try jw.objectField("hole_name");
    try jw.write(s.holeNameSlice());
    try jw.objectField("hole_par");
    try jw.write(s.hole_par);
    try jw.objectField("strokes_this_hole");
    try jw.write(s.strokes_this_hole);
    try jw.objectField("total_strokes");
    try jw.write(s.total_strokes);
    try jw.objectField("holes_completed");
    try jw.write(s.holes_completed);
    try jw.objectField("remaining_objectives");
    try jw.write(s.remaining_objectives);
    try jw.objectField("last_outcome");
    try jw.write(@tagName(s.last_outcome));
    try jw.objectField("gravity");
    try jw.write(s.gravity);
    try jw.objectField("sniper");
    try jw.write(s.sniper);
    try jw.objectField("projectile");
    try jw.write(s.projectile);
    try jw.objectField("wells");
    try jw.write(s.wellSlice());
    try jw.objectField("reflectors");
    try jw.write(s.reflectorSlice());
    try jw.objectField("speed_zones");
    try jw.write(s.speedZoneSlice());
    try jw.objectField("wormholes");
    try jw.write(s.wormholeSlice());
    try jw.objectField("blocks");
    try jw.write(s.blockSlice());
    try jw.objectField("targets");
    try jw.write(s.targetSlice());
    try jw.objectField("preview_count");
    try jw.write(s.preview_count);
    try jw.objectField("preview_outcome");
    try jw.write(@tagName(s.preview_outcome));
    try jw.objectField("active_trail_count");
    try jw.write(s.active_trail.count);
    try jw.objectField("ghost_count");
    try jw.write(s.ghost_count);
    try jw.objectField("events");
    try jw.beginArray();
    for (s.eventSlice()) |ev| {
        try jw.beginObject();
        try jw.objectField("seq");
        try jw.write(ev.seq);
        try jw.objectField("kind");
        try jw.write(@tagName(ev.payload));
        switch (ev.payload) {
            .shot_fired => |sf| {
                try jw.objectField("pos");
                try jw.write(sf.pos);
                try jw.objectField("aim_angle");
                try jw.write(sf.aim_angle);
                try jw.objectField("power");
                try jw.write(sf.power);
            },
            .reflected => |rf| {
                try jw.objectField("pos");
                try jw.write(rf.pos);
                try jw.objectField("normal");
                try jw.write(rf.normal);
            },
            .warp_entered => |we| {
                try jw.objectField("pos");
                try jw.write(we.pos);
                try jw.objectField("dir");
                try jw.write(we.dir);
                try jw.objectField("pair_id");
                try jw.write(we.pair_id);
                try jw.objectField("endpoint");
                try jw.write(@tagName(we.endpoint));
            },
            .warp_exited => |wx| {
                try jw.objectField("from_pos");
                try jw.write(wx.from_pos);
                try jw.objectField("to_pos");
                try jw.write(wx.to_pos);
                try jw.objectField("dir");
                try jw.write(wx.dir);
                try jw.objectField("pair_id");
                try jw.write(wx.pair_id);
                try jw.objectField("endpoint");
                try jw.write(@tagName(wx.endpoint));
            },
            .impact => |imp| {
                try jw.objectField("pos");
                try jw.write(imp.pos);
                try jw.objectField("outcome");
                try jw.write(@tagName(imp.outcome));
            },
            .stage_loaded => |sl| {
                try jw.objectField("stage_index");
                try jw.write(sl.stage_index);
            },
        }
        try jw.endObject();
    }
    try jw.endArray();
    try jw.endObject();
}

pub fn writeUiJson(session: anytype, jw: *std.json.Stringify) !void {
    const m = session.currentDisplayMetrics();
    try jw.objectField("ui");
    try jw.beginObject();
    try jw.objectField("screen_width");
    try jw.write(session.width);
    try jw.objectField("screen_height");
    try jw.write(session.height);
    try jw.objectField("ui_scale");
    try jw.write(m.effective_ui_scale);
    try jw.objectField("ui_scale_clamped");
    try jw.write(m.was_clamped);
    try jw.objectField("logical_width");
    try jw.write(m.logical_width);
    try jw.objectField("logical_height");
    try jw.write(m.logical_height);
    try jw.objectField("window_mode");
    try jw.write(session.host.services.display.window_mode.asKey());
    try jw.objectField("render_scale");
    try jw.write(session.host.services.display.render_scale.asKey());
    try jw.objectField("playfield_found");
    try jw.write(session.ui.playfield_found);
    try jw.objectField("playfield_box");
    try jw.write(session.ui.playfield_box);
    try jw.objectField("playfield_box_physical");
    try jw.write(session.ui.playfieldBoxPhysical());
    try jw.objectField("clay_error_count");
    try jw.write(session.ui.error_stats.count);
    try jw.objectField("clay_last_error");
    if (session.ui.error_stats.last_type) |et| {
        try jw.write(@tagName(et));
    } else {
        try jw.write(null);
    }
    try jw.objectField("focused_id");
    try jw.write(session.ui.focus.focused_id);
    try jw.objectField("focusable_count");
    try jw.write(session.ui.focus.count);
    try jw.objectField("render_command_count");
    try jw.write(session.ui.last_commands.len);
    try jw.objectField("show_perf");
    try jw.write(session.host.services.show_perf);
    try jw.objectField("show_gravity");
    try jw.write(session.host.services.show_gravity);
    try jw.objectField("perf_window");
    try jw.write(session.ui.perf_window);
    try jw.objectField("gravity_window");
    try jw.write(session.ui.gravity_window);
    try jw.endObject();
}

pub fn writeRenderJson(session: anytype, jw: *std.json.Stringify) !void {
    const SessionType = @TypeOf(session.*);
    try jw.objectField("render");
    try jw.beginObject();
    try jw.objectField("backend");
    try jw.write(if (comptime SessionType.is_headless) "headless" else "graphical");
    try jw.objectField("frames_rendered");
    try jw.write(session.frames_rendered);
    const scene_sz = session.pipeline.targetSize(.scene);
    try jw.objectField("width");
    try jw.write(session.width);
    try jw.objectField("height");
    try jw.write(session.height);
    try jw.objectField("scene_width");
    try jw.write(scene_sz[0]);
    try jw.objectField("scene_height");
    try jw.write(scene_sz[1]);
    const fm = session.pipeline.lastFrameMetrics();
    try jw.objectField("pipeline_total_ms");
    try jw.write(fm.total_ms);
    try jw.objectField("passes");
    try jw.write(fm.slice());
    if (comptime SessionType.is_headless) {
        try jw.objectField("stats");
        try jw.write(session.backend.stats);
        try jw.objectField("invalid_handle_uses");
        try jw.write(session.backend.invalid_handle_uses);
        try jw.objectField("unbalanced_scissor_passes");
        try jw.write(session.backend.unbalanced_scissor_passes);
        try jw.objectField("live_resources");
        try jw.write(session.backend.liveResourceCount());
    } else {
        try jw.objectField("last_render_ms");
        try jw.write(session.backend.last_render_ms);
        try jw.objectField("live_textures");
        try jw.write(session.backend.textures.count());
        try jw.objectField("live_targets");
        try jw.write(session.backend.targets.count());
        try jw.objectField("live_shaders");
        try jw.write(session.backend.shaders.count());
    }
    try jw.endObject();
}

pub fn writeWorldJson(session: anytype, jw: *std.json.Stringify) !void {
    const game = session.host.activeGameConst() orelse return error.NoActiveGame;
    try jw.objectField("world");
    try jw.beginObject();

    const stores_info = @typeInfo(world_mod.Stores).@"struct";
    try jw.objectField("entity_stores");
    try jw.beginObject();
    inline for (stores_info.field_names, stores_info.field_types) |fname, FType| {
        if (comptime FType.store_kind == .entity_store) {
            const store = &@field(game.world.stores, fname);
            try jw.objectField(fname);
            try jw.beginObject();
            try jw.objectField("count");
            try jw.write(store.entities().len);
            try jw.objectField("entities");
            try jw.beginArray();
            if (comptime @sizeOf(FType.Elem) == 0) {
                for (store.entities()) |eid| {
                    try jw.beginObject();
                    try jw.objectField("id");
                    try jw.write(eid);
                    try jw.endObject();
                }
            } else {
                for (store.entities(), store.values()) |eid, val| {
                    try jw.beginObject();
                    try jw.objectField("id");
                    try jw.write(eid);
                    try jw.objectField("value");
                    try writeComponentValue(jw, val);
                    try jw.endObject();
                }
            }
            try jw.endArray();
            try jw.endObject();
        }
    }
    try jw.endObject();

    try jw.objectField("singletons");
    try jw.beginObject();
    try jw.objectField("sim_config");
    try jw.write(game.world.stores.sim_config.get().*);
    try jw.objectField("clock");
    try jw.write(game.world.stores.clock.get().*);
    const rs = game.world.stores.run.get();
    try jw.objectField("run");
    try jw.beginObject();
    try jw.objectField("phase");
    try jw.write(@tagName(rs.phase));
    try jw.objectField("play_mode");
    try jw.write(@tagName(rs.play_mode));
    try jw.objectField("hole_index");
    try jw.write(rs.hole_index);
    try jw.objectField("strokes_this_hole");
    try jw.write(rs.strokes_this_hole);
    try jw.objectField("total_strokes");
    try jw.write(rs.total_strokes);
    try jw.objectField("holes_completed");
    try jw.write(rs.holes_completed);
    try jw.objectField("last_outcome");
    try jw.write(@tagName(rs.last_outcome));
    try jw.endObject();
    try jw.objectField("input");
    try jw.write(game.world.stores.input.get().*);
    try jw.objectField("preview_count");
    try jw.write(game.world.stores.preview.get().count);
    try jw.objectField("active_trail_count");
    try jw.write(game.world.stores.active_trail.get().count);
    try jw.objectField("ghost_count");
    try jw.write(game.world.stores.ghost_trails.get().count);
    try jw.objectField("render_event_count");
    try jw.write(game.world.stores.render_events.get().count);
    try jw.objectField("hit_event_count");
    try jw.write(game.world.stores.hits.get().len());
    try jw.endObject();

    try jw.endObject();
}

fn writeComponentValue(jw: *std.json.Stringify, val: anytype) !void {
    const T = @TypeOf(val);
    if (T == components.SpeedZone) {
        try jw.beginObject();
        try jw.objectField("kind");
        try jw.write(@tagName(val.kind));
        try jw.objectField("rate");
        try jw.write(val.rate);
        try jw.endObject();
        return;
    }
    if (T == components.Collider) {
        try jw.beginObject();
        switch (val.shape) {
            .circle => |r| {
                try jw.objectField("shape");
                try jw.write("circle");
                try jw.objectField("radius");
                try jw.write(r);
            },
            .rect => |he| {
                try jw.objectField("shape");
                try jw.write("rect");
                try jw.objectField("half_extents");
                try jw.write(he);
            },
        }
        try jw.endObject();
        return;
    }
    if (T == components.Motion) {
        try jw.beginObject();
        try jw.objectField("kind");
        try jw.write(@tagName(val.path));
        switch (val.path) {
            .static => |p| {
                try jw.objectField("pos");
                try jw.write(p);
            },
            .patrol => |pat| {
                try jw.objectField("origin");
                try jw.write(pat.origin);
                try jw.objectField("delta");
                try jw.write(pat.delta);
                try jw.objectField("freq_hz");
                try jw.write(pat.freq_hz);
                try jw.objectField("phase");
                try jw.write(pat.phase);
            },
            .orbit => |orb| {
                try jw.objectField("center");
                try jw.write(orb.center);
                try jw.objectField("radius");
                try jw.write(orb.radius);
                try jw.objectField("angular_vel");
                try jw.write(orb.angular_vel);
                try jw.objectField("phase");
                try jw.write(orb.phase);
            },
        }
        try jw.endObject();
        return;
    }
    try jw.write(val);
}
