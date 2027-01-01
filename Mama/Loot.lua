--[[
   Mama by MooreaTV moorea@ymail.com (c) 2019-2026 All rights reserved
   Licensed under LGPLv3 - No Warranty
   (contact the author if you need a different license)

   Mama: MooreaTv's/minimal yet Awesome Multiboxing Assistant (name inspired by Jamba)

   Get this addon binary release using curse/twitch client or on wowinterface
   The source of the addon resides on https://github.com/mooreatv/MAMA-multiboxing

   Releases detail/changes are on https://github.com/mooreatv/MAMA-multiboxing/releases
   ]] --
-- Loot: master loot auto distribution (masterLoot option; with it the full team's automatic loot method is master
-- loot by the lead instead of free for all, see UpdateLoot in Team.lua). When the method becomes master loot (set by
-- us or picked in the group menu), the leader lowers the threshold to greys once. The master looter's window then
-- gives each item to the team member who uses it: quest items to who still needs them (QuestItemRecipient), mats and
-- recipes to the best profession holder (trade categories), armor to the classes that wear that type, weapons to
-- the classes that can use them (taking turns),
-- greens nobody uses to the enchanter, the rest (greys, sell list...) where the same item stacks (the looter's partial
-- stacks, else who got that item last while they have room and still hold some), else to the most free bag slots. BoP
-- items wait in a picker, suggestion first: there may be other candidates, or the enchanter should disenchant it.
-- So do quest items when no one who needs them has bag room.
-- Clicking an item in the loot window shows the picker too (when the client doesn't show its own candidate list).
local _, MF = ...

local MASTER = Enum.LootMethod.Masterlooter
local ARMOR, WEAPON, QUEST_CLASS = 4, 2, 12
local BOP, QUEST = 1, 4 -- C_Item.GetItemInfo bindType
local POOR = 0
local MAX_CANDIDATES = 40
local GIVE_DELAY = 0.4 -- between automatic gives (the game refused some given 0.15s apart on a first opening)

local ARMOR_NAMES = {[1] = "cloth", [2] = "leather", [3] = "mail", [4] = "plate"}

-- Best armor type of a class at a level: mail at 40 for hunters and shamans, plate at 40 for warriors and paladins.
local function bestArmor(class, level)
  if class == "MAGE" or class == "PRIEST" or class == "WARLOCK" then return 1 end
  if class == "DRUID" or class == "ROGUE" then return 2 end
  if class == "HUNTER" or class == "SHAMAN" then return level >= 40 and 3 or 2 end
  if class == "WARRIOR" or class == "PALADIN" then return level >= 40 and 4 or 3 end
end

local function set(...)
  local t = {}
  for _, v in ipairs({...}) do t[v] = true end
  return t
end

-- Shields and relics (armor subclasses).
local CLASS_ARMOR = {
  [6] = set("WARRIOR", "PALADIN", "SHAMAN"), -- shield
  [7] = set("PALADIN"), -- libram
  [8] = set("DRUID"), -- idol
  [9] = set("SHAMAN") -- totem
}

-- Weapon subclass -> classes that can learn it.
local WEAPONS = {
  [0] = set("WARRIOR", "PALADIN", "HUNTER", "SHAMAN"), -- one handed axe
  [1] = set("WARRIOR", "PALADIN", "HUNTER", "SHAMAN"), -- two handed axe
  [2] = set("WARRIOR", "HUNTER", "ROGUE"), -- bow
  [3] = set("WARRIOR", "HUNTER", "ROGUE"), -- gun
  [4] = set("WARRIOR", "PALADIN", "ROGUE", "PRIEST", "SHAMAN", "DRUID"), -- one handed mace
  [5] = set("WARRIOR", "PALADIN", "SHAMAN", "DRUID"), -- two handed mace
  [6] = set("WARRIOR", "PALADIN", "HUNTER"), -- polearm
  [7] = set("WARRIOR", "PALADIN", "HUNTER", "ROGUE", "MAGE", "WARLOCK"), -- one handed sword
  [8] = set("WARRIOR", "PALADIN", "HUNTER"), -- two handed sword
  [10] = set("WARRIOR", "HUNTER", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID"), -- staff
  [13] = set("WARRIOR", "HUNTER", "ROGUE", "SHAMAN", "DRUID"), -- fist
  [15] = set("WARRIOR", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID"), -- dagger
  [16] = set("WARRIOR", "HUNTER", "ROGUE"), -- thrown
  [18] = set("WARRIOR", "HUNTER", "ROGUE"), -- crossbow
  [19] = set("PRIEST", "MAGE", "WARLOCK") -- wand
}

-- 2: made for this class (its best armor type, its shield or relic), 1: can use it (weapons, lighter armor), 0: can't,
-- nil: not equipment, or anyone can use it (rings, cloaks...).
local function fit(it, class, level)
  if it.class == WEAPON then
    local classes = WEAPONS[it.sub]
    if not classes then return nil end
    return classes[class] and 1 or 0
  end
  if it.class ~= ARMOR or it.equipLoc == "INVTYPE_CLOAK" then return nil end
  if CLASS_ARMOR[it.sub] then return CLASS_ARMOR[it.sub][class] and 2 or 0 end
  if not ARMOR_NAMES[it.sub] then return nil end
  local best = bestArmor(class, math.max(level, it.minLevel or 0)) -- BoE for later: who will wear it then
  if not best then return nil end
  if it.sub == best then return 2 end
  return it.sub < best and 1 or 0
end

local function fitText(it, f)
  if f == 2 then return ARMOR_NAMES[it.sub] and ("wears " .. ARMOR_NAMES[it.sub]) or "class item" end
  if f == 1 then return "can use" end
  if f == 0 then return "can't use" end
end

-- Loot window slot -> {link, name, id, class, sub, equipLoc, quality, minLevel, bindType (nil: not cached), quest}.
local function slotItem(slot)
  if GetLootSlotType(slot) ~= Enum.LootSlotType.Item then return end
  local link = GetLootSlotLink(slot)
  if not link then return end
  local _, name, quantity, _, quality, _, isQuestItem = GetLootSlotInfo(slot)
  local id, _, _, equipLoc, _, class, sub = C_Item.GetItemInfoInstant(link)
  local _, _, _, _, minLevel, _, _, maxStack, _, _, price, _, _, bindType = C_Item.GetItemInfo(link)
  if not bindType then C_Item.RequestLoadItemDataByID(id) end
  return {
    slot = slot,
    source = GetLootSourceInfo and (GetLootSourceInfo(slot)) or nil, -- the corpse's GUID
    link = link,
    name = name,
    count = quantity or 1,
    id = id,
    class = class,
    sub = sub,
    equipLoc = equipLoc,
    quality = quality or 1,
    minLevel = minLevel,
    maxStack = maxStack,
    bindType = bindType,
    price = price,
    quest = isQuestItem or bindType == QUEST or class == QUEST_CLASS
  }
end

-- Candidate names may be just the first name: look them up both ways.
local function unitsByName(self)
  local byName = {}
  local function add(u)
    local full = self:FullName(u)
    if not full then return end
    byName[full] = u
    local first = UnitName(u)
    if first and not byName[first] then byName[first] = u end
  end
  add("player")
  for _, u in ipairs(self:GroupUnits()) do add(u) end
  return byName
end

-- Who can receive the item in this loot slot: {index, name, unit, class, level, slot (nil: not on the team)}.
local function candidates(self, lootSlot)
  local byName, list = unitsByName(self), {}
  if not GetMasterLootCandidate then
    self:Error("no GetMasterLootCandidate on this client")
    return list
  end
  for i = 1, MAX_CANDIDATES do
    local c = GetMasterLootCandidate(lootSlot, i)
    if c then
      local u = byName[c]
      local name = u and self:FullName(u) or c
      local class = u and select(2, UnitClass(u))
      list[#list + 1] = {
        index = i,
        name = name,
        unit = u,
        class = class,
        level = u and UnitLevel(u) or 0,
        slot = self:SlotOf(name)
      }
    end
  end
  return list
end

local reserved = {} -- name -> bag slots the gives queued for this loot will take (their stats don't show it yet)
-- name -> GetTime() of a give that failed on full bags: skipped until their next stats, a minute at most (members
-- without the addon send none)
local noRoom = {}
local NO_ROOM_TIME = 60

local function bagsFull(name) return noRoom[name] and GetTime() - noRoom[name] < NO_ROOM_TIME end

local function freeSlots(self, name)
  if bagsFull(name) then return 0 end
  local s = self:StatsOf(name)
  return s and math.max(s.free - (reserved[name] or 0), 0) or -1
end

local given = {} -- rule key -> name -> items given this session: equal candidates take turns

local function bySlot(a, b) return (a.slot or 99) < (b.slot or 99) end

local function takeTurns(key, list)
  local count = given[key] or {}
  table.sort(list, function(a, b)
    local ca, cb = count[a.name] or 0, count[b.name] or 0
    if ca ~= cb then return ca < cb end
    return bySlot(a, b)
  end)
  return list[1]
end

-- Stacking: no addon messages (nor waiting) to learn what the others hold. We know our own bags; for the others, each
-- item ID remembers who got it last (db.lootKeepers) and how many this session (the room left in that stack).
local stacked = {} -- item ID -> {name, count}: given to the current keeper this session

-- Our bags: room left in the stacks of this item, free slots it can go in (general bags, a family or reagent bag
-- that takes it).
local function ownRoom(it)
  local room, free, maxStack = 0, 0, it.maxStack or 1
  for bag = 0, MF.LAST_BAG do
    if MF:BagFits(bag, it.id) then free = free + (C_Container.GetContainerNumFreeSlots(bag) or 0) end
    for s = 1, C_Container.GetContainerNumSlots(bag) or 0 do
      local info = C_Container.GetContainerItemInfo(bag, s)
      if info and info.itemID == it.id then room = room + math.max(maxStack - info.stackCount, 0) end
    end
  end
  return room, math.max(free - (reserved[MF.myName] or 0), 0)
end

-- Room left in the stack m got this session (0: unknown or full).
local function keptRoom(it, m)
  local s, maxStack = stacked[it.id], it.maxStack or 1
  if not s or s.name ~= m.name then return 0 end
  return (maxStack - s.count % maxStack) % maxStack
end

-- Whether m can take the item: room in a stack of it or a free bag slot (others' unknown bags: yes).
local function hasRoom(self, it, m)
  if bagsFull(m.name) then return false end
  if m.name == self.myName then
    local room, free = ownRoom(it)
    return room >= it.count or free > 0
  end
  return keptRoom(it, m) >= it.count or freeSlots(self, m.name) ~= 0
end

-- Whether m may take the item, i.e. isn't known to be full: we are when our bags (scanned) have no room for it, the
-- others when a give just failed to them for full bags, or when their stats show no free slot for an item that
-- doesn't stack (else they may have a stack of it).
local function mayTake(self, it, m)
  return hasRoom(self, it, m) or (m.name ~= self.myName and not bagsFull(m.name) and (it.maxStack or 1) > 1)
end

-- Who has the most free bag slots (team: the ones that may take it).
local function mostFree(self, team)
  local best
  for _, m in ipairs(team) do
    if not best or freeSlots(self, m.name) > freeSlots(self, best.name) or
      (freeSlots(self, m.name) == freeSlots(self, best.name) and bySlot(m, best)) then best = m end
  end
  return best
end

-- The candidates a quest item can go to (needs: QuestNeeds): room in their bags, or a stack of it to go on.
local function withRoom(self, it, cands, needs)
  local list = {}
  for _, c in ipairs(cands) do
    local w = needs[c.name]
    if hasRoom(self, it, c) or (not bagsFull(c.name) and (it.maxStack or 1) > 1 and w and w.have > 0) then
      list[#list + 1] = c
    end
  end
  return list
end

-- Stackable items: to who got the last ones while that stack has room, then the looter's partial stacks, then who
-- got the last ones while they have a free slot.
local function stackHolder(self, it, team)
  local keeper = self.db.lootKeepers and self.db.lootKeepers[it.id]
  local me, kept
  for _, m in ipairs(team) do
    if m.name == self.myName then me = m end
    if m.name == keeper then kept = m end
  end
  if kept == me then kept = nil end -- our bags are scanned: none left there (traded...) = nothing to stack with
  if kept and keptRoom(it, kept) >= it.count then return kept, "stacks with the last ones" end
  if me then
    local room, free = ownRoom(it)
    if room > 0 and (room >= it.count or free > 0) then return me, "stacks with ours" end
  end
  if kept and hasRoom(self, it, kept) then return kept, "with the last ones" end
end

-- Who got the last ones may trade, sell or bank them all: under master loot, each window tells the group the
-- stackable items no longer in its bags ("K;id,id,..."), and the master looter stops stacking them there.
local bagCounts -- item ID -> count in our bags, nil until the first scan
local gone, goneTimer = {}, false

local function bagItems()
  local counts = {}
  for bag = 0, MF.LAST_BAG do
    for s = 1, C_Container.GetContainerNumSlots(bag) or 0 do
      local info = C_Container.GetContainerItemInfo(bag, s)
      if info and info.itemID then counts[info.itemID] = (counts[info.itemID] or 0) + info.stackCount end
    end
  end
  return counts
end

local function sendGone(self)
  goneTimer = false
  local ids = {}
  for id in pairs(gone) do ids[#ids + 1] = id end
  wipe(gone)
  if C_PartyInfo.GetLootMethod() ~= MASTER or self:IsMasterLooter() then return end
  for i = 1, #ids, 20 do self:SendGroup("K;" .. table.concat(ids, ",", i, math.min(i + 19, #ids))) end
end

MF:OnTeam("BAG_UPDATE_DELAYED", function(self)
  local was = bagCounts
  bagCounts = bagItems()
  if not was or not IsInGroup() then return end
  for id in pairs(was) do
    if not bagCounts[id] and (select(8, C_Item.GetItemInfo(id)) or 2) > 1 then gone[id] = true end
  end
  if next(gone) and not goneTimer then
    goneTimer = true
    C_Timer.After(2, function() sendGone(self) end) -- selling or trading changes the bags in bursts
  end
end)

MF.messageHandlers.K = function(self, sender, rest)
  local keepers = self.db.lootKeepers or {}
  for id in rest:gmatch("%d+") do
    id = tonumber(id)
    if keepers[id] == sender then keepers[id] = nil end
    if stacked[id] and stacked[id].name == sender then stacked[id] = nil end
  end
end

local function canDisenchant(self, it)
  return (it.class == WEAPON or it.class == ARMOR) and it.quality >= 2 and it.quality <= 4 and
           not self.NO_DISENCHANT[it.id] and self:TradeCategoryOn("greens", true)
end

-- The team member (among the candidates) who should get it: candidate, reason, rule key (for taking turns).
function MF:LootRecipient(it, cands)
  local team, members = {}, {}
  for _, c in ipairs(cands) do
    if c.slot then
      team[#team + 1] = c
      members[c.name] = c.slot
    end
  end
  if #team == 0 then return end
  local function named(name) for _, m in ipairs(team) do if m.name == name then return m end end end
  local function firstOf(class, why)
    local of = {}
    for _, m in ipairs(team) do if m.class == class then of[#of + 1] = m end end
    table.sort(of, bySlot)
    for _, m in ipairs(of) do if hasRoom(self, it, m) then return m, why end end
    if of[1] then self:Debug("loot: no %s with room for %s", class, it.link) end
  end
  -- mats and recipes: the best profession holder (as for trades; BoE greens are below); class items (feathers and
  -- scrolls for mages): the first of that class by slot with room, else the usual way
  for _, c in ipairs(self.tradeCategories) do
    local key, label, default, match, to = c[1], c[2], c[3], c[4], c[5]
    if key ~= "greens" and match(it) then
      if not self:TradeCategoryOn(key, default) then break end
      if c.class then
        local m, why = firstOf(c.class, label)
        if m then return m, why end
        break
      end
      local best = named(self:BestHolder(type(to) == "function" and to(it) or to, members))
      if best and hasRoom(self, it, best) then return best, label end
      if best then self:Debug("loot: no room for %s on %s", it.link, best.name) end
      break
    end
  end
  -- equipment: who it's made for, then who can use it (not known full ones, nor below)
  local roomy = {}
  for _, m in ipairs(team) do if mayTake(self, it, m) then roomy[#roomy + 1] = m end end
  local best, bestFit = {}, 0
  for _, m in ipairs(roomy) do
    local f = fit(it, m.class or "", m.level)
    if f and f > 0 then
      if f > bestFit then
        best, bestFit = {m}, f
      elseif f == bestFit then
        best[#best + 1] = m
      end
    end
  end
  if bestFit > 0 then
    local key = ("fit:%d:%d"):format(it.class, it.sub)
    return takeTurns(key, best), fitText(it, bestFit), key
  end
  if canDisenchant(self, it) then
    local enchanter = self:BestHolder({self.PROF.ENCHANTING}, members)
    local m = enchanter and named(enchanter)
    if m and mayTake(self, it, m) then return m, "disenchant" end
  end
  local m, why
  if (it.maxStack or 1) > 1 then m, why = stackHolder(self, it, team) end
  if not m then
    m = mostFree(self, roomy)
    if not m then return end
    local free = freeSlots(self, m.name)
    why = free > 0 and "most bag space" or free == 0 and "no free slot, may stack with theirs" or "bag space unknown"
  end
  local sell = it.quality == POOR or self:VendorList().items[it.id]
  return m, sell and ("to sell, " .. why) or why
end

-- Quest items: who still needs one comes from the quests' party progress (what the quest tracker's tooltip shows:
-- a first name line, then that character's objectives), for the quests in our own log.

-- "Tough Wolf Meat: 3/8", "- 3/8 Tough Wolf Meat" -> "Tough Wolf Meat"
local function objectiveItem(text)
  local name = text:gsub("%s*:?%s*%d+%s*/%s*%d+%s*", "", 1):gsub("^[%s%-]+", ""):gsub("%s+$", "")
  return name ~= "" and name or nil
end

local LINE = Enum.TooltipDataLineType or {}

-- Unit GUIDs and tooltip lines can be secret values (in dungeons): they can't be compared nor used as strings.
local secret = MF.IsSecret

-- Reads quest progress tooltip lines into p (see QuestProgress): a quest title (our own objectives follow), a first
-- name (that party member's objectives follow), objectives ("2/8 Tough Wolf Meat"). quest: the title until a title
-- line. Objectives already in p are kept (they count what this loot gives).
local function readProgress(self, lines, p, quest)
  local who
  for _, line in ipairs(lines or {}) do
    if not secret(line.leftText) and not secret(line.type) then
      local text = (line.leftText or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
      local have, need = text:match("(%d+)%s*/%s*(%d+)")
      local obj = have and objectiveItem(text)
      if line.type ~= nil and line.type == LINE.QuestTitle then
        quest, who = text, self.myName
      elseif not have and p.byName[text] then
        who = self:FullName(p.byName[text])
      elseif obj then
        p.items[obj] = true
        if who then
          quest = quest or "?" -- a member's objectives without a title line
          p.quests[quest] = p.quests[quest] or {}
          local q = p.quests[quest][who] or {}
          p.quests[quest][who] = q
          q[obj] = q[obj] or {have = tonumber(have), need = tonumber(need), quest = q}
        end
      end
    end
  end
end

-- The unit being looted, for its tooltip (it lists the party's progress on its quests, even ours we don't have).
local function lootUnit(slot)
  local guid = GetLootSourceInfo and GetLootSourceInfo(slot)
  if secret(guid) then guid = nil end
  for _, u in ipairs({"softinteract", "mouseover", "target"}) do
    if UnitExists(u) and UnitIsDead(u) then
      local g = UnitGUID(u)
      if not secret(g) and (not guid or g == guid) then return u end
    end
  end
end

-- The group's quest progress (us included), from the party progress of the quests in our log: quests = quest title ->
-- full name -> objective -> {have, need, quest = that name's objectives}; items = objectives seen at all. Kept for a
-- whole loot window, counting what it gives (the next slots may hold the same item, or the quest's other one).
-- Each source on its own: one that fails (logged) doesn't stop the others.
function MF:QuestProgress()
  local p = {quests = {}, items = {}, byName = unitsByName(self)}
  for i = 1, C_QuestLog.GetNumQuestLogEntries() do
    local info = C_QuestLog.GetInfo(i)
    if info and not info.isHeader then
      local ok, err = pcall(function()
        local data = C_TooltipInfo.GetQuestPartyProgress(info.questID, true)
        if data then readProgress(self, data.lines, p, info.title) end
      end)
      if not ok then self:Debug("quest %s progress failed: %s", tostring(info.questID), tostring(err)) end
    end
  end
  return p
end

-- Full name -> {have, need, quest} for the group members on a quest needing this item, not done with it yet: from p
-- (QuestProgress, a new one if nil) and the looted unit's tooltip (it lists the party's progress on its quests, even
-- ours we don't have). Also returns whether any of those has the item at all (if not, we can't know who needs it).
function MF:QuestNeeds(item, slot, p)
  p = p or self:QuestProgress()
  local ok, err = pcall(function()
    local u = lootUnit(slot)
    local data = u and C_TooltipInfo.GetUnit(u)
    self:Debug("quest item %s: looted unit %s", item, tostring(u))
    if not data then return end
    local t = {quests = {}, items = p.items, byName = p.byName}
    readProgress(self, data.lines, t)
    -- only the objectives p doesn't have yet for that member (titles may not match our log's)
    local function has(who, obj) for _, q in pairs(p.quests) do if q[who] and q[who][obj] then return true end end end
    for title, q in pairs(t.quests) do
      for who, objs in pairs(q) do
        for obj, o in pairs(objs) do
          if not has(who, obj) then
            p.quests[title] = p.quests[title] or {}
            local mine = p.quests[title][who] or {}
            p.quests[title][who] = mine
            mine[obj] = {have = o.have, need = o.need, quest = mine}
          end
        end
      end
    end
  end)
  if not ok then self:Debug("quest item %s: looted unit's tooltip failed: %s", item, tostring(err)) end
  local needs = {}
  for _, q in pairs(p.quests) do
    for who, objs in pairs(q) do
      local w = objs[item]
      if w and w.have < w.need and not needs[who] then needs[who] = w end
    end
  end
  return needs, p.items[item] or false
end

-- How much of the quest this objective is part of is done (all its objectives, for that member), 0 to 1.
local function questDone(w)
  local have, need = 0, 0
  for _, o in pairs(w.quest) do
    have = have + math.min(o.have, o.need)
    need = need + o.need
  end
  return need > 0 and have / need or 0
end

-- xp in the current level: ours, the others' from their stats (sent after money/bag changes, turn-ins included).
local function xpOf(self, name)
  if name == self.myName then return UnitXP("player") end
  local s = self:StatsOf(name)
  return s and s.xp or 0
end

-- Furthest behind first (level, then xp), then us (the looter), then slot order.
local function behind(self, a, b)
  if a.level ~= b.level then return a.level < b.level end
  local xa, xb = xpOf(self, a.name), xpOf(self, b.name)
  if xa ~= xb then return xa < xb end
  if a.name == self.myName or b.name == self.myName then return a.name == self.myName end
  return bySlot(a, b)
end

local CLOSE = 0.05 -- of a level's xp: candidates this close to the furthest behind count as level with them

-- The candidate who still needs this quest item and is furthest behind (so they finish the quest first), and the
-- reason; among those about level with them, the one furthest along the quest (all its objectives: one member gets
-- both items of a two item quest, it gets done instead of half done on two). nil: nobody needs it. needs: QuestNeeds.
-- leadLast option: the lead only gets one once no other candidate needs it (#126: so the lead isn't done with
-- an objective before the others; their progress shows in the quest tracker/log tooltips either way); the
-- reason then says the lead was passed over.
function MF:QuestItemRecipient(cands, needs)
  local held = "" -- added to the reason when the lead needs the item too and waits
  if self.db.leadLast then
    local lead = self:GetLead() or self.myName -- GetLead is nil on the group leader's own window (no explicit lead)
    local others, waits = {}, false
    for _, c in ipairs(cands) do
      if needs[c.name] then
        if c.name == lead then
          waits = true
        else
          others[#others + 1] = c
        end
      end
    end
    if waits and #others > 0 then cands, held = others, ", lead last" end
  end
  local last
  for _, c in ipairs(cands) do if needs[c.name] and (not last or behind(self, c, last)) then last = c end end
  if not last then return end
  local scale = UnitXPMax("player") -- the others' xp to level isn't known: ours as the scale
  local best, bestDone, close = nil, 0, 0
  for _, c in ipairs(cands) do
    local w = needs[c.name]
    if w and (c.level - last.level) * scale + xpOf(self, c.name) - xpOf(self, last.name) <= CLOSE * scale then
      close = close + 1
      local done = questDone(w)
      if not best or done > bestDone or (done == bestDone and behind(self, c, best)) then best, bestDone = c, done end
    end
  end
  local w = needs[best.name]
  if close == 1 then return best, ("quest %d/%d, furthest behind%s"):format(w.have, w.need, held) end
  return best, ("quest %d/%d, %d%% done, furthest along%s"):format(w.have, w.need, math.floor(bestDone * 100), held)
end

-- What the picker shows next to each candidate (needs, known: QuestNeeds for a quest item).
local function noteFor(self, it, m, needs, known)
  local parts = {}
  if m.class then
    parts[1] = ("%s %d"):format(LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[m.class] or m.class, m.level)
  end
  if needs then
    local w = needs[m.name]
    parts[#parts + 1] = w and ("quest %d/%d, %d%% done"):format(w.have, w.need, math.floor(questDone(w) * 100)) or
                          (known and "doesn't need it") or "quest progress unknown"
  end
  local f = fit(it, m.class or "", m.level)
  if f then parts[#parts + 1] = fitText(it, f) end
  local profs = self:ProfessionsOf(m.name)
  if profs and profs[self.PROF.ENCHANTING] and canDisenchant(self, it) then
    parts[#parts + 1] = "Enchanting " .. profs[self.PROF.ENCHANTING]
  end
  local free = freeSlots(self, m.name)
  if free >= 0 then parts[#parts + 1] = free .. " free" end
  if not m.slot then parts[#parts + 1] = "not on the team" end
  return table.concat(parts, ", ")
end

function MF:IsMasterLooter()
  local method, partyID, raidID = C_PartyInfo.GetLootMethod()
  if method ~= MASTER then return false end
  if raidID then return UnitIsUnit("raid" .. raidID, "player") end
  return partyID == 0
end

local lootOpen = false
local queue = {} -- automatic gives: {it, m, why, key}
local picks = {} -- items waiting for a click in the picker
local picker -- the picker window, built on first use

-- Quest items that don't stack (heads...) drop once per player on the quest: we only see our own copy, the others
-- have to loot theirs by hand. A guess (nothing in the API tells), good for the usual unique quest drops. Our copy
-- can't be given away: GiveMasterLoot to someone else puts it in our bags anyway.
local function perPlayer(it) return it.quest and it.maxStack == 1 end

-- Quest items that are also normal ones: not bound, and not of the quest class unless a vendor buys them (Okra: quest
-- class, sells for 6 copper). Still worth looting once everybody has enough for the quest.
local function alsoNormal(it)
  return it.bindType and it.bindType ~= BOP and it.bindType ~= QUEST and not perPlayer(it) and
           (it.class ~= QUEST_CLASS or (it.price or 0) > 0)
end

-- Gives the item in slot to candidate m. Our own copy of a per player quest item is looted first: GiveMasterLoot to
-- ourselves left it in the slot without a game error (Geomancy for Curious Young Wizards, 2026-12-01), a click looted it.
-- But a master looted one (Whitestone Oak Lumber, paladin quest, paladin looter, 2026-12-10) stays in the slot on
-- LootSlot (it opens the master loot list) and needs GiveMasterLoot: the next try of the same item uses that.
local lastGiven -- the item of the last give: game errors are its
local function giveSlot(self, it, m)
  lastGiven = it
  if perPlayer(it) and m.name == self.myName and not it.lootSlotTried then
    it.lootSlotTried = true
    self:Debug("loot: looting our own copy of %s (slot %d)", it.link, it.slot)
    LootSlot(it.slot)
  else
    GiveMasterLoot(it.slot, m.index)
  end
end
local reminders = {} -- item name -> names: per player quest items of this loot, who else must loot theirs

-- Who else still needs a per player quest item once m got this copy (needs: QuestNeeds), away members left out.
local function othersNeeding(self, m, needs)
  local names = {}
  for n in pairs(needs or {}) do if n ~= m.name and not self:IsAway(n) then names[#names + 1] = n end end
  table.sort(names)
  return names
end

local showPick
local GIVE_CHECK, GIVE_TRIES = 1.5, 2
-- The game sometimes refuses a drop to some members ("Can't assign item to that player"), for good: a scroll to the
-- mage 9 times over 5 openings of the corpse, an effigy to 3 members; the next member got it, and trading it later
-- worked. Why is unknown (not bag room, range, class or skill). So failed gives are remembered per drop (corpse +
-- item) and the item goes to the next recipient. Full bags aren't remembered that way: emptying them fixes it. A give
-- to a member with full bags fails without any game error on our side (2026-12-06); ours says "Inventory is full.".
local failed = {} -- corpse GUID|item link -> name -> true
local ROOM_ERRORS = {} -- game errors of a give to full bags
for _, k in ipairs({"ERR_LOOT_MASTER_INV_FULL", "ERR_INV_FULL", "ERR_BAG_FULL"}) do
  if _G[k] then ROOM_ERRORS[_G[k]] = true end
end
local lastError -- {msg, t, it}: the last game error while looting, and the item of the give before it

-- The game error of the last give of this item, if any.
local function giveError(it)
  return lastError and lastError.it == it and it.givenAt and lastError.t >= it.givenAt and lastError.msg or nil
end

local function dropKey(it) return (it.source or "?") .. "|" .. it.link end

local function giveFailed(it, name) return failed[dropKey(it)] and failed[dropKey(it)][name] end

-- Who the game refused this drop to, sorted.
local function refusedNames(it)
  local names = {}
  for n in pairs(failed[dropKey(it)] or {}) do names[#names + 1] = n end
  table.sort(names)
  return names
end

-- The candidates minus the ones a give of this item failed to: automatic picks and suggestions skip them.
local function withoutFailed(it, cands)
  local list = {}
  for _, c in ipairs(cands) do if not giveFailed(it, c.name) then list[#list + 1] = c end end
  return list
end

-- Why a give failed, for /mama bug: game error, the item, the recipient's room, the candidates. Returns the error.
local function logFailure(self, it, m, cands)
  local names = {}
  for _, x in ipairs(cands) do names[#names + 1] = x.index .. " " .. x.name end
  local s = self:StatsOf(m.name)
  local err = giveError(it)
  self:Debug("loot: give of %s (slot %d, id %s, class %s/%s, bind %s, quality %s) to %s failed: game error %s; " ..
               "%s free (%d reserved, stats %s old); %s; candidates %s", it.link, it.slot, tostring(it.id),
             tostring(it.class), tostring(it.sub), tostring(it.bindType), tostring(it.quality), m.name, err or "none",
             s and tostring(s.free) or "?", reserved[m.name] or 0, s and self:AgeText(s.t) or "?",
             m.index and "still a candidate" or "no longer a candidate", table.concat(names, ", "))
  return err
end

local give

-- Whether the item left the loot window; if not, gives it again (candidates looked up again; not on full bags), then
-- to the next recipient (quest items, or nobody left: the picker).
local function checkGiven(self, it, m, tries)
  if not lootOpen or GetLootSlotLink(it.slot) ~= it.link then return end
  local c
  local cands = candidates(self, it.slot)
  for _, x in ipairs(cands) do if x.name == m.name then c = x end end
  if c and tries < GIVE_TRIES and not ROOM_ERRORS[giveError(it) or ""] then
    self:Debug("loot: %s still in slot %d, giving it to %s again", it.link, it.slot, m.name)
    it.givenAt = GetTime()
    giveSlot(self, it, c)
    C_Timer.After(GIVE_CHECK, function() self:Call(checkGiven, self, it, c, tries + 1) end)
    return
  end
  local err = logFailure(self, it, c or {name = m.name}, cands)
  it.tried = it.tried or {} -- this loot window's recipients of it: each tried once
  it.tried[m.name] = true
  if not err or ROOM_ERRORS[err] then -- full bags: skipped until their next stats, not for the session
    noRoom[m.name] = GetTime()
  else
    local key = dropKey(it)
    failed[key] = failed[key] or {}
    failed[key][m.name] = true
  end
  self:Print("|cFFFF4040loot: couldn't give|r %s |cFFFF4040to %s (%s)|r", it.link, m.name,
             err or "no game error: bags full?")
  local left, nextM, why = {}, nil, nil
  for _, x in ipairs(withoutFailed(it, cands)) do if not it.tried[x.name] then left[#left + 1] = x end end
  if #left > 0 and (not it.quest or it.noQuest) then nextM, why = self:LootRecipient(it, left) end
  if nextM then
    give(self, it, nextM, why)
    return
  end
  picks[#picks + 1] = it
  if picker and picker:IsShown() and picker.it then
    picker.left:SetText(#picks .. " more after this one")
  else
    showPick(self)
  end
end

give = function(self, it, m, why, key, others)
  if GetLootSlotLink(it.slot) ~= it.link then return false end -- already looted
  local refused = refusedNames(it)
  self:Print("loot: %s%s to %s%s%s", it.link, it.count > 1 and ("x" .. it.count) or "", m.name,
             why and (" (" .. why .. ")") or "",
             #refused > 0 and
               ("; the game refused it to " .. table.concat(refused, ", ") .. ": trade it to them later if needed") or
               "")
  it.givenAt = GetTime()
  giveSlot(self, it, m)
  C_Timer.After(GIVE_CHECK, function() self:Call(checkGiven, self, it, m, 1) end)
  if others and #others > 0 then reminders[it.name] = others end
  if (it.maxStack or 1) > 1 and (not it.quest or it.noQuest) then -- the next ones of this item go to the same stack
    self.db.lootKeepers = self.db.lootKeepers or {}
    self.db.lootKeepers[it.id] = m.name
    local s = stacked[it.id]
    if not s or s.name ~= m.name then
      s = {name = m.name, count = 0}
      stacked[it.id] = s
    end
    s.count = s.count + it.count
  end
  if key then
    given[key] = given[key] or {}
    given[key][m.name] = (given[key][m.name] or 0) + 1
  end
  return true
end

local function giveNext(self)
  local g = table.remove(queue, 1)
  if not g or not lootOpen then return end
  self:Call(give, self, g.it, g.m, g.why, g.key, g.others)
  C_Timer.After(GIVE_DELAY, function() self:Call(giveNext, self) end)
end

-- Gives the automatic items, queues the BoP ones (and the ones not cached after a few tries) for the picker.
function MF:DistributeLoot(tries)
  if not lootOpen then return end
  tries = tries or 0
  local items, uncached = {}, false
  local threshold = GetLootThreshold()
  for slot = 1, GetNumLootItems() do
    local it = slotItem(slot)
    if it and (it.quest or it.quality >= threshold) then
      items[#items + 1] = it
      if not it.bindType and not it.quest then uncached = true end
    end
  end
  if uncached and tries < 3 then
    C_Timer.After(0.3, function() self:Call(self.DistributeLoot, self, tries + 1) end)
    return
  end
  wipe(queue)
  wipe(picks)
  wipe(reserved)
  -- quest items first: they get the last free bag slots, the rest then goes to someone else
  table.sort(items, function(a, b)
    if a.quest ~= b.quest then return a.quest end
    return a.slot < b.slot
  end)
  local function enqueue(g, stacks) -- stacks: goes on a stack of the same item, no new bag slot
    if not stacks then reserved[g.m.name] = (reserved[g.m.name] or 0) + 1 end
    queue[#queue + 1] = g
  end
  local progress -- QuestProgress, counting what we give now
  local function decide(it)
    local all = candidates(self, it.slot)
    local cands = withoutFailed(it, all)
    self:Debug("loot slot %d %s bind %s, %d candidates%s", it.slot, it.link, tostring(it.bindType), #cands,
               #cands < #all and (" (" .. (#all - #cands) .. " skipped: a give failed)") or "")
    if #cands == 0 and #all > 0 then -- every give failed: by hand
      picks[#picks + 1] = it
      return
    end
    if #cands > 0 then
      if it.quest then
        progress = progress or self:QuestProgress()
        local needs, known = self:QuestNeeds(it.name, it.slot, progress)
        local list = {}
        for n, w in pairs(needs) do
          list[#list + 1] = ("%s %d/%d (%d%%)"):format(n, w.have, w.need, math.floor(questDone(w) * 100))
        end
        self:Debug("quest item %s: in our quests %s, needed by %s", it.name, tostring(known),
                   #list > 0 and table.concat(list, ", ") or "nobody")
        local roomy = withRoom(self, it, cands, needs)
        local m, why = self:QuestItemRecipient(roomy, needs)
        local ours = perPlayer(it) and needs[self.myName]
        if ours then -- our own copy (a give to another lands in our bags anyway): the others loot theirs
          m, why = nil, nil
          for _, c in ipairs(roomy) do if c.name == self.myName then m, why = c, "quest, our own copy" end end
        end
        if m then
          local w = needs[m.name]
          local stacks = (it.maxStack or 1) > 1 and w.have > 0
          w.have = w.have + it.count
          local others = perPlayer(it) and othersNeeding(self, m, needs) or nil
          enqueue({it = it, m = m, why = why, others = others}, stacks)
        elseif ours or self:QuestItemRecipient(all, needs) then -- needed, but no bag room or a give failed: by hand
          self:Print("loot: %s is needed for a quest, but by no one with bag room (or the game refused it to them):" ..
                       " assign it by hand", it.link)
          picks[#picks + 1] = it
        elseif not known and perPlayer(it) then -- our copy only: a give lands in our bags anyway, ask
          self:Debug("quest item %s: no quest in our log asks for it, one per player: picker", it.name)
          picks[#picks + 1] = it
        elseif not known or alsoNormal(it) then
          -- turned in elsewhere (Gnomeregan's Grime-Encrusted Object...), or more than the quest needs of a normal
          -- item (Okra...): the usual rules
          local reason = known and "nobody needs it for a quest" or "no quest asks for it"
          it.noQuest = true -- stacks on the same member as any other item
          m, why = self:LootRecipient(it, cands)
          self:Debug("quest item %s: %s (bind %s, class %s, price %s), usual rules: %s", it.name, reason,
                     tostring(it.bindType), tostring(it.class), tostring(it.price),
                     m and (m.name .. ", " .. why) or "nobody")
          if m then
            enqueue({it = it, m = m, why = reason .. ", " .. why}, why:find("stacks") ~= nil)
          else
            picks[#picks + 1] = it
          end
        else
          self:Debug("quest item %s: bind %s, class %s, price %s: only good for the quest", it.name,
                     tostring(it.bindType), tostring(it.class), tostring(it.price))
          self:Print("loot: nobody needs %s for a quest, left in the loot", it.link)
        end
      elseif not it.bindType or it.bindType == BOP then
        picks[#picks + 1] = it
      else
        local m, why, key = self:LootRecipient(it, cands)
        if m then
          enqueue({it = it, m = m, why = why, key = key}, why:find("stacks") ~= nil)
        else
          self:Print("loot: no bag room for %s on the team: assign it by hand", it.link)
          picks[#picks + 1] = it
        end
      end
    end
  end
  for _, it in ipairs(items) do
    local ok, err = pcall(decide, it)
    if not ok then -- one item failing doesn't stop the others: that one waits in the picker
      self:Debug("loot slot %d %s failed: %s", it.slot, it.link, tostring(err))
      picks[#picks + 1] = it
    end
  end
  giveNext(self)
  if #picks > 0 then showPick(self) end
end

-- Autoloot leftovers: when several windows loot the same corpse (per player quest drops under master loot), the
-- game's autoloot sometimes leaves an item there. On the other windows (not the master looter's), once the client or
-- an autoloot addon had its go: loot what is still there and not locked (the master looter's items are), a few tries.
local LEFTOVER_DELAY, LEFTOVER_TRIES = 0.5, 5
local lootSerial = 0 -- per loot window: a closed one's tries stop

local function lootLeftovers(self, serial, tries)
  if not lootOpen or serial ~= lootSerial then return end
  local left = false
  for slot = 1, GetNumLootItems() do
    if LootSlotHasItem(slot) and not select(6, GetLootSlotInfo(slot)) then
      self:Debug("loot: autoloot left %s in slot %d, looting it (try %d)", GetLootSlotLink(slot) or "money", slot, tries)
      LootSlot(slot)
      left = true
    end
  end
  if left and tries < LEFTOVER_TRIES then
    C_Timer.After(LEFTOVER_DELAY, function() self:Call(lootLeftovers, self, serial, tries + 1) end)
  end
end

MF:On("LOOT_OPENED", function(self, autoLoot)
  lootOpen = true
  lootSerial = lootSerial + 1
  if not self.db.masterLoot or self:Disabled() or C_PartyInfo.GetLootMethod() ~= MASTER then return end
  if not self:IsMasterLooter() then
    local serial = lootSerial
    if autoLoot then C_Timer.After(LEFTOVER_DELAY, function() self:Call(lootLeftovers, self, serial, 1) end) end
    return
  end
  if IsModifierKeyDown() then -- this loot by hand (clicking an item still shows the picker)
    self:Debug("modifier held: no automatic loot distribution")
    return
  end
  C_Timer.After(0.1, function() self:Call(self.DistributeLoot, self) end)
end)

-- Why a give didn't happen (bags full, too far...), for /mama bug.
MF:On("UI_ERROR_MESSAGE", function(self, _, msg)
  if lootOpen and not secret(msg) then
    self:Debug("loot: game error %s", tostring(msg))
    lastError = {msg = msg, t = GetTime(), it = lastGiven}
  end
end)

local function lootAlert(self, msg)
  self:Print("|cFFFF4040%s|r", msg)
  RaidNotice_AddMessage(RaidWarningFrame, msg, ChatTypeInfo.RAID_WARNING)
  PlaySound(SOUNDKIT.RAID_WARNING)
end

-- The client's master looter menu (Master Looter / Assign Loot / Request Roll, GroupLootFrame.lua) opens on
-- OPEN_MASTER_LOOT_LIST, also when autoloot "clicks" the items, and stays up after the items were given and the loot
-- window closed. The menu open right after that event is that one (with autoloot it isn't anchored to a loot slot):
-- remembered, and closed with the loot window if it's still the open menu (no other menu is touched).
local lootMenu

local function menuManager()
  local menu = _G.Menu -- the client's menu system
  return menu and menu.GetManager and menu.GetManager()
end

local function closeLootMenu(self)
  local menu = lootMenu
  lootMenu = nil
  if not menu then return end
  local ok, err = pcall(function()
    local manager = menuManager()
    if manager and manager:GetOpenMenu() == menu then
      self:Debug("loot: closing the client's master looter menu")
      menu:Close()
    end
  end)
  if not ok then self:Debug("loot: closing the master looter menu failed: %s", tostring(err)) end
end

MF:On("OPEN_MASTER_LOOT_LIST", function(self)
  C_Timer.After(0, function()
    local manager = menuManager()
    lootMenu = manager and manager:GetOpenMenu() or lootMenu
    self:Debug("loot: master looter menu %s", lootMenu and "open" or "not found")
    if not lootOpen then closeLootMenu(self) end -- opened after the loot window closed
  end)
end)

MF:On("LOOT_CLOSED", function(self)
  closeLootMenu(self)
  lootOpen = false
  wipe(queue)
  wipe(picks)
  wipe(reserved)
  if picker then picker:Hide() end
  -- the corpse is free now: one alert, on the lead's window, listing who must loot their own copy of what
  local parts = {}
  for item, names in pairs(reminders) do parts[#parts + 1] = ("%s: %s"):format(item, table.concat(names, ", ")) end
  wipe(reminders)
  if #parts == 0 then return end
  table.sort(parts)
  local msg = "Loot your copy from the corpse, " .. table.concat(parts, "; ")
  local lead = self:GetLead()
  if lead and lead ~= self.myName and self.roster[lead] then
    self:SendGroup("R;" .. msg:sub(1, 180))
  else
    lootAlert(self, msg)
  end
end)

-- "R;text": the master looter's per player quest item alert, shown by the lead.
MF.messageHandlers.R = function(self, _, rest)
  if rest ~= "" and self:GetLead() == self.myName then lootAlert(self, rest) end
end

MF:Listen("STATS", function(_, name) -- their bags as of now, our gives included
  reserved[name] = nil
  noRoom[name] = nil
end)

MF:On("LOOT_SLOT_CLEARED", function(self, slot)
  if picker and picker:IsShown() and picker.it and picker.it.slot == slot then showPick(self) end
end)

-- An item clicked in the loot window: the picker, unless the client shows its own candidate list.
MF:On("OPEN_MASTER_LOOT_LIST", function(self)
  local slot = LootFrame and LootFrame.selectedSlot
  local it = slot and slotItem(slot)
  if not it then return end
  C_Timer.After(0, function()
    local blizzard = _G.MasterLooterFrame
    self:Debug("master loot list for slot %d, client frame %s", slot,
               blizzard and (blizzard:IsShown() and "shown" or "hidden") or "missing")
    if blizzard and blizzard:IsShown() then return end
    -- already shown: queuing it again made Skip show it again
    if picker and picker:IsShown() and picker.it and picker.it.slot == slot then return end
    for i = #picks, 1, -1 do if picks[i].slot == slot then table.remove(picks, i) end end
    table.insert(picks, 1, it)
    showPick(self)
  end)
end)

-- Picker window

local ROW_H = 22
local WIDTH = 330

local function buildPicker()
  local f = CreateFrame("Frame", "MamaForeverLootPicker", UIParent, "BasicFrameTemplateWithInset")
  f:SetSize(WIDTH, 100)
  f:SetFrameStrata("DIALOG")
  f:EnableMouse(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.title:SetPoint("TOP", 0, -5)
  f.title:SetText("Mama: give loot to")
  local item = CreateFrame("Button", nil, f)
  item:SetHeight(28)
  item:SetPoint("TOPLEFT", 12, -28)
  item:SetPoint("TOPRIGHT", -12, -28)
  item.icon = item:CreateTexture(nil, "ARTWORK")
  item.icon:SetSize(26, 26)
  item.icon:SetPoint("LEFT")
  item.text = item:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  item.text:SetPoint("LEFT", item.icon, "RIGHT", 6, 0)
  item.text:SetPoint("RIGHT")
  item.text:SetJustifyH("LEFT")
  item.text:SetWordWrap(false)
  item:SetScript("OnEnter", function(b)
    if not f.it then return end
    GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
    GameTooltip:SetHyperlink(f.it.link)
    GameTooltip:Show()
  end)
  item:SetScript("OnLeave", GameTooltip_Hide)
  f.item = item
  f.rows = {}
  local skip = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  skip:SetSize(80, 22)
  skip:SetPoint("BOTTOMRIGHT", -12, 10)
  skip:SetText("Skip")
  skip:SetScript("OnClick", function() showPick(MF) end)
  f.skip = skip
  f.left = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.left:SetPoint("BOTTOMLEFT", 14, 16)
  -- the close button: leave the rest in the loot window
  f.CloseButton:SetScript("OnClick", function()
    wipe(picks)
    f:Hide()
  end)
  f:Hide() -- shown at creation: showPick only places a hidden frame (the first one after a login had no position)
  return f
end

local function getRow(f, i)
  if f.rows[i] then return f.rows[i] end
  local r = CreateFrame("Button", nil, f)
  r:SetHeight(ROW_H)
  r:SetPoint("TOPLEFT", f.item, "BOTTOMLEFT", 0, -4 - (i - 1) * ROW_H)
  r:SetPoint("TOPRIGHT", f.item, "BOTTOMRIGHT", 0, -4 - (i - 1) * ROW_H)
  r.name = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  r.name:SetPoint("LEFT", 4, 0)
  r.note = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.note:SetPoint("LEFT", r.name, "RIGHT", 8, 0)
  r.note:SetPoint("RIGHT", -4, 0)
  r.note:SetJustifyH("LEFT")
  r.note:SetWordWrap(false)
  r.mark = r:CreateTexture(nil, "BACKGROUND")
  r.mark:SetAllPoints()
  r.mark:SetColorTexture(0.6, 0.9, 1, 0.15)
  local hl = r:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(1, 1, 1, 0.15)
  f.rows[i] = r
  return r
end

-- Shows the next waiting item (hides the picker when there's none left or the loot window closed).
showPick = function(self)
  picker = picker or buildPicker()
  local f, it = picker, nil
  while #picks > 0 and not it do
    local p = table.remove(picks, 1)
    if lootOpen and GetLootSlotLink(p.slot) == p.link then it = p end
  end
  local cands = it and candidates(self, it.slot) or {}
  if #cands == 0 then
    f.it = nil
    f:Hide()
    return
  end
  f.it = it
  local suggested, why, needs, known
  local ok = withoutFailed(it, cands) -- no suggestion a give already failed to
  if it.quest then
    needs, known = self:QuestNeeds(it.name, it.slot)
    suggested, why = self:QuestItemRecipient(withRoom(self, it, ok, needs), needs)
  end
  if #ok > 0 and (not it.quest or it.noQuest) then suggested, why = self:LootRecipient(it, ok) end
  table.sort(cands, function(a, b)
    if (a == suggested) ~= (b == suggested) then return a == suggested end
    if (a.slot ~= nil) ~= (b.slot ~= nil) then return a.slot ~= nil end
    return bySlot(a, b)
  end)
  f.item.icon:SetTexture(C_Item.GetItemIconByID(it.id))
  f.item.text:SetText(it.link .. (it.count > 1 and (" x" .. it.count) or ""))
  for i, m in ipairs(cands) do
    local r = getRow(f, i)
    local color = m.class and RAID_CLASS_COLORS[m.class]
    r.name:SetText(color and color:WrapTextInColorCode(m.name) or m.name)
    local note = noteFor(self, it, m, needs, known)
    if m == suggested then note = "|cFF99E5FFsuggested: " .. why .. "|r, " .. note end
    if giveFailed(it, m.name) then note = "|cFFFF4040give failed|r, " .. note end
    r.note:SetText(note)
    r.mark:SetShown(m == suggested)
    r:SetScript("OnClick", function()
      give(self, it, m, m == suggested and why or "picked", nil, perPlayer(it) and othersNeeding(self, m, needs) or nil)
      showPick(self)
    end)
    r:Show()
  end
  for i = #cands + 1, #f.rows do f.rows[i]:Hide() end
  f.left:SetText(#picks > 0 and (#picks .. " more after this one") or "")
  f:SetHeight(28 + 28 + 4 + #cands * ROW_H + 42)
  if not f:IsShown() then
    f:ClearAllPoints()
    if LootFrame and LootFrame:IsShown() then
      f:SetPoint("TOPLEFT", LootFrame, "TOPRIGHT", 4, 0)
    else
      f:SetPoint("CENTER", 0, 100)
    end
  end
  f:Show()
end

-- Loot method

-- Leader: when the loot method becomes master loot (picked in the group menu), greys and up, once: a threshold
-- raised again afterwards stays. The menu doesn't offer below uncommon.
local lastMethod -- nil until the first event (login, reload, joining a group): no change then
MF:On("PARTY_LOOT_METHOD_CHANGED", function(self)
  local method = C_PartyInfo.GetLootMethod()
  local was = lastMethod
  lastMethod = method
  if method ~= was then -- whoever changed it (us, the leader's window, the game)
    self:Debug("loot method %s -> %s%s, threshold %d", was and MF.LootMethodName(was) or "-", MF.LootMethodName(method),
               method == MASTER and (" (" .. (self:MasterLooterName() or "?") .. ")") or "", GetLootThreshold())
  end
  if was == nil or method ~= MASTER or was == MASTER then return end
  if not self.db.masterLoot or self:Disabled() or not UnitIsGroupLeader("player") then return end
  if not SetLootThreshold then
    self:Error("can't set the loot threshold on this client")
    return
  end
  C_Timer.After(0.5, function()
    if GetLootThreshold() > POOR then
      self:Print("master loot to %s: greys and up", self:MasterLooterName() or "?")
      SetLootThreshold(POOR)
    end
  end)
end)

MF:Listen("LOGIN", function() lastMethod = IsInGroup() and C_PartyInfo.GetLootMethod() or nil end)

MF:AddCommand("loot", function(self, rest)
  local sub, arg = rest:lower():match("^(%S*)%s*(.-)$")
  if sub == "leadlast" then
    self:SetOption("leadLast", self:ParseOnOff(arg, self.db.leadLast))
    self:Print("master loot quest items to the lead last is %s%s", self.db.leadLast and "on" or "off",
               self.db.leadLast and ": the lead only gets a quest item once nobody else in reach needs it" or "")
    return
  end
  if rest ~= "" then self:SetOption("masterLoot", self:ParseOnOff(rest, self.db.masterLoot)) end
  local method = MF.LootMethodName(C_PartyInfo.GetLootMethod())
  local quality = _G["ITEM_QUALITY" .. GetLootThreshold() .. "_DESC"] or GetLootThreshold()
  self:Print(
    "master loot auto distribution is %s (used the next time the full team gets grouped); loot method now: " ..
      "%s, master looter %s, threshold %s; quest items to the lead last: %s", self.db.masterLoot and "on" or "off",
    tostring(method), self:MasterLooterName() or "-", tostring(quality), self.db.leadLast and "on" or "off")
end, "loot [on|off] - master loot for the full team (off: free for all), the master looter's window gives each " ..
                "item to who uses it (soulbound ones after a click); loot leadlast [on|off] - quest items go to " ..
                "the lead only once the others have theirs")
