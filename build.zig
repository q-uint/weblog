const std = @import("std");
const zine = @import("zine");
const c = @import("zpars").combinators;

// Captured fields borrow the input passed to parse(), so callers must keep those bytes alive.
const grammar = struct {
    fn until(comptime stops: []const u8) type {
        return c.Capture(c.Many(c.NoneOf(stops), .{}));
    }

    const spaces = c.Many(c.ByteLiteral(' '), .{});

    const Source = struct { prefix: []const u8, repo: []const u8, commit: []const u8 };
    const source = c.Map(c.Seq(.{
        until(":"), c.ByteLiteral(':'),
        until("@"), c.ByteLiteral('@'),
        until(""),
    }), struct {
        fn f(t: anytype) Source {
            return .{ .prefix = t[0], .repo = t[2], .commit = t[4] };
        }
    }.f);

    // []($code.buildAsset('<slug>/<basename>').language('<x>').lines(<start>,<end>))
    const Directive = struct { slug: []const u8, basename: []const u8, start: []const u8, end: []const u8 };
    const directive = c.Map(c.Seq(.{
        c.Literal("[]($code.buildAsset('"),
        until("/"),
        c.ByteLiteral('/'),
        until("'"),
        c.Literal("').language('"),
        until("'"),
        c.Literal("').lines("),
        spaces,
        until(", "),
        spaces,
        c.ByteLiteral(','),
        spaces,
        until(") "),
        spaces,
        c.ByteLiteral(')'),
    }), struct {
        fn f(t: anytype) Directive {
            return .{ .slug = t[1], .basename = t[3], .start = t[8], .end = t[12] };
        }
    }.f);

    const title = c.Map(c.Seq(.{
        c.Literal(".title = \""),
        until("\""),
        c.ByteLiteral('"'),
    }), struct {
        fn f(t: anytype) []const u8 {
            return t[1];
        }
    }.f);
};

const Post = struct {
    prefix: []const u8,
    repo: []const u8,
    commit: []const u8,
    files: []const []const u8,
};

// std.Build.pathFromRoot was removed; reconstruct an absolute path under the build root.
fn pathFromRoot(b: *std.Build, sub_path: []const u8) []u8 {
    return b.pathResolve(&.{ b.root.root_dir.path orelse ".", sub_path });
}

fn forgeRawUrl(b: *std.Build, prefix: []const u8, repo: []const u8, commit: []const u8, file: []const u8) []const u8 {
    if (std.mem.eql(u8, prefix, "github"))
        return b.fmt("https://raw.githubusercontent.com/{s}/{s}/{s}", .{ repo, commit, file });
    if (std.mem.eql(u8, prefix, "codeberg"))
        return b.fmt("https://codeberg.org/{s}/raw/commit/{s}/{s}", .{ repo, commit, file });
    if (std.mem.eql(u8, prefix, "gitlab"))
        return b.fmt("https://gitlab.com/{s}/-/raw/{s}/{s}", .{ repo, commit, file });
    std.debug.panic("unknown forge '{s}'", .{prefix});
}

fn forgeBlobUrl(b: *std.Build, prefix: []const u8, repo: []const u8, commit: []const u8, file: []const u8, start: []const u8, end: []const u8) []const u8 {
    if (std.mem.eql(u8, prefix, "github"))
        return b.fmt("https://github.com/{s}/blob/{s}/{s}#L{s}-L{s}", .{ repo, commit, file, start, end });
    if (std.mem.eql(u8, prefix, "codeberg"))
        return b.fmt("https://codeberg.org/{s}/src/commit/{s}/{s}#L{s}-L{s}", .{ repo, commit, file, start, end });
    if (std.mem.eql(u8, prefix, "gitlab")) // gitlab anchor is #L<a>-<b>, no second L
        return b.fmt("https://gitlab.com/{s}/-/blob/{s}/{s}#L{s}-{s}", .{ repo, commit, file, start, end });
    std.debug.panic("unknown forge '{s}'", .{prefix});
}

pub fn build(b: *std.Build) !void {
    const io = b.graph.io;
    var assets: std.ArrayList(zine.BuildAsset) = .empty;
    var posts: std.StringHashMap(Post) = .init(b.allocator);

    var blog_dir = b.root.root_dir.handle.openDir(io, "content/blog", .{ .iterate = true }) catch |e|
        std.debug.panic("open content/blog: {}", .{e});
    defer blog_dir.close(io);

    var iter = blog_dir.iterate();
    while (iter.next(io) catch |e| std.debug.panic("iterate: {}", .{e})) |entry| {
        if (entry.kind != .directory) continue;
        const slug = b.dupe(entry.name);

        const json_path = b.fmt("content/blog/{s}/code-deps.json", .{slug});
        const json = b.root.root_dir.handle.readFileAlloc(io, json_path, b.allocator, .unlimited) catch continue;

        const parsed = std.json.parseFromSlice(struct {
            source: []const u8,
            files: []const []const u8,
        }, b.allocator, json, .{}) catch |e|
            std.debug.panic("parse {s}: {}", .{ json_path, e });
        const deps = parsed.value;

        const src = grammar.source.parse(deps.source) orelse
            std.debug.panic("{s}: malformed source '{s}' (want prefix:repo@commit)", .{ json_path, deps.source });
        const prefix = src.value.prefix;
        const repo = src.value.repo;
        const commit = src.value.commit;

        posts.put(slug, .{
            .prefix = prefix,
            .repo = repo,
            .commit = commit,
            .files = deps.files,
        }) catch std.debug.panic("OOM", .{});

        for (deps.files) |file| {
            const url = forgeRawUrl(b, prefix, repo, commit, file);

            const cache_rel = b.fmt(".snippet-cache/{s}/{s}", .{ commit, file });

            b.root.root_dir.handle.access(io, cache_rel, .{}) catch {
                const cache_dir = std.fs.path.dirname(cache_rel).?;
                b.root.root_dir.handle.createDirPath(io, cache_dir) catch |e|
                    std.debug.panic("createDirPath {s}: {}", .{ cache_dir, e });

                std.debug.print("fetching {s}\n", .{url});
                const result = std.process.run(b.allocator, io, .{
                    .argv = &.{ "curl", "-sfL", url, "-o", cache_rel },
                    .cwd = .{ .dir = b.root.root_dir.handle },
                }) catch |e| std.debug.panic("curl {s}: {}", .{ url, e });
                if (result.term != .exited or result.term.exited != 0)
                    std.debug.panic("curl {s} failed: {s}", .{ url, result.stderr });
            };

            const basename = std.fs.path.basename(file);
            const name = b.fmt("{s}/{s}", .{ slug, basename });

            assets.append(b.allocator, .{ .name = name, .lp = b.path(cache_rel) }) catch
                std.debug.panic("OOM", .{});
        }
    }

    populateContentCache(b, &posts);

    const items = assets.items;

    // Per-post og.png is required by base.shtml; generate it before Zine runs
    // so a new/renamed post can't fail the build with a missing-asset error.
    const og_posts = b.step("og-posts", "Render content/blog/*/og.png from each post's title");
    const og_posts_update = addOgPostsSteps(b, og_posts) catch |e| std.debug.panic("og-posts: {}", .{e});

    // Zine refuses to write to a non-empty output dir, so wipe zig-out first.
    // (Cheaper than passing --force, which leaves stale files from removed pages.)
    const clean_out = b.addSystemCommand(&.{ "rm", "-rf" });
    clean_out.addDirectoryArg(b.path("zig-out"));

    const drafts = b.option(bool, "drafts", "Include draft pages") orelse false;

    const website_run = zine.website(b, .{
        .build_assets = items,
        .zine = .source,
    });
    if (drafts) website_run.addArg("--drafts");
    const zine_step = &website_run.step;
    zine_step.dependOn(&clean_out.step);
    zine_step.dependOn(&og_posts_update.step);
    b.getInstallStep().dependOn(zine_step);

    const serve = b.step("serve", "Start the Zine dev server");
    const serve_run = zine.serve(b, .{
        .build_assets = items,
        .zine = .source,
    });
    if (drafts) serve_run.addArg("--drafts");
    const serve_step = &serve_run.step;
    serve_step.dependOn(&og_posts_update.step);
    serve.dependOn(serve_step);

    // Pango on macOS defaults to the CoreText backend, which ignores
    // FONTCONFIG_FILE. Force the FreeType+fontconfig backend so the
    // local SpaceGrotesk-*.ttf gets picked up.
    const fc_dir = "assets/og";
    const fc_file = pathFromRoot(b, "assets/og/fonts.conf");

    // cwd is assets/og (so fontconfig finds fonts.conf's relative font paths);
    // the ../ on the SVG/PNG args climbs back up to assets/.
    const og = b.step("og", "Render assets/og.png from assets/og.svg");
    const og_run = b.addSystemCommand(&.{
        "rsvg-convert", "-w", "1200", "-h", "630", "../og.svg", "-o", "../og.png",
    });
    og_run.setCwd(b.path(fc_dir));
    og_run.setEnvironmentVariable("PANGOCAIRO_BACKEND", "fc");
    og_run.setEnvironmentVariable("FONTCONFIG_FILE", fc_file);
    og.dependOn(&og_run.step);

    const favicon = b.step("favicon", "Render assets/apple-touch-icon.png from assets/favicon.svg");
    const favicon_run = b.addSystemCommand(&.{
        "rsvg-convert",       "-w", "180",                         "-h", "180", "--background-color=white",
        "assets/favicon.svg", "-o", "assets/apple-touch-icon.png",
    });
    favicon.dependOn(&favicon_run.step);
}

fn addOgPostsSteps(b: *std.Build, og_posts: *std.Build.Step) !*std.Build.Step.UpdateSourceFiles {
    const io = b.graph.io;
    const template = try b.root.root_dir.handle.readFileAlloc(io, "assets/og/post-template.svg", b.allocator, .unlimited);
    const fc_file = pathFromRoot(b, "assets/og/fonts.conf");

    // One UpdateSourceFiles step collects all per-post PNGs and copies them
    // into content/blog/<slug>/og.png after rsvg-convert has rendered them.
    const update = b.addUpdateSourceFiles();
    og_posts.dependOn(&update.step);

    var blog_dir = try b.root.root_dir.handle.openDir(io, "content/blog", .{ .iterate = true });
    defer blog_dir.close(io);

    var iter = blog_dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        const slug = b.dupe(entry.name);

        const smd_path = b.fmt("content/blog/{s}/index.smd", .{slug});
        const smd_bytes = b.root.root_dir.handle.readFileAlloc(io, smd_path, b.allocator, .unlimited) catch |e|
            std.debug.panic("read {s}: {}", .{ smd_path, e });

        const title_at = std.mem.indexOf(u8, smd_bytes, ".title = \"") orelse
            std.debug.panic("{s}: no .title field", .{smd_path});
        const title_parsed = grammar.title.parse(smd_bytes[title_at..]) orelse
            std.debug.panic("{s}: unterminated title", .{smd_path});
        const title = title_parsed.value;

        const tspans = try renderTitleTspans(b.allocator, title);
        const svg = try std.mem.replaceOwned(u8, b.allocator, template, "{{TITLE_TSPANS}}", tspans);

        // Write the SVG to the build cache. addWriteFiles hashes content,
        // so identical SVGs across runs reuse the same cache entry.
        const wf = b.addWriteFiles();
        const svg_lp = wf.add(b.fmt("og-{s}.svg", .{slug}), svg);

        // rsvg-convert writes its PNG to the build cache via addOutputFileArg.
        // Zig hashes (command line + input file) — same SVG → cached PNG reused,
        // rsvg-convert is skipped on subsequent runs.
        const render = b.addSystemCommand(&.{ "rsvg-convert", "-w", "1200", "-h", "630" });
        render.addFileArg(svg_lp);
        render.addArg("-o");
        const png_lp = render.addOutputFileArg("og.png");
        render.setEnvironmentVariable("PANGOCAIRO_BACKEND", "fc");
        render.setEnvironmentVariable("FONTCONFIG_FILE", fc_file);

        update.addCopyFileToSource(png_lp, b.fmt("content/blog/{s}/og.png", .{slug}));
        // The content cache is snapshotted at configure time, before this step
        // runs, so also drop the PNG straight into it; Zine reads og.png from
        // .content-cache, not content. Keeps a cold build from missing the asset.
        update.addCopyFileToSource(png_lp, b.fmt(".content-cache/blog/{s}/og.png", .{slug}));
    }

    return update;
}

fn xmlEscape(gpa: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |ch| switch (ch) {
        '&' => try out.appendSlice(gpa, "&amp;"),
        '<' => try out.appendSlice(gpa, "&lt;"),
        '>' => try out.appendSlice(gpa, "&gt;"),
        '"' => try out.appendSlice(gpa, "&quot;"),
        '\'' => try out.appendSlice(gpa, "&apos;"),
        else => try out.append(gpa, ch),
    };
    return out.toOwnedSlice(gpa);
}

fn midCodepointOffset(s: []const u8, n: usize) usize {
    var view = std.unicode.Utf8View.init(s) catch return @min(n, s.len);
    var it = view.iterator();
    var count: usize = 0;
    while (count < n) : (count += 1) {
        if (it.nextCodepointSlice() == null) break;
    }
    return it.i;
}

// Wraps the title to fit the OG card. Renders one <tspan> per line, vertically
// centered around the parent <text>'s y. Threshold and dy values are tuned to
// font-size 80 in Space Grotesk Bold (~0.45 char width / size, line height 96).
fn renderTitleTspans(gpa: std.mem.Allocator, title: []const u8) ![]const u8 {
    const max_chars_per_line = 28;
    const escaped = try xmlEscape(gpa, title);

    const char_len = std.unicode.utf8CountCodepoints(escaped) catch escaped.len;
    if (char_len <= max_chars_per_line) {
        return std.fmt.allocPrint(gpa, "<tspan x=\"80\">{s}</tspan>", .{escaped});
    }

    // mid is on a codepoint boundary; spaces are single-byte, so a split index is always valid.
    const mid = midCodepointOffset(escaped, char_len / 2);
    var split: ?usize = null;
    var off: usize = 0;
    while (off < escaped.len) : (off += 1) {
        if (mid + off < escaped.len and escaped[mid + off] == ' ') {
            split = mid + off;
            break;
        }
        if (off <= mid and escaped[mid - off] == ' ') {
            split = mid - off;
            break;
        }
    }

    if (split) |s| {
        return std.fmt.allocPrint(
            gpa,
            "<tspan x=\"80\" dy=\"-48\">{s}</tspan><tspan x=\"80\" dy=\"96\">{s}</tspan>",
            .{ escaped[0..s], escaped[s + 1 ..] },
        );
    }

    // Single very long word: fall back to one line and let it overflow.
    return std.fmt.allocPrint(gpa, "<tspan x=\"80\">{s}</tspan>", .{escaped});
}

fn populateContentCache(b: *std.Build, posts: *std.StringHashMap(Post)) void {
    const io = b.graph.io;
    b.root.root_dir.handle.createDirPath(io, ".content-cache") catch |e|
        std.debug.panic("createDirPath .content-cache: {}", .{e});

    var content_dir = b.root.root_dir.handle.openDir(io, "content", .{ .iterate = true }) catch |e|
        std.debug.panic("open content: {}", .{e});
    defer content_dir.close(io);

    var walker = content_dir.walk(b.allocator) catch |e|
        std.debug.panic("walk content: {}", .{e});
    defer walker.deinit();

    while (walker.next(io) catch |e| std.debug.panic("walk next: {}", .{e})) |entry| {
        if (entry.kind != .file) continue;

        const dst = b.fmt(".content-cache/{s}", .{entry.path});
        const src = b.fmt("content/{s}", .{entry.path});

        if (std.fs.path.dirname(dst)) |d|
            b.root.root_dir.handle.createDirPath(io, d) catch |e|
                std.debug.panic("createDirPath {s}: {}", .{ d, e });

        if (std.mem.endsWith(u8, entry.path, ".smd")) {
            const src_bytes = b.root.root_dir.handle.readFileAlloc(io, src, b.allocator, .unlimited) catch |e|
                std.debug.panic("read {s}: {}", .{ src, e });
            const out_bytes = rewriteSmd(b, src_bytes, posts);
            writeIfChanged(b, dst, out_bytes);
        } else {
            copyIfStale(b, src, dst);
        }
    }
}

fn writeIfChanged(b: *std.Build, dst: []const u8, data: []const u8) void {
    const io = b.graph.io;
    if (b.root.root_dir.handle.readFileAlloc(io, dst, b.allocator, .unlimited)) |existing| {
        if (std.mem.eql(u8, existing, data)) return;
    } else |_| {}

    b.root.root_dir.handle.writeFile(io, .{ .sub_path = dst, .data = data }) catch |e|
        std.debug.panic("write {s}: {}", .{ dst, e });
}

fn copyIfStale(b: *std.Build, src: []const u8, dst: []const u8) void {
    const io = b.graph.io;
    _ = b.root.root_dir.handle.updateFile(io, src, b.root.root_dir.handle, dst, .{}) catch |e|
        std.debug.panic("copy {s} -> {s}: {}", .{ src, dst, e });
}

fn rewriteSmd(b: *std.Build, input: []const u8, posts: *std.StringHashMap(Post)) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const marker = "[]($code.buildAsset('";

    var i: usize = 0;
    while (std.mem.indexOfPos(u8, input, i, marker)) |idx| {
        out.appendSlice(b.allocator, input[i..idx]) catch std.debug.panic("OOM", .{});
        out.append(b.allocator, '[') catch std.debug.panic("OOM", .{});

        const d = (grammar.directive.parse(input[idx..]) orelse
            std.debug.panic("rewriteSmd: malformed directive at {d}", .{idx})).value;

        const post = posts.get(d.slug) orelse
            std.debug.panic("rewriteSmd: no code-deps.json for slug {s}", .{d.slug});

        var file_path: ?[]const u8 = null;
        for (post.files) |f| {
            if (std.mem.eql(u8, std.fs.path.basename(f), d.basename)) {
                file_path = f;
                break;
            }
        }
        const fp = file_path orelse
            std.debug.panic("rewriteSmd: {s} not in code-deps.json files for {s}", .{ d.basename, d.slug });

        const url = forgeBlobUrl(b, post.prefix, post.repo, post.commit, fp, d.start, d.end);

        out.appendSlice(b.allocator, b.fmt(
            "<a href=\"{s}\">{s}:{s}-{s}</a>",
            .{ url, d.basename, d.start, d.end },
        )) catch std.debug.panic("OOM", .{});

        i = idx + 1; // resume at the original "]" so the directive itself is preserved
    }
    out.appendSlice(b.allocator, input[i..]) catch std.debug.panic("OOM", .{});
    return out.items;
}
