local enabled = os.getenv("CUSTOS_HAPTICS") ~= "0"
return function(level)
    if enabled and love.system and love.system.vibrate then
        love.system.vibrate(({0.012, 0.023, 0.035})[level] or 0.015)
    end
end
