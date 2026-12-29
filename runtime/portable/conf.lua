-- Only this bootstrap ships in the app. The game is a separate, read-only
-- archive selected by the user or installed by the authenticated Steam client.
local ffi = require("ffi")
ffi.cdef[[
int PHYSFS_mount(const char *file, const char *mount, int append);
int PHYSFS_unmount(const char *file);
int PHYSFS_setWriteDir(const char *dir);
]]
-- The narrow C environment on Windows uses the system code page. PhysFS
-- needs UTF-8 even when Windows is configured for a different locale.
if ffi.os == "Windows" then
    ffi.cdef[[
    unsigned long __stdcall GetEnvironmentVariableW(const unsigned short *, unsigned short *, unsigned long);
    int __stdcall WideCharToMultiByte(unsigned int, unsigned long, const unsigned short *, int, char *, int, const char *, int *);
    ]]
end
local function physPath(key)
    if ffi.os ~= "Windows" then return assert(os.getenv(key)) end
    local name = ffi.new("unsigned short[?]", #key + 1)
    for i = 1, #key do name[i - 1] = key:byte(i) end
    local count = ffi.C.GetEnvironmentVariableW(name, nil, 0)
    assert(count > 1, key)
    local path = ffi.new("unsigned short[?]", count)
    assert(ffi.C.GetEnvironmentVariableW(name, path, count) == count - 1, key)
    local buf = ffi.new("char[?]", count * 4)
    local len = ffi.C.WideCharToMultiByte(65001, 0, path, count - 1, buf, count * 4, nil, nil)
    assert(len > 0, key)
    return ffi.string(buf, len)
end
package.loaded["custos.physPath"] = physPath
local phys = ffi.load(assert(os.getenv("CUSTOS_PHYSFS")))
local source = physPath("CUSTOS_GAME")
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
