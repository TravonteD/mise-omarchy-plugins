local cmd = require("cmd")
local file = require("file")
local json = require("json")

local M = {}

local git_env = {
    GIT_TERMINAL_PROMPT = "0",
    GIT_SSH_COMMAND = "ssh -oBatchMode=yes",
}

local function with(extra)
    local env = {}
    for k, v in pairs(git_env) do
        env[k] = v
    end
    for k, v in pairs(extra or {}) do
        env[k] = v
    end
    return env
end

function M.trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.home()
    local home = os.getenv("HOME")
    if not home or home == "" then
        error("HOME is not set")
    end
    return home
end

function M.plugins_dir()
    return file.join_path(M.home(), ".config", "omarchy", "plugins")
end

function M.canonical(url)
    url = M.trim(url)
    url = url:gsub("^git@([^:]+):", "https://%1/")
    url = url:gsub("^ssh://git@([^/]+)/", "https://%1/")
    url = url:gsub("^git://", "https://")
    url = url:gsub("/+$", "")
    url = url:gsub("%.git$", "")
    return url
end

function M.check_url(url)
    cmd.exec('omarchy-git-url-check "$MISE_OMARCHY_URL"', {
        env = with({ MISE_OMARCHY_URL = url }),
    })
end

function M.check_ref(ref)
    if ref == "" then
        return
    end
    if ref:sub(1, 1) == "-" or ref:find("[%s%c]") or ref:find("..", 1, true) or ref:find("@{", 1, true) then
        error("invalid git ref: " .. ref)
    end
end

function M.source(tool, option_url)
    if option_url ~= nil and option_url ~= "" then
        local url = tostring(option_url)
        M.check_url(url)
        return url
    end
    local owner, repo = tool:match("^([^/]+)/([^/]+)$")
    local function valid(part)
        return part ~= "." and part ~= ".." and part:match("^[A-Za-z0-9_.-]+$") ~= nil
    end
    if not owner or not valid(owner) or not valid(repo) then
        error("expected owner/repo, or an explicit url option for '" .. tool .. "'")
    end
    local url = "https://github.com/" .. owner .. "/" .. repo
    M.check_url(url)
    return url
end

function M.clone(url, ref, dest)
    if file.exists(dest) then
        file.remove(dest, { recursive = true })
    end
    file.mkdir(dest:match("^(.*)/[^/]+$") or ".")
    local env = with({ MISE_OMARCHY_URL = url, MISE_OMARCHY_DEST = dest, MISE_OMARCHY_REF = ref })
    cmd.exec('git clone --quiet -- "$MISE_OMARCHY_URL" "$MISE_OMARCHY_DEST"', { env = env, timeout = 120 })
    if ref ~= "" then
        cmd.exec('git -C "$MISE_OMARCHY_DEST" fetch --quiet origin "$MISE_OMARCHY_REF"', { env = env, timeout = 120 })
        cmd.exec('git -C "$MISE_OMARCHY_DEST" checkout --quiet --detach FETCH_HEAD', { env = env })
    end
end

function M.origin(dir)
    local ok, out = pcall(cmd.exec, 'git -C "$MISE_OMARCHY_DIR" remote get-url origin', {
        env = with({ MISE_OMARCHY_DIR = dir }),
    })
    if not ok then
        return nil
    end
    return M.trim(out)
end

function M.head(dir)
    local ok, out = pcall(cmd.exec, 'git -C "$MISE_OMARCHY_DIR" rev-parse HEAD', {
        env = with({ MISE_OMARCHY_DIR = dir }),
    })
    if not ok then
        return nil
    end
    return M.trim(out)
end

function M.dirty(dir)
    local ok, out = pcall(cmd.exec, 'git -C "$MISE_OMARCHY_DIR" status --porcelain --untracked-files=normal', {
        env = with({ MISE_OMARCHY_DIR = dir }),
    })
    return ok and M.trim(out) ~= ""
end

function M.ref_matches(dir, ref)
    if ref == "" then
        return true
    end
    local head = M.head(dir)
    if not head then
        return false
    end
    local ok, out = pcall(cmd.exec, 'git -C "$MISE_OMARCHY_DIR" rev-parse --verify --quiet "$MISE_OMARCHY_REF^{commit}"', {
        env = with({ MISE_OMARCHY_DIR = dir, MISE_OMARCHY_REF = ref }),
    })
    if ok and M.trim(out) == head then
        return true
    end
    return ref:match("^%x+$") ~= nil and head:sub(1, #ref) == ref
end

function M.marker_path(install_path)
    return file.join_path(install_path, "marker.json")
end

function M.write_marker(install_path, marker)
    file.mkdir(install_path)
    local f = assert(io.open(M.marker_path(install_path), "w"))
    f:write(json.encode(marker))
    f:close()
end

function M.read_marker(install_path)
    local path = M.marker_path(install_path)
    if not file.exists(path) then
        return nil
    end
    local ok, marker = pcall(json.decode, file.read(path))
    if not ok or type(marker) ~= "table" then
        return nil
    end
    return marker
end

function M.find_by_origin(plugins_dir, canonical)
    if not file.exists(plugins_dir) then
        return nil
    end
    local found
    for _, path in ipairs(file.list(plugins_dir)) do
        local name = path:match("([^/]+)$")
        local stat = file.stat(path)
        if name and name:sub(1, 1) ~= "." and stat and stat.is_dir and not stat.is_symlink then
            local origin = M.origin(path)
            if origin and M.canonical(origin) == canonical then
                if found then
                    error("more than one installed plugin has origin " .. canonical)
                end
                found = name
            end
        end
    end
    return found
end

function M.enabled(id)
    local ok, out = pcall(cmd.exec, "omarchy-shell shell listPlugins")
    if not ok then
        return false
    end
    local decoded, list = pcall(json.decode, out)
    if not decoded or type(list) ~= "table" then
        return false
    end
    for _, plugin in ipairs(list) do
        if plugin.id == id and plugin.enabled == true then
            return true
        end
    end
    return false
end

function M.rescan()
    pcall(cmd.exec, "omarchy-shell shell rescanPlugins")
end

function M.enable(id)
    cmd.exec('omarchy-plugin-enable "$MISE_OMARCHY_ID"', {
        env = with({ MISE_OMARCHY_ID = id }),
    })
end

return M
