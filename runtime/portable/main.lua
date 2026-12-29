-- LÖVE has loaded the configuration. Set up the selected instance before
-- running user code, including before starting any save or sound workers.
local ffi, fs = require("ffi"), love.filesystem
local phys = ffi.load(assert(os.getenv("CUSTOS_PHYSFS")))
local physPath = require("custos.physPath")
local source, save = physPath("CUSTOS_GAME"), physPath("CUSTOS_SAVE")
local note = print
local function playing() end

-- The build prepends runtime/quit.lua to this launcher.
local function finish(normal)
    playing(false)
    finishSaves(normal, note)
end

local function start()
    local loader = assert(package.loadlib(assert(os.getenv("CUSTOS_LOVELY")), "luaopen_custos"))
    local compile, mark, log = loader()
    assert(compile and mark and log, "Instance cannot be locked or runtime components do not match")
    note = log
    playing = function(active) if active then mark(1) else mark() end end
    assert(phys.PHYSFS_mount(source, nil, 0) ~= 0, "Cannot mount game archive")
    assert(phys.PHYSFS_mount(save, nil, 0) ~= 0, "Cannot mount save folder")
    assert(phys.PHYSFS_setWriteDir(save) ~= 0, "Cannot write to save folder")
    fs.getSource = function() return source end
    fs.getSaveDirectory = function() return save end
    local load = fs.load
    function fs.load(path, ...)
        if type(path) == "string" and path:sub(-4) == ".lua" then
            local code, err = fs.read(path)
            if not code then return nil, err end
            return compile(code, "@" .. path)
        end
        return load(path, ...)
    end
    -- Let built-in modules and Lovely preloads resolve first. Match LÖVE's
    -- default module search for game scripts loaded via require().
    table.insert(package.loaders, 2, function(name)
        local key = name:gsub("%.", "/")
        for template in fs.getRequirePath():gmatch("[^;]+") do
            local file = template:gsub("%?", function() return key end)
            if fs.getInfo(file, "file") then return assert(fs.load(file)) end
        end
        return "\n\tno Custos Lua module " .. name
    end)
    observeSaves()
    assert(fs.load("main.lua"))()
    if love.system.getOS() == "Android" and type(create_UIBox_main_menu_buttons) == "function" then
        local menu = create_UIBox_main_menu_buttons
        function create_UIBox_main_menu_buttons(...)
            G.F_QUIT_BUTTON = true
            return menu(...)
        end
    end
end
local ok, err = xpcall(start, debug.traceback)
if not ok then note(err); finish(); error(err, 0) end

local run, handle = love.run, love.errorhandler or love.errhand
function love.run(...)
    local step = run(...)
    if type(step) ~= "function" then finish(true); return step end
    local nextReport = 0
    return function(...)
        local result, arg = step(...)
        if result then
            finish(true)
        elseif love.timer.getTime() >= nextReport then
            playing(true)
            nextReport = love.timer.getTime() + 2
        end
        return result, arg
    end
end
function love.errorhandler(message)
    finish()
    note(debug.traceback(tostring(message), 2))
    if handle then return handle(message) end
end
note("Custos: runtime initialized")
