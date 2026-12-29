-- Only this bootstrap ships in the app. The game is a separate, read-only
-- archive selected by the user or installed by the authenticated Steam client.
local ffi = require("ffi")
ffi.cdef[[
int PHYSFS_mount(const char *file, const char *mount, int append);
int PHYSFS_unmount(const char *file);
int PHYSFS_setWriteDir(const char *dir);
]]
local phys = ffi.load(assert(os.getenv("CUSTOS_PHYSFS")))
local source = assert(os.getenv("CUSTOS_GAME"))
local fs = love.filesystem
assert(phys.PHYSFS_mount(source, "__custos_game", 1) ~= 0, "Cannot open game")
if fs.getInfo("__custos_game/conf.lua", "file") then
    assert(fs.load("__custos_game/conf.lua"))()
end
assert(phys.PHYSFS_unmount(source) ~= 0, "Cannot finish configuration")
local configure = love.conf
function love.conf(t)
    if configure then configure(t) end
    t.identity = "Custos-" .. assert(os.getenv("CUSTOS_INSTANCE"))
    t.appendidentity = true
    t.console = false
end
