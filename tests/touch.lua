-- Test-only scenario. The operating system supplies the tap and drag.
local stage, elapsed = 'menu', 0
local update = Game.update
local epoch=os.time()
local function nextStage(s)
    elapsed, stage = 0, s
    print('CUSTOS_TOUCH', s)
end
local function center(node)
    return node:put_focused_cursor()
end
local function publish(name, card, target)
    local x,y=center(card)
    local w,h=love.graphics.getDimensions()
    local tx,ty=0,0
    if target then tx,ty=center(target) end
    local data = string.format('{"epoch":%d,"action":"%s","x":%f,"y":%f,"tx":%f,"ty":%f}',epoch,name,x/w,y/h,tx/w,ty/h)
    love.filesystem.write("touch-targets.json",data)
    print("CUSTOS_TARGET",data)
end
function Game:update(dt)
    update(self,dt)
    elapsed=elapsed+dt
    if stage == 'menu' and G.STATE==G.STATES.MENU and elapsed>1 then
        G.SETTINGS.tutorial_complete=true
        G.FUNCS.start_run(nil,{stake=1,seed='CUSTOSQA'})
        nextStage('blind')
    elseif stage=='blind' and G.blind_select and G.blind_prompt_box and elapsed>3 then
        G.FUNCS.select_blind(G.blind_select_opts.small:get_UIE_by_ID('select_blind_button'))
        nextStage('deal')
    elseif stage=='deal' and G.STATE==G.STATES.SELECTING_HAND and #G.hand.cards>=3 and elapsed>3 then
        nextStage('tap')
        publish('tap',G.hand.cards[2])
    elseif stage=='tap' and #G.hand.highlighted>0 then
        print('CUSTOS_SELECTED',#G.hand.highlighted)
        self.custos_hands = G.GAME.hands_played
        nextStage('play')
        publish('play', G.buttons:get_UIE_by_ID('play_button'))
    elseif stage == 'play' and G.GAME.hands_played > self.custos_hands and G.STATE == G.STATES.SELECTING_HAND then
        print('CUSTOS_HAND_PLAYED', G.GAME.hands_played)
        G.GAME.dollars=100
        G.STATE=G.STATES.SHOP
        G.STATE_COMPLETE=false
        nextStage('shop')
    elseif stage=='shop' and G.shop_jokers and #G.shop_jokers.cards>0 and elapsed>4 then
        self.custos_item=G.shop_jokers.cards[1]
        self.custos_money=G.GAME.dollars
        nextStage('purchase')
        publish('drag',self.custos_item,G.jokers)
    elseif stage=='purchase' and self.custos_item.area~=G.shop_jokers and G.GAME.dollars<self.custos_money then
        print('CUSTOS_PURCHASED',self.custos_money,G.GAME.dollars,self.custos_item.ability.name)
        nextStage('purchased')
        love.filesystem.write('touch-targets.json',string.format('{"epoch":%d,"action":"done"}',epoch))
    end
end
