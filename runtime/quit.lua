-- The OS process can exit while a save is still in the worker's queue.
-- Stop the known persistent save worker only after all prior writes finish.
local saveWorkers = {}
local function observeSaves()
    if not love.thread then return end
    local newThread = love.thread.newThread
    function love.thread.newThread(path, ...)
        if path ~= "engine/save_manager.lua" then return newThread(path, ...) end
        local thread = newThread([[
            require("love.filesystem")
            local channel = love.thread.getChannel("save_request")
            local methods = getmetatable(channel).__index
            local demand, done = methods.demand, {}
            function methods:demand(...)
                local value = demand(self, ...)
                if self == channel and value == "Custos:finish-game-worker" then
                    error(done, 0)
                end
                return value
            end
            local run = assert(love.filesystem.load("engine/save_manager.lua"))
            local ok, err = pcall(run, ...)
            if not ok and err ~= done then error(err, 0) end
        ]])
        table.insert(saveWorkers, thread)
        return thread
    end
end

local function drainSaves(note)
    if #saveWorkers == 0 then return end
    local input = love.thread.getChannel("save_request")
    for _, thread in ipairs(saveWorkers) do
        if thread:isRunning() then input:push("Custos:finish-game-worker") end
    end
    local deadline = love.timer.getTime() + 4
    for _, thread in ipairs(saveWorkers) do
        while thread:isRunning() and love.timer.getTime() < deadline do love.timer.sleep(.01) end
        if thread:isRunning() then note("Custos: save worker timed out during exit")
        elseif thread:getError() then note(thread:getError()) end
    end
    saveWorkers = {}
end

-- On a normal quit, the game's final update can enqueue work for a frame
-- that never runs. Forward only requests that were explicitly marked pending.
-- Do not create a new save, resume an ended run, or recalculate a profile.
local function submitPendingWrites()
    local g = rawget(_G, "G")
    if not (g and g.FILE_HANDLER and g.FILE_HANDLER.update_queued and g.ARGS
        and g.SAVE_MANAGER and g.SAVE_MANAGER.channel) then return end
    local flags, data, channel = g.FILE_HANDLER, g.ARGS, g.SAVE_MANAGER.channel
    local slot = g.SETTINGS and g.SETTINGS.profile
    if flags.metrics and data.save_metrics then
        channel:push({type = "save_metrics", save_metrics = data.save_metrics})
    end
    if flags.progress and data.save_progress then
        channel:push({type = "save_progress", save_progress = data.save_progress})
    elseif flags.settings and data.save_settings and slot and g.PROFILES and g.PROFILES[slot] then
        channel:push({type = "save_settings", profile_num = slot,
            save_settings = data.save_settings, save_profile = g.PROFILES[slot]})
    end
    if flags.run and data.save_run and slot then
        channel:push({type = "save_run", profile_num = slot, save_table = data.save_run})
    end
end

local function finishSaves(normal, note)
    if normal then
        local ok, err = pcall(submitPendingWrites)
        if not ok then note("Custos: " .. tostring(err)) end
    end
    drainSaves(note)
end
