--[[
   Mama by MooreaTV moorea@ymail.com (c) 2019-2026 All rights reserved
   Licensed under LGPLv3 - No Warranty
   (contact the author if you need a different license)

   Mama: MooreaTv's/minimal yet Awesome Multiboxing Assistant (name inspired by Jamba)

   Get this addon binary release using curse/twitch client or on wowinterface
   The source of the addon resides on https://github.com/mooreatv/MAMA-multiboxing

   Releases detail/changes are on https://github.com/mooreatv/MAMA-multiboxing/releases
   ]] --
-- Mama-forever: multiboxing assistant for WoW Forever (single addon, no libraries).
-- Derived from MoLib + DynamicBoxer + MAMA (LGPLv3).
local addonName, MF = ...
_G.MamaForever = MF

MF.prefix = "|cFF99E5FFMama:|r "
MF.logName, MF.slash = "Mama", "/mama" -- for Bug.lua
-- the packager substitutes the toc's version with the release tag; a source checkout still has the placeholder
local GetMeta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
MF.version = GetMeta(addonName, "Version") or "?"
if MF.version:find("^@") then MF.version = "dev" end
MF.defaults = {
  debug = false,
  macro = true,
  autoSetup = true,
  autoQuest = true,
  autoDialog = true,
  autoGossip = true,
  questSparkle = true,
  autoAccept = true,
  lead = false,
  slot = 0,
  token = false,
  showStatus = true,
  autoShare = true,
  autoAbandon = true,
  autoInvite = true,
  autoRaid = true,
  groupSize = 5, -- groups the team splits in (auto raid off, or merged/split by hand, Team.lua)
  autoFFA = true,
  masterLoot = true,
  leadLast = false, -- master loot: quest items to the lead only once the others have theirs (Loot.lua)
  autoTrade = true,
  tradeAll = false, -- trades with the lead: everything tradable, not only mats (Trade.lua); per character, like slot
  autoRepair = false,
  followWarn = true,
  questWarn = false, -- warn the lead when most of the group accepted a quest this window didn't get (Alerts.lua)
  forwardWhispers = true,
  compact = false,
  identifyOnLogin = true,
  statusScale = 1
}

-- Everything we print (debug included, shown or not) is also kept: last MAX_LOG lines, saved across reloads (see Bug.lua).
local MAX_LOG = 100
local log = {}
MF.log = log

-- Plain text: no colors (item links use "|cnIQ4:" quality colors) and links reduced to their "[Name]".
-- The same line again right away (a key pressed over and over...) only updates the last one's time and "(xN)" count.
local lastMsg, repeats
local function record(msg)
  msg = msg:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1")
  if msg == lastMsg and #log > 0 then
    repeats = repeats + 1
    log[#log] = ("%s %s (x%d)"):format(date("%H:%M:%S"), msg, repeats)
    return
  end
  lastMsg, repeats = msg, 1
  log[#log + 1] = date("%H:%M:%S") .. " " .. msg
  if #log > MAX_LOG then table.remove(log, 1) end
end

function MF:Print(msg, ...)
  if select("#", ...) > 0 then msg = msg:format(...) end
  record(msg)
  print(self.prefix .. msg)
end

-- Print in red, for something the user has to fix.
function MF:Error(msg, ...)
  if select("#", ...) > 0 then msg = msg:format(...) end
  self:Print("|cFFFF4040%s|r", msg)
end

function MF:Debug(msg, ...)
  if select("#", ...) > 0 then msg = msg:format(...) end
  record("[debug] " .. msg)
  if not (self.db and self.db.debug) then return end
  print("|cFF808080Mama debug:|r " .. msg)
end

-- Once the saved variables are loaded, continue the log of the previous session with what was recorded so far.
function MF:LoadLog()
  local saved = MamaForeverSaved.log or {}
  for _, line in ipairs(log) do saved[#saved + 1] = line end
  while #saved > MAX_LOG do table.remove(saved, 1) end
  MamaForeverSaved.log = saved
  MF.log = saved
  log = saved
end

-- An error in our code goes in the log (once per message, with where, for /mama bug: most players have script errors
-- off), then to the game's error handler as usual. The other handlers of the event still run.
local errorsSeen = {}
local function onError(err)
  local msg = tostring(err)
  if not errorsSeen[msg] then
    errorsSeen[msg] = true
    MF:Debug("error: %s; %s", msg, (debugstack(2, 4, 0) or ""):gsub("\n", " | "))
  end
  geterrorhandler()(err)
  return err
end

-- Calls fn(...), errors logged (see onError). Returns whether it worked.
function MF:Call(fn, ...) return (xpcall(fn, onError, ...)) end

-- C_Timer.After with errors logged.
function MF:After(seconds, fn) C_Timer.After(seconds, function() xpcall(fn, onError) end) end

-- Chat text, senders and unit GUIDs can be secret values (in dungeons, chat lockdown): they can't be compared, tested
-- or used as strings.
function MF.IsSecret(v) return issecretvalue ~= nil and issecretvalue(v) end

-- Internal (non-Blizzard) callbacks between modules: a failing one (logged) doesn't stop the others.
local listeners = {}
function MF:Listen(name, fn)
  listeners[name] = listeners[name] or {}
  table.insert(listeners[name], fn)
end

function MF:Fire(name, ...) for _, fn in ipairs(listeners[name] or {}) do xpcall(fn, onError, self, ...) end end

-- Blizzard events: any number of handlers per event, called as fn(MF, ...).
local frame = CreateFrame("Frame")
local handlers = {}
-- first: run before the handlers already registered (they may change what the event's getters return).
function MF:On(event, fn, first)
  if not handlers[event] then
    handlers[event] = {}
    frame:RegisterEvent(event)
  end
  table.insert(handlers[event], first and 1 or #handlers[event] + 1, fn)
end

frame:SetScript("OnEvent",
                function(_, event, ...) for _, fn in ipairs(handlers[event]) do xpcall(fn, onError, MF, ...) end end)

-- Same as On, for team automation that must not happen while this character has Mama turned off.
function MF:OnTeam(event, fn) self:On(event, function(mf, ...) if not mf:Disabled() then fn(mf, ...) end end) end

-- Per character off switch (the saved settings are account wide), for a character that is sometimes part of another
-- team: no addon messages in or out and no team automation; the status window and commands keep working.
function MF:Disabled() return self.db and self.myName and self.db.disabled[self.myName] or false end

function MF:SetDisabled(off)
  if off == self:Disabled() then return end
  self.db.disabled[self.myName] = off or nil
  self:Print(off and "|cFFFF3333disabled|r for %s: no team messages or automation (/mama enable to turn back on)" or
               "enabled again for %s", self.myName)
  self:RefreshStatus()
  if not off then self:Announce(true) end
end

function MF:ToggleDisabled() self:SetDisabled(not self:Disabled()) end

MF:On("ADDON_LOADED", function(self, name)
  if name ~= addonName then return end
  MamaForeverSaved = MamaForeverSaved or {}
  local s = MamaForeverSaved.settings or {}
  MamaForeverSaved.settings = s
  for k, v in pairs(self.defaults) do if s[k] == nil then s[k] = v end end
  s.team = s.team or {} -- set of full names ("First Last") allowed to auto-invite us
  s.slots = s.slots or {} -- slot number -> character full name ("First Last"), learned from the team handshake
  s.disabled = s.disabled or {} -- set of character full names with Mama turned off (see MF:Disabled)
  s.away = s.away or {} -- set of team members' full names doing their own thing for now (see MF:IsAway)
  self.db = s
  self:LoadLog()
end)

-- Which protected function the game blamed us for (its popup doesn't say, and its text isn't in our log).
local function blocked(self, event, addon, func)
  if addon == addonName then self:Debug("%s: %s", event:lower(), tostring(func)) end
end
MF:On("ADDON_ACTION_FORBIDDEN", function(self, ...) blocked(self, "ADDON_ACTION_FORBIDDEN", ...) end)
MF:On("ADDON_ACTION_BLOCKED", function(self, ...) blocked(self, "ADDON_ACTION_BLOCKED", ...) end)

-- Forever's rulesets (Normal, PvP, RP, RP-PvP, Hardcore) are separate worlds: no grouping, whispers, trades or mail
-- between them. "Normal", or the active ones of RP, PvP, Hardcore joined with "-" ("RP-PvP").
local RULESETS = {"RP", "PvP", "Hardcore"}
function MF:Ruleset()
  local active = {}
  for _, r in ipairs(RULESETS) do
    local rule = Enum.GameRule and Enum.GameRule[r .. "Ruleset"]
    if rule and C_GameRules and C_GameRules.IsGameRuleActive(rule) then active[#active + 1] = r end
  end
  return #active > 0 and table.concat(active, "-") or "Normal"
end

-- Saved variables from before rulesets (up to v2.14.2): each character keeps its own team as is (tagged with its ruleset
-- at its next login), even one copied from another ruleset's team when it was created: that copy may work (same team
-- id and secret after /mama s 1 on this ruleset's master), and a useless one only whispers an absent master, as before.
-- The slot history goes to the first ruleset loaded since, the account's last team comes back as characters log in,
-- the rest (gold, bags, professions of the other characters) as they send it.
local function migrate(s, ruleset)
  if s.rulesets then return end
  s.rulesets = {[ruleset] = {history = s.history}}
  s.slotsBy, s.history, s.stats, s.accounts, s.profs = nil, nil, nil, nil, nil
  MF:Debug("pre-ruleset slot history -> %s", ruleset)
end

-- Ruleset of token's team: its master's when that's one of this account's characters (a name belongs to one ruleset),
-- else that of this account's characters holding it; nil when unknown, or held in several rulesets (copies made before
-- rulesets, see migrate).
function MF:TokenRuleset(token)
  local tok = self:ParseToken(token)
  if not tok then return nil end
  local master = self.db.chars[tok.master]
  if master and master.ruleset then return master.ruleset end
  local found
  for _, c in pairs(self.db.chars) do
    if c.token == token and c.ruleset then
      if found and found ~= c.ruleset then return nil end
      found = c.ruleset
    end
  end
  return found
end

MF:On("PLAYER_LOGIN", function(self)
  self.myName = self:FullName("player")
  -- each login or /reload starts with a marker, so it's easy to see where to start copying in /mama bug
  record(("---reload--- %s %s - Mama %s"):format(date("%Y-%m-%d"), tostring(self.myName), self.version))
  -- Team slots, the history of who held which slot and the other characters' info are remembered per ruleset then per
  -- faction (the saved variables are account wide): MF.rs = this ruleset's.
  self.faction = UnitFactionGroup("player") or "Neutral"
  self.ruleset = self:Ruleset()
  self:Debug("ruleset %s, faction %s", self.ruleset, self.faction)
  local s = self.db
  migrate(s, self.ruleset)
  s.rulesets[self.ruleset] = s.rulesets[self.ruleset] or {}
  local rs = s.rulesets[self.ruleset]
  self.rs = rs
  rs.slotsBy = rs.slotsBy or {}
  rs.history = rs.history or {}
  rs.history[self.faction] = rs.history[self.faction] or {}
  -- Each character also remembers its own last team (slot map, slot, token): switching between teams of the same
  -- faction starts from the right one. A character seen for the first time starts from this ruleset's last team.
  -- The ruleset's last team, when it's another one, is still tried after ours (see MF:HistoryCandidates).
  s.chars = s.chars or {}
  local last = rs.slotsBy[self.faction] or {}
  local c = s.chars[self.myName]
  if c then
    s.slot, s.token, s.tokenFaction = c.slot, c.token, c.tokenFaction
    s.tradeAll = c.tradeAll or false
    self.otherTeam = last
  else
    c = {slots = {}}
    for slot, name in pairs(last) do c.slots[slot] = name end
    s.chars[self.myName] = c
    s.slot, s.token, s.tokenFaction = rs.slot or 0, rs.token or false, rs.tokenFaction
    s.tradeAll = rs.tradeAll or false
    self.otherTeam = {}
  end
  c.ruleset = self.ruleset
  rs.slotsBy[self.faction] = c.slots
  s.slots = c.slots
  self:RememberTeam()
  self:Fire("LOGIN")
end)

-- Keeps this character's slot, token and tradeAll option with its team (see PLAYER_LOGIN), and as its ruleset's last team.
function MF:RememberTeam()
  local c = self.db.chars and self.myName and self.db.chars[self.myName]
  if not c then return end
  c.slot, c.token, c.tokenFaction = self.db.slot, self.db.token, self.db.tokenFaction
  self.rs.slot, self.rs.token, self.rs.tokenFaction = c.slot, c.token, c.tokenFaction
  c.tradeAll, self.rs.tradeAll = self.db.tradeAll, self.db.tradeAll
end

-- Names in Forever are "First Last" with a space and no realm part: always treat them as opaque whole strings.
-- On retail (WOW_PROJECT_ID 1) characters can be on other realms: names are always "Name-Realm" there, like the senders of
-- addon messages and whispers, so whispers reach the right character whatever its realm.
local retail = WOW_PROJECT_ID == 1
function MF:FullName(unit)
  if not retail then return GetUnitName(unit, true) end
  local name, realm = UnitFullName(unit)
  if not name then return nil end
  if not realm or realm == "" then realm = GetNormalizedRealmName() end
  return realm and realm ~= "" and (name .. "-" .. realm) or name
end

-- What /follow and /assist take: on retail the realm is left out for characters on our own realm (the full name makes
-- the command fail), kept for the other realms.
function MF:CommandName(name)
  if not (retail and name) then return name end
  local short, realm = name:match("^(.-)%-([^%-]+)$")
  return short and realm == GetNormalizedRealmName() and short or name
end

-- Bags 0 to 4, then the reagent bag (bag 5, Forever and retail).
MF.LAST_BAG = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
MF.REAGENT_BAG = Enum.BagIndex and Enum.BagIndex.ReagentBag

-- Whether the item can go in that bag: general bags take anything, a family bag (herbs, mining, leather...: also
-- reagent bags) what shares a family bit, the generic reagent bag (family 0) any crafting reagent.
function MF:BagFits(bag, itemID)
  local _, family = C_Container.GetContainerNumFreeSlots(bag)
  family = family or 0
  if family ~= 0 then return bit.band(C_Item.GetItemFamily(itemID) or 0, family) ~= 0 end
  if bag ~= self.REAGENT_BAG then return true end
  return select(17, C_Item.GetItemInfo(itemID)) == true
end

-- Unit tokens of the other group members (not including the player).
function MF:GroupUnits()
  local others = {}
  if IsInRaid() then
    for i = 1, GetNumGroupMembers() do
      local unit = "raid" .. i
      if UnitExists(unit) and not UnitIsUnit(unit, "player") then others[#others + 1] = unit end
    end
  elseif IsInGroup() then
    for i = 1, GetNumGroupMembers() - 1 do
      local unit = "party" .. i
      if UnitExists(unit) and not UnitIsUnit(unit, "player") then others[#others + 1] = unit end
    end
  end
  return others
end

-- For commands: the options page shows the change (OPTION_CHANGED, like its checkboxes).
function MF:SetOption(key, value)
  self.db[key] = value
  self:Fire("OPTION_CHANGED", key)
end

function MF:ParseOnOff(arg, current)
  arg = (arg or ""):lower()
  if arg == "on" then return true end
  if arg == "off" then return false end
  return not current
end

-- Message kind letter -> function(MF, sender, rest of payload); modules register theirs (see Comm.lua).
MF.messageHandlers = {}

-- Slash commands: /mama <command> <rest of line>
MF.commands = {}
MF.commandOrder = {}
function MF:AddCommand(name, fn, help)
  self.commands[name] = {fn = fn, help = help}
  table.insert(self.commandOrder, name)
end

-- The commands are listed in the help window (Help.lua), by topic.
SLASH_MAMA1 = "/mama"
SlashCmdList["MAMA"] = function(msg)
  local cmd, rest = (msg or ""):match("^(%S*)%s*(.-)%s*$")
  local c = MF.commands[cmd:lower()]
  if c then
    MF:Call(c.fn, MF, rest)
  elseif cmd == "" then
    MF:ShowHelp()
  else
    MF:Error("unknown command %q: /mama help for the list", cmd)
  end
end

MF:AddCommand("help", function(self) self:ShowHelp() end,
              "help - this window: commands, status window clicks and key bindings (also /mama alone)")
MF:AddCommand("debug", function(self, rest)
  self:SetOption("debug", self:ParseOnOff(rest, self.db.debug))
  self:Print("debug is now %s", tostring(self.db.debug))
end, "debug [on|off] - also show the debug lines in chat (they are always in /mama bug)")
MF:AddCommand("enable", function(self, rest) self:SetDisabled(rest:lower() == "off") end,
              "enable [on|off] - turn Mama on/off for this character (off: no team messages or automation)")
MF:AddCommand("disable", function(self) self:SetDisabled(true) end, "disable - same as enable off")
