--[[
   Mama by MooreaTV moorea@ymail.com (c) 2019-2026 All rights reserved
   Licensed under LGPLv3 - No Warranty
   (contact the author if you need a different license)

   Mama: MooreaTv's/minimal yet Awesome Multiboxing Assistant (name inspired by Jamba)

   Get this addon binary release using curse/twitch client or on wowinterface
   The source of the addon resides on https://github.com/mooreatv/MAMA-multiboxing

   Releases detail/changes are on https://github.com/mooreatv/MAMA-multiboxing/releases
   ]] --
-- Trade: opening a trade with a team member puts the mats their professions use in the trade window (cloth to the
-- tailor, ore to the miner, dusts to the enchanter...), unless we use them too (see GivesTo; the "Mama: give mats"
-- button gives those anyway). With the tradeAll option, trades with the lead get everything tradable instead. The trade
-- itself is still accepted by hand.
local _, MF = ...

local P = MF.PROF
local TRADE_SLOTS = 6 -- the 7th trade slot is "will not be traded"

-- Item class / subclass numbers (Enum.ItemTradeGoodsSubclass doesn't exist on Forever).
local CONSUMABLE, TRADEGOODS, RECIPE, WEAPON, ARMOR = 0, 7, 9, 2, 4
local SCROLL = 4 -- consumable subclass
local PARTS, EXPLOSIVES, DEVICES, CLOTH, LEATHER, METAL_STONE, COOKING, HERB = 1, 2, 3, 5, 6, 7, 8, 9

-- Ores share Metal & Stone with bars and stones: they go to the miner to smelt.
local ORES = {
  [2770] = true, -- Copper
  [2771] = true, -- Tin
  [2775] = true, -- Silver
  [2772] = true, -- Iron
  [2776] = true, -- Gold
  [3858] = true, -- Mithril
  [7911] = true, -- Truesilver
  [10620] = true, -- Thorium
  [11370] = true, -- Dark Iron
  [18562] = true -- Elementium
}

-- What disenchanting gives. The Enchanting subclass also has what enchanters make (oils, rods...): those stay put.
local ENCHANTING_MATS = {
  [10940] = true, -- Strange Dust
  [11083] = true, -- Soul Dust
  [11137] = true, -- Vision Dust
  [11176] = true, -- Dream Dust
  [16204] = true, -- Illusion Dust
  [10938] = true, -- Lesser Magic Essence
  [10939] = true, -- Greater Magic Essence
  [10998] = true, -- Lesser Astral Essence
  [11082] = true, -- Greater Astral Essence
  [11134] = true, -- Lesser Mystic Essence
  [11135] = true, -- Greater Mystic Essence
  [11174] = true, -- Lesser Nether Essence
  [11175] = true, -- Greater Nether Essence
  [16202] = true, -- Lesser Eternal Essence
  [16203] = true, -- Greater Eternal Essence
  [10978] = true, -- Small Glimmering Shard
  [11084] = true, -- Large Glimmering Shard
  [11138] = true, -- Small Glowing Shard
  [11139] = true, -- Large Glowing Shard
  [11177] = true, -- Small Radiant Shard
  [11178] = true, -- Large Radiant Shard
  [14343] = true, -- Small Brilliant Shard
  [14344] = true, -- Large Brilliant Shard
  [20725] = true -- Nexus Crystal
}

-- Greens that can't be disenchanted: the wands enchanters make.
local NO_DISENCHANT = {
  [11287] = true, -- Lesser Magic Wand
  [11288] = true, -- Greater Magic Wand
  [11289] = true, -- Lesser Mystic Wand
  [11290] = true -- Greater Mystic Wand
}
MF.NO_DISENCHANT = NO_DISENCHANT

-- Recipe subclass -> profession.
local RECIPES = {
  [1] = P.LEATHERWORKING,
  [2] = P.TAILORING,
  [3] = P.ENGINEERING,
  [4] = P.BLACKSMITHING,
  [5] = P.COOKING,
  [6] = P.ALCHEMY,
  [7] = P.FIRST_AID,
  [8] = P.ENCHANTING,
  [9] = P.FISHING
}

local LIGHT_FEATHER = 17056 -- mage reagent: Slow Fall, and Forever's Study (1h cooldown)

-- Light Feathers, and Forever's undeciphered scrolls (consumable, scroll, mage only, Comprehension skill:
-- "Scroll: CWAL"; the classic Scroll of Stamina... share the subclass but not the name).
local function forMages(it)
  return it.id == LIGHT_FEATHER or
           (it.class == CONSUMABLE and it.sub == SCROLL and type(it.name) == "string" and it.name:find("^Scroll: ") ~=
             nil)
end

local function tradeGoods(sub) return function(it) return it.class == TRADEGOODS and it.sub == sub end end

-- key, label, on by default, matcher, receiving professions in priority order (or a function of the item); or
-- class = the receiving class instead of professions.
MF.tradeCategories = {
  {"cloth", "cloth", true, tradeGoods(CLOTH), {P.TAILORING}},
  {"leather", "leather and hides", true, tradeGoods(LEATHER), {P.LEATHERWORKING}}, {
    "ore", "ore", true, function(it) return it.class == TRADEGOODS and it.sub == METAL_STONE and ORES[it.id] end,
    {P.MINING}
  }, {
    "bars", "bars and stones", true,
    function(it) return it.class == TRADEGOODS and it.sub == METAL_STONE and not ORES[it.id] end,
    {P.BLACKSMITHING, P.ENGINEERING}
  }, {"herbs", "herbs", true, tradeGoods(HERB), {P.ALCHEMY}},
  {"enchanting", "dusts, essences and shards", true, function(it) return ENCHANTING_MATS[it.id] end, {P.ENCHANTING}}, {
    "greens", "BoE greens (to disenchant)", true,
    function(it) return (it.class == WEAPON or it.class == ARMOR) and it.quality == 2 and not NO_DISENCHANT[it.id] end,
    {P.ENCHANTING}
  }, {
    "parts", "engineering parts", true,
    function(it) return it.class == TRADEGOODS and (it.sub == PARTS or it.sub == EXPLOSIVES or it.sub == DEVICES) end,
    {P.ENGINEERING}
  }, {"cooking", "raw meat and fish", false, tradeGoods(COOKING), {P.COOKING}}, {
    "recipes", "recipes (any profession)", true, function(it) return it.class == RECIPE and RECIPES[it.sub] end,
    function(it) return {RECIPES[it.sub]} end
  }, {"mage", "light feathers and scrolls for mages", true, forMages, class = "MAGE"}
}

function MF:TradeCategoryOn(key, default)
  local cats = self.db.tradeCats
  local v = cats and cats[key]
  if v == nil and key == "mage" and cats then v = cats.feathers end -- its key until v2.22.0
  if v == nil then return default end
  return v
end

-- The team member (us included) who uses these professions best: the first profession anyone on the team has wins,
-- then the highest rank; ties keep the mats where they are, then go to the lowest slot.
-- members: name -> slot to choose from (default: the whole team).
function MF:BestHolder(profs, members)
  local team = self:TeamProfessions()
  if not members then
    members = {}
    for s, name in pairs(self.db.slots) do members[name] = s end
    members[self.myName] = 0 -- wins ties
  end
  for _, prof in ipairs(profs) do
    local best, bestRank, bestSlot
    for name, slot in pairs(members) do
      local rank = team[name] and team[name][prof]
      if rank and (not best or rank > bestRank or (rank == bestRank and slot < bestSlot)) then
        best, bestRank, bestSlot = name, rank, slot
      end
    end
    if best then return best end
  end
end

-- Whether mats for these professions go to partner. They must have one of them. Automatically: when we don't have any
-- (so bars go to whichever blacksmith or engineer we trade with), or when they are the team's best holder (a better
-- tailor). manual (the button): whenever they have one, e.g. a blacksmith's spare bars to an engineer.
function MF:GivesTo(profs, partner, manual)
  local theirs = self:ProfessionsOf(partner) or {}
  local mine = self:ProfessionsOf(self.myName) or {}
  local theyHave, iHave = false, false
  for _, p in ipairs(profs) do
    theyHave = theyHave or theirs[p] ~= nil
    iHave = iHave or mine[p] ~= nil
  end
  if not theyHave then return false end
  if manual or not iHave then return true end
  return self:BestHolder(profs) == partner
end

-- Bag stacks that should go to partner: list of {bag, slot, count, label}, biggest stacks first.
function MF:MatsFor(partner, manual)
  local list = {}
  local gives = {} -- cache: category key -> GivesTo (recipes vary per item, not cached)
  for bag = 0, self.LAST_BAG do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and not info.isBound and not info.isLocked then
        local _, _, _, _, _, class, sub = C_Item.GetItemInfoInstant(info.itemID)
        local it = {id = info.itemID, class = class, sub = sub, quality = info.quality, name = info.itemName}
        for _, c in ipairs(self.tradeCategories) do
          local key, label, default, match, to = c[1], c[2], c[3], c[4], c[5]
          if self:TradeCategoryOn(key, default) and match(it) then
            local give
            if c.class then -- to that class, unless we are one too (the button gives anyway)
              give = select(2, UnitClass("NPC")) == c.class and (manual or select(2, UnitClass("player")) ~= c.class)
            elseif type(to) == "function" then
              give = self:GivesTo(to(it), partner, manual)
            else
              if gives[key] == nil then gives[key] = self:GivesTo(to, partner, manual) end
              give = gives[key]
            end
            if give then list[#list + 1] = {bag = bag, slot = slot, count = info.stackCount, label = label} end
            break -- first matching category decides
          end
        end
      end
    end
  end
  table.sort(list, function(a, b) return a.count > b.count end)
  return list
end

-- Never part of "everything": what this character needs to keep gathering, crafting or shooting.
local PROJECTILE, QUEST_BOUND = 6, 4 -- item class, bind type
local TOOLS = {
  [2901] = true, -- Mining Pick
  [7005] = true, -- Skinning Knife
  [5956] = true, -- Blacksmith Hammer
  [6219] = true, -- Arclight Spanner
  [6256] = true, -- Fishing Pole
  [4471] = true, -- Flint and Tinder
  [6218] = true, -- Runed Copper Rod
  [6339] = true, -- Runed Silver Rod
  [11130] = true, -- Runed Golden Rod
  [11145] = true, -- Runed Truesilver Rod
  [16207] = true -- Runed Arcanite Rod
}

-- Classes that can use bows, crossbows or guns: they keep their ammo.
local AMMO_CLASSES = {HUNTER = true, WARRIOR = true, ROGUE = true}

-- Every tradable bag stack, for the lead (tradeAll option): the mats they use, then the rest from greys up, biggest
-- stacks first. The rest is only what sells to a vendor: not Healthstones, conjured food and the like.
function MF:EverythingFor(lead)
  local list, seen, rest = self:MatsFor(lead, true), {}, {}
  local keepAmmo = AMMO_CLASSES[select(2, UnitClass("player"))]
  for _, m in ipairs(list) do seen[m.bag * 1000 + m.slot] = true end
  for bag = 0, self.LAST_BAG do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      local id = info and info.itemID
      local class = id and select(6, C_Item.GetItemInfoInstant(id))
      local bind = id and select(14, C_Item.GetItemInfo(id))
      local keep = TOOLS[id or 0] or (class == PROJECTILE and keepAmmo) or bind == QUEST_BOUND or
                     (info and info.hasNoValue)
      if info and not info.isBound and not info.isLocked and not keep and not seen[bag * 1000 + slot] then
        rest[#rest + 1] = {
          bag = bag,
          slot = slot,
          count = info.stackCount,
          quality = info.quality or 0,
          label = "everything else"
        }
      end
    end
  end
  table.sort(rest, function(a, b)
    if a.quality ~= b.quality then return a.quality < b.quality end
    return a.count > b.count
  end)
  for _, m in ipairs(rest) do list[#list + 1] = m end
  return list
end

local partner -- full name of the current trade partner, nil when no trade is open
local waitingFor -- partner whose professions we asked for, to fill once they answer
local waitingManual -- whether that fill was asked with the button (gives the mats we could use too)

-- Puts bag stacks ({bag, slot}) in the free trade slots, in order. Returns the ones put.
local function putInTrade(self, stacks)
  local put, tslot = {}, 1
  for _, m in ipairs(stacks) do
    while tslot <= TRADE_SLOTS and GetTradePlayerItemInfo(tslot) do tslot = tslot + 1 end
    if tslot > TRADE_SLOTS then break end
    ClearCursor()
    C_Container.PickupContainerItem(m.bag, m.slot)
    if not CursorHasItem() then
      self:Debug("couldn't pick up bag %d slot %d", m.bag, m.slot)
    else
      ClickTradeButton(tslot)
      ClearCursor()
      put[#put + 1] = m
    end
  end
  return put
end

function MF:FillTrade(manual)
  if not partner then return end
  if partner == self.myName or not self:SlotOf(partner) then
    if manual then self:Error("%s isn't on the team", tostring(partner)) end
    return
  end
  local everything = not manual and self.db.tradeAll and partner == self:GetLead()
  if not (manual or everything or self.db.autoTrade) then return end
  if not everything and not self:ProfessionsOf(partner) then
    self:Print("asking %s for their professions", partner)
    waitingFor, waitingManual = partner, manual
    self:AskProfessions(partner)
    return
  end
  local mats = everything and self:EverythingFor(partner) or self:MatsFor(partner, manual)
  -- mats we could use too: only the button (or everything) gives them
  local kept = (manual or everything) and 0 or #self:MatsFor(partner, true) - #mats
  if kept > 0 then
    self:Print("keeping %d stacks %s could use as you can too: |cFF99E5FFMama: give mats|r gives them anyway", kept,
               partner)
  end
  if #mats == 0 then
    if manual then self:Print("nothing for %s (%s)", partner, self:ProfessionsText(partner)) end
    return
  end
  local put, labels, seen = putInTrade(self, mats), {}, {}
  for _, m in ipairs(put) do
    if not seen[m.label] then
      seen[m.label] = true
      labels[#labels + 1] = m.label
    end
  end
  local left = #mats - #put
  if #put > 0 then self:Print("trade: %d stacks for %s (%s)", #put, partner, table.concat(labels, ", ")) end
  if left > 0 then self:Print("%d more stacks for %s: trade again after this one", left, partner) end
end

-- The "Mama: vendor items" button: the sell list (and grey) items, e.g. to the team member with the most free bag
-- slots, who sells them at the next merchant (same sell list).
function MF:GiveVendorItems()
  if not partner then return end
  local stacks = self:VendorTradeStacks()
  if #stacks == 0 then
    self:Print("no tradable items to sell (sell list: /mama vendor)")
    return
  end
  local put = putInTrade(self, stacks)
  local left = #stacks - #put
  if #put > 0 then self:Print("trade: %d items to sell for %s", #put, partner) end
  if left > 0 then self:Print("%d more items to sell: trade again after this one", left) end
end

MF:On("TRADE_SHOW", function(self)
  partner = self:FullName("NPC")
  waitingFor = nil
  self:Debug("trade with %s", tostring(partner))
  -- let the trade window settle before putting items in
  if (self.db.autoTrade or self.db.tradeAll) and not self:Disabled() then
    self:After(0.3, function() self:FillTrade(false) end)
  end
end)

MF:On("TRADE_CLOSED", function()
  partner = nil
  waitingFor = nil
end)

MF:Listen("PROFESSIONS", function(self, name)
  if waitingFor and name == waitingFor and partner == name then
    waitingFor = nil
    self:FillTrade(waitingManual)
  end
end)

MF:Listen("LOGIN", function(self)
  local b = CreateFrame("Button", nil, TradeFrame, "UIPanelButtonTemplate")
  b:SetSize(120, 22)
  b:SetPoint("BOTTOMRIGHT", TradeFrame, "TOPRIGHT", 0, 2)
  b:SetText("Mama: give mats")
  b:SetScript("OnClick", function() self:FillTrade(true) end)
  b:SetScript("OnEnter", function(btn)
    GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
    GameTooltip:SetText("Give mats")
    GameTooltip:AddLine(
      "Put the mats this team member's professions use in the trade, including the ones you could " ..
        "use yourself (auto fill keeps those). Categories: Options > Mama-forever > Trade.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", GameTooltip_Hide)
  self.tradeButton = b
  local v = CreateFrame("Button", nil, TradeFrame, "UIPanelButtonTemplate")
  v:SetSize(130, 22)
  v:SetPoint("RIGHT", b, "LEFT", -4, 0)
  v:SetText("Mama: vendor items")
  v:SetScript("OnClick", function() self:GiveVendorItems() end)
  v:SetScript("OnEnter", function(btn)
    GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
    GameTooltip:SetText("Give vendor items")
    GameTooltip:AddLine("Put the items you sell at vendors (sell list and greys, partial stacks last) in the " ..
                          "trade, e.g. for the team member with the most free bag slots to sell them.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  v:SetScript("OnLeave", GameTooltip_Hide)
end)

MF:AddCommand("trade", function(self, rest)
  local key, setting = rest:lower():match("^(%S*)%s*(%S*)$")
  if key == "" or key == "on" or key == "off" then
    if key ~= "" then self:SetOption("autoTrade", key == "on") end
    self:Print("auto fill trades with mats for team members is %s", tostring(self.db.autoTrade))
    return
  end
  if key == "all" then
    self:SetOption("tradeAll", self:ParseOnOff(setting, self.db.tradeAll))
    self:Print("giving everything tradable to the lead is now %s", self.db.tradeAll and "on" or "off")
    return
  end
  if key ~= "list" then
    for _, c in ipairs(self.tradeCategories) do
      if c[1] == key then
        self.db.tradeCats = self.db.tradeCats or {}
        self.db.tradeCats[key] = self:ParseOnOff(setting, self:TradeCategoryOn(key, c[3]))
        self:Fire("OPTION_CHANGED", "tradeCats")
        self:Print("trading %s is now %s", c[2], tostring(self.db.tradeCats[key]))
        return
      end
    end
    self:Error("unknown category %q", key)
  end
  for _, c in ipairs(self.tradeCategories) do
    self:Print("  %s (%s): %s", c[1], c[2], self:TradeCategoryOn(c[1], c[3]) and "on" or "off")
  end
  self:Print("  all (everything tradable, to the lead): %s", self.db.tradeAll and "on" or "off")
end,
              "trade [on|off|list|all [on|off]|<category> [on|off]] - auto fill trades with mats for the team member who uses " ..
                "them (all: everything tradable, when trading with the lead)")
