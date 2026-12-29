-- Isolated regression fixture, never included in the application presets.
G.SETTINGS.tutorial_complete = true
G.SETTINGS.skip_splash = "Yes"
local update = Game.update
local handled = false
function Game:update(dt)
    update(self, dt)
    if handled or self.STAGE ~= self.STAGES.MAIN_MENU or self.STATE ~= self.STATES.MENU then return end
    handled = true
    local step = tonumber((love.filesystem.read("language-test-step"))) or 1
    local sequence = {"en-us", "zh_CN", "en-us"}
    assert(self.LANG.key == sequence[step], "Unexpected active language " .. self.LANG.key)
    print("CUSTOS_LANGUAGE_MENU", step, self.LANG.key)
    if step == #sequence then
        assert(love.filesystem.remove("language-test-step"))
        assert(love.filesystem.write("language-test-passed", self.LANG.key))
        self.FUNCS.quit()
    else
        assert(love.filesystem.write("language-test-step", tostring(step + 1)))
        self.FUNCS.change_lang({config = {ref_table = self.LANGUAGES[sequence[step + 1]]}})
    end
end
