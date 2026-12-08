-- UIKit runs on the same main thread as the iOS LÖVE event loop.
local function makeImpact()
    local ffi = require('ffi')
    ffi.cdef[[
        void *objc_getClass(const char *);
        void *sel_registerName(const char *);
        void objc_msgSend(void);
    ]]
    local objc = ffi.load('libobjc.A.dylib')
    local send = objc.objc_msgSend
    local object = ffi.cast('void *(*)(void *, void *)', send)
    local withStyle = ffi.cast('void *(*)(void *, void *, long)', send)
    local invoke = ffi.cast('void (*)(void *, void *)', send)
    local class = objc.objc_getClass('UIImpactFeedbackGenerator')
    assert(class ~= nil, 'UIImpactFeedbackGenerator unavailable')
    local generators = {}
    local fire = objc.sel_registerName('impactOccurred')
    for level = 1, 3 do
        local instance = object(class, objc.sel_registerName('alloc'))
        generators[level] = withStyle(instance, objc.sel_registerName('initWithStyle:'), level - 1)
        assert(generators[level] ~= nil)
    end
    return function(level) invoke(generators[level], fire) end
end
local ready, impact = pcall(makeImpact)
if ready then
    print('[Custos] UIKit impact feedback ready')
else
    print('[Custos] UIKit impact unavailable: ' .. tostring(impact))
    impact = function() love.system.vibrate(0.025) end
end
return function(level)
    if os.getenv("CUSTOS_HAPTICS") ~= "0" then impact(level) end
end
