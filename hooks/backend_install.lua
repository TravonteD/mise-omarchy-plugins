local cmd = require("cmd")
local file = require("file")
local json = require("json")
local o = require("omarchy")

local function option_true(value)
    return value == true or value == "true"
end

local function validate(stage)
    cmd.exec('omarchy-plugin-validate "$MISE_OMARCHY_STAGE"', {
        env = { MISE_OMARCHY_STAGE = stage },
    })
end

local function plugin_id(stage)
    local manifest = file.join_path(stage, "manifest.json")
    local ok, data = pcall(json.decode, file.read(manifest))
    if not ok or type(data) ~= "table" or type(data.id) ~= "string" then
        error("installed plugin has no manifest id")
    end
    local id = data.id
    if id:find("..", 1, true) or not id:match("^[A-Za-z0-9][A-Za-z0-9._-]*$") then
        error("invalid plugin id in manifest: " .. id)
    end
    return id
end

local function backup_path(dir, id)
    return file.join_path(dir, ".mise-backup-" .. id .. "-" .. os.time())
end

-- Omarchy keeps one checkout per plugin, so older Mise versions must not look installed.
local function prune_other_versions(install_path)
    local parent = install_path:match("^(.*)/[^/]+$")
    if not parent or not file.exists(parent) then
        return
    end
    for _, path in ipairs(file.list(parent)) do
        if path ~= install_path then
            file.remove(path, { recursive = true })
        end
    end
end

function PLUGIN:BackendInstall(ctx)
    local options = ctx.options or {}
    local ref = ctx.version == "latest" and "" or ctx.version
    o.check_ref(ref)

    local source = o.source(ctx.tool, options.url)
    local canonical = o.canonical(source)
    local plugins_dir = o.plugins_dir()
    local enable = option_true(options.enable)

    local existing = o.find_by_origin(plugins_dir, canonical)
    if existing and o.ref_matches(file.join_path(plugins_dir, existing), ref) then
        local dir = file.join_path(plugins_dir, existing)
        o.write_marker(ctx.install_path, {
            source = source,
            canonical = canonical,
            commit = o.head(dir),
            ref = ref,
            target = existing,
        })
        prune_other_versions(ctx.install_path)
        print("Adopted existing plugin " .. existing)
        return {}
    end

    local stage = file.join_path(ctx.download_path, "repo")
    o.clone(source, ref, stage)
    validate(stage)
    local id = plugin_id(stage)
    local commit = o.head(stage)
    local target = file.join_path(plugins_dir, id)
    file.mkdir(plugins_dir)

    local was_enabled = false
    local backup
    if file.exists(target) then
        local stat = file.stat(target)
        if not stat or not stat.is_dir or stat.is_symlink then
            error("plugin target exists and is not a directory: " .. target)
        end
        local origin = o.origin(target)
        if not origin or o.canonical(origin) ~= canonical then
            error("plugin id '" .. id .. "' is already used by another source: " .. target)
        end
        if o.dirty(target) then
            error("plugin has local changes, refusing to replace it: " .. target)
        end
        was_enabled = o.enabled(id)
        backup = backup_path(plugins_dir, id)
        file.move(target, backup)
    end

    local ok, err = pcall(file.move, stage, target)
    if not ok then
        if backup then
            file.move(backup, target)
        end
        error(err)
    end

    o.rescan()
    if enable and not was_enabled then
        local enabled_ok, enabled_err = pcall(o.enable, id)
        if not enabled_ok then
            file.remove(target, { recursive = true })
            if backup then
                file.move(backup, target)
            end
            o.rescan()
            if was_enabled then
                pcall(o.enable, id)
            end
            error(enabled_err)
        end
    end

    if backup then
        file.remove(backup, { recursive = true })
    end
    o.write_marker(ctx.install_path, {
        source = source,
        canonical = canonical,
        commit = commit,
        ref = ref,
        target = id,
    })
    prune_other_versions(ctx.install_path)
    return {}
end
