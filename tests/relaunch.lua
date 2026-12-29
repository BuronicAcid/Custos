-- Simulator fixture. Exercise the same callback as the game's Quit button.
local marker = SMODS.current_mod.id
G.SETTINGS.tutorial_complete = true
G.SETTINGS.skip_splash = "Yes"
local started = love.timer.getTime()
local update = Game.update
local exiting = false
function Game:update(dt)
    update(self, dt)
    if exiting or love.timer.getTime() - started < 3 or G.STAGE ~= G.STAGES.MAIN_MENU or G.STATE ~= G.STATES.MENU then return end
    exiting = true
    print("CUSTOS_RELAUNCH_MENU", marker)
    G.SAVE_MANAGER.channel:push({type = "save_run", profile_num = "quit-test", save_table = marker})
    G.FUNCS.quit()
end
