-- Installed only into the acceptance fixtures, never into shipping presets.
local id = SMODS.current_mod.id
local fastQuit = os.getenv("CUSTOS_TEST_SAVE_QUIT") == "1"
if fastQuit then
    G.SETTINGS.skip_splash = "Yes"
    G.SETTINGS.tutorial_complete = true
end
print("CUSTOS_LOADED", id, love.filesystem.getSaveDirectory(), require("lovely").mod_dir)
local update = Game.update
local state, elapsed = "menu", 0
local last_report = 0
function Game:update(dt)
    update(self, dt)
    elapsed = elapsed + dt
    if state ~= "done" and love.timer.getTime() - last_report > 3 then
        last_report=love.timer.getTime()
        print("CUSTOS_STATE",state,G.STAGE,G.STATE,elapsed,dt,G.SETTINGS.paused)
    end
    if state == "menu" and G.STAGE == G.STAGES.MAIN_MENU and G.STATE == G.STATES.MENU and elapsed > 1 then
        print("CUSTOS_MENU", id)
        local slot = tostring(G.SETTINGS.profile) .. "/save.jkr"
        local bytes = get_compressed(slot)
        if bytes then
            local saved = STR_UNPACK(bytes)
            assert(saved.GAME.custos_probe == id)
            G.FUNCS.start_run(nil, {savetext = saved})
            state = "resuming"
        else
            G.SETTINGS.tutorial_complete=true
            G.FUNCS.start_run(nil, {stake = 1})
            state = "starting"
        end
        elapsed = 0
    elseif (state == "resuming" or state == "starting") and G.STAGE == G.STAGES.RUN and elapsed > 3 then
        if state == "resuming" then
            assert(G.GAME.custos_probe == id)
            print("CUSTOS_RESUMED", id, G.GAME.pseudorandom.seed)
            state = "done"
            if fastQuit then love.event.quit() end
        else
            G.GAME.custos_probe = id
            save_run()
            state = "saving"
            if fastQuit then
                print("CUSTOS_QUEUED", id, G.GAME.pseudorandom.seed)
                state = "done"
                love.event.quit()
            end
        end
    elseif state == "saving" then
        local bytes = get_compressed(tostring(G.SETTINGS.profile) .. "/save.jkr")
        if bytes and STR_UNPACK(bytes).GAME.custos_probe == id then
            print("CUSTOS_SAVED", id, G.GAME.pseudorandom.seed)
            state = "done"
        end
    end
end
