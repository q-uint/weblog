const std = @import("std");
const zine = @import("zine");

pub fn build(b: *std.Build) !void {
    var assets: std.ArrayList(zine.BuildAsset) = .empty;

    // Scan content/blog/* for code-deps.json manifests.
    var blog_dir = b.build_root.handle.openDir("content/blog", .{ .iterate = true }) catch |e|
        std.debug.panic("open content/blog: {}", .{e});
    defer blog_dir.close();

    var iter = blog_dir.iterate();
    while (iter.next() catch |e| std.debug.panic("iterate: {}", .{e})) |entry| {
        if (entry.kind != .directory) continue;
        const slug = entry.name;

        // Read code-deps.json if present.
        const json_path = b.fmt("content/blog/{s}/code-deps.json", .{slug});
        const json = b.build_root.handle.readFileAlloc(b.allocator, json_path, 64 * 1024) catch continue;

        const parsed = std.json.parseFromSlice(struct {
            source: []const u8,
            files: []const []const u8,
        }, b.allocator, json, .{}) catch |e|
            std.debug.panic("parse {s}: {}", .{ json_path, e });
        const deps = parsed.value;

        const colon = std.mem.indexOfScalar(u8, deps.source, ':') orelse
            std.debug.panic("{s}: missing ':' in source", .{json_path});
        const prefix = deps.source[0..colon];
        const rest = deps.source[colon + 1 ..];
        const at = std.mem.indexOfScalar(u8, rest, '@') orelse
            std.debug.panic("{s}: missing '@' in source", .{json_path});
        const repo = rest[0..at];
        const commit = rest[at + 1 ..];

        for (deps.files) |file| {
            const url = if (std.mem.eql(u8, prefix, "github"))
                b.fmt("https://raw.githubusercontent.com/{s}/{s}/{s}", .{ repo, commit, file })
            else if (std.mem.eql(u8, prefix, "codeberg"))
                b.fmt("https://codeberg.org/{s}/raw/commit/{s}/{s}", .{ repo, commit, file })
            else if (std.mem.eql(u8, prefix, "gitlab"))
                b.fmt("https://gitlab.com/{s}/-/raw/{s}/{s}", .{ repo, commit, file })
            else
                std.debug.panic("{s}: unknown forge '{s}'", .{ json_path, prefix });

            const basename = std.fs.path.basename(file);
            const name = b.fmt("{s}/{s}", .{ slug, basename });

            const fetch = b.addSystemCommand(&.{ "curl", "-sfL", url, "-o" });
            const output = fetch.addOutputFileArg(basename);

            assets.append(b.allocator, .{ .name = name, .lp = output }) catch
                std.debug.panic("OOM", .{});
        }
    }

    const items = assets.items;

    b.getInstallStep().dependOn(&zine.website(b, .{
        .build_assets = items,
        .zine = .{ .path = null },
    }).step);

    const serve = b.step("serve", "Start the Zine dev server");
    serve.dependOn(&zine.serve(b, .{
        .build_assets = items,
        .zine = .{ .path = null },
    }).step);
}
