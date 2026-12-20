--[[
   Mama by MooreaTV moorea@ymail.com (c) 2019-2026 All rights reserved
   Licensed under LGPLv3 - No Warranty
   (contact the author if you need a different license)

   Mama: MooreaTv's/minimal yet Awesome Multiboxing Assistant (name inspired by Jamba)

   Get this addon binary release using curse/twitch client or on wowinterface
   The source of the addon resides on https://github.com/mooreatv/MAMA-multiboxing

   Releases detail/changes are on https://github.com/mooreatv/MAMA-multiboxing/releases
   ]] --
-- Team: who is in the group, who is the lead, which characters are "ours".
local _, MF = ...

MF.roster = {} -- full name -> unit token, for the other group members

-- Highest slot of the team.
function MF:TeamSize()
  local n = 0
  for s in pairs(self.db.slots) do if s > n then n = s end end
  return n
end

-- Groups: "raid" = the whole team in one group (slot 1 invites, raid above 5); "split" = groups of db.groupSize by slot
-- (1..N, N+1..2N...), each invited by its first slot. Auto raid on starts as one raid, off split; merging or splitting
-- (MF:MergeGroups/SplitGroups) sets this character's mode until logout (kept across /reload).
function MF:GroupMode()
  local c = self.myName and self.db.chars and self.db.chars[self.myName]
  return c and c.groupMode or (self.db.autoRaid and "raid" or "split")
end

function MF:SplitMode() return self:GroupMode() == "split" end

local function setGroupMode(self, mode)
  local c = self.db.chars[self.myName]
  c.groupMode, c.groupModeAt = mode, GetServerTime()
  self:Fire("TEAM_CHANGED")
end

MF:On("PLAYER_ENTERING_WORLD", function(self, isInitialLogin)
  local c = isInitialLogin and self.myName and self.db.chars and self.db.chars[self.myName]
  if c then c.groupMode, c.groupModeAt = nil, nil end
end)

-- First and last slot of slot s's group (default: ours): the whole team unless split.
function MF:GroupRange(s)
  s = s or self.db.slot
  if s < 1 or not self:SplitMode() then return 1, self.maxSlot end
  local n = self.db.groupSize
  local lo = math.floor((s - 1) / n) * n + 1
  return lo, lo + n - 1
end

-- Team member of our group (the whole team unless split).
function MF:InMyGroup(name)
  local s = self:SlotOf(name)
  if not s then return false end
  local lo, hi = self:GroupRange()
  return s >= lo and s <= hi
end

-- This window invites its group automatically: slot 1, and when split the first slot of each group.
function MF:IsGroupInviter() return self:Token() ~= nil and self.db.slot > 0 and self.db.slot == self:GroupRange() end

local wasGrouped, lastGroup
function MF:RefreshRoster()
  -- An explicit lead belongs to one group: forget it once we leave (or start out of) a group.
  local grouped = IsInGroup()
  if not grouped and wasGrouped ~= false and self.db.lead then self.db.lead = false end
  wasGrouped = grouped
  wipe(self.roster)
  local leader = UnitIsGroupLeader("player") and self.myName
  for _, u in ipairs(self:GroupUnits()) do
    local n = self:FullName(u)
    if n and n ~= UNKNOWN then self.roster[n] = u end
    if UnitIsGroupLeader(u) then leader = n end
  end
  -- for the log: joining or leaving a group, party <-> raid, new group leader
  local group = grouped and ("%s, leader %s"):format(IsInRaid() and "raid" or "party", tostring(leader)) or "none"
  if group ~= lastGroup then
    lastGroup = group
    self:Debug("group: %s", group)
  end
  self:Fire("TEAM_CHANGED")
end

-- Explicit lead if set, otherwise whoever else leads the group (the master when not grouped). nil when we lead or are
-- alone.
function MF:GetLead()
  -- An explicit lead only counts while it is us, in our current group or in our team (it may be left over from a
  -- previous team); the team case lets the macro follow the lead while not grouped (yet).
  local lead = self.db.lead
  if lead and (lead == self.myName or self.roster[lead] or self:InMyGroup(lead)) then return lead end
  for _, u in ipairs(self:GroupUnits()) do if UnitIsGroupLeader(u) then return self:FullName(u) end end
  -- Not grouped: the master (slot 1, or our group's first slot when split) leads until someone says otherwise.
  local master = not IsInGroup() and self.db.slots[(self:GroupRange())]
  if master and master ~= self.myName then return master end
  return nil
end

function MF:SetLead(name)
  self.db.lead = name or false
  self:Fire("TEAM_CHANGED")
end

for _, ev in ipairs({"GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED", "UNIT_NAME_UPDATE"}) do
  MF:On(ev, function(self) self:RefreshRoster() end)
end
MF:Listen("LOGIN", function(self) self:RefreshRoster() end)

-- Leader: free for all loot (master loot to the lead with the masterLoot option, see Loot.lua) when the whole team
-- first gets grouped, group loot when strangers (characters without a slot) join, back again once they're gone. Only
-- those changes of group make up act, so a loot method picked by hand sticks. Every window tracks them (a reload or a
-- new leader doesn't count as a change).
local FFA = Enum.LootMethod.Freeforall -- what C_PartyInfo.GetLootMethod() returns for free for all
local MASTER = Enum.LootMethod.Masterlooter
local GROUP = Enum.LootMethod.Group
local UNCOMMON = 2
local lootState -- nil (unknown yet), "solo", "partial" (team members only, not all here), "team" or "strangers"
local formed, hadStrangers -- the whole team was grouped / strangers were in the group, since we joined it

function MF.LootMethodName(method)
  for name, value in pairs(Enum.LootMethod) do if value == method then return name end end
  return tostring(method)
end

function MF:MasterLooterName()
  local method, partyID, raidID = C_PartyInfo.GetLootMethod()
  if method ~= MASTER then return end
  if raidID then return self:FullName("raid" .. raidID) end
  if partyID then return partyID == 0 and self.myName or self:FullName("party" .. partyID) end
end

-- The game resets the loot method to group loot when a raid becomes a party (raid of 6 split in groups of 3,
-- 2026-11-11): after a conversion we asked for, master loot or free for all is put back.
local keepLoot -- {method, looter, at} while a conversion we asked for is under way

function MF:ConvertGroup(toRaid, why)
  local method = C_PartyInfo.GetLootMethod()
  self:Debug("converting to a %s (%s), loot %s", toRaid and "raid" or "party", why, MF.LootMethodName(method))
  keepLoot = nil
  if method == MASTER or method == FFA then
    keepLoot = {method = method, looter = self:MasterLooterName(), at = GetTime()}
  end
  if toRaid then
    C_PartyInfo.ConvertToRaid()
  else
    C_PartyInfo.ConvertToParty()
  end
end

MF:On("PARTY_LOOT_METHOD_CHANGED", function(self)
  local keep = keepLoot
  if not keep or GetTime() - keep.at > 5 then return end
  local cur = C_PartyInfo.GetLootMethod()
  if cur == keep.method then return end
  keepLoot = nil
  if cur ~= GROUP or not UnitIsGroupLeader("player") or self:Disabled() then return end
  if keep.method == MASTER then
    local looter = keep.looter and self.roster[keep.looter] and keep.looter or self:GetLead() or self.myName
    self:Print("the game switched to group loot when converting the group: master loot to %s again", looter)
    C_PartyInfo.SetLootMethod(MASTER, looter)
  else
    self:Print("the game switched to group loot when converting the group: free for all again")
    C_PartyInfo.SetLootMethod(FFA)
  end
end)

-- nil while some member's name isn't known yet (cross realm joins show up as Unknown for a moment).
local function groupState(self)
  if not IsInGroup() then return "solo" end
  local n, mates, strangers = GetNumGroupMembers(), 1, false
  for name in pairs(self.roster) do
    if self:SlotOf(name) then
      mates = mates + 1
    else
      strangers = true
    end
  end
  if strangers then return "strangers" end
  if mates < n then return nil end
  local expected = self:TeamSize()
  if expected < 2 then return "partial" end
  -- away members don't hold back a complete team; split in groups: our group's slots only
  local lo, hi = self:GroupRange()
  for s = lo, math.min(hi, expected) do
    local name = self.db.slots[s]
    if not (name and (name == self.myName or self.roster[name] or self:IsAway(name))) then return "partial" end
  end
  return "team"
end

function MF:UpdateLoot()
  local state = groupState(self)
  if not state or state == lootState or self:Disabled() then return end
  local known = lootState ~= nil
  lootState = state
  if state == "solo" then
    formed, hadStrangers = false, false
    return
  end
  local act = known and self.db.autoFFA and UnitIsGroupLeader("player")
  local cur = C_PartyInfo.GetLootMethod()
  if state == "strangers" then
    hadStrangers = true
    if act and (cur == FFA or cur == MASTER) then
      self:Print("strangers in the group, switching to group loot")
      C_PartyInfo.SetLootMethod(GROUP)
      -- no rolls on greys (master loot lowered the threshold); after the method change applies
      self:After(1, function()
        if UnitIsGroupLeader("player") and GetLootThreshold() < UNCOMMON then
          self:Debug("loot threshold %d -> uncommon", GetLootThreshold())
          SetLootThreshold(UNCOMMON)
        end
      end)
    end
  elseif state == "team" then
    local why = formed and "strangers gone" or "team complete"
    if act and (not formed or hadStrangers) and cur ~= (self.db.masterLoot and MASTER or FFA) then
      if self.db.masterLoot then
        local lead = self:GetLead() or self.myName
        -- Loot.lua lowers the threshold to greys
        self:Print("setting master loot to %s (%s); /mama loot off (or /mama options): free for all from the next " ..
                     "time the team gets grouped", lead, why)
        C_PartyInfo.SetLootMethod(MASTER, lead)
      else
        self:Print("setting loot to free for all (%s)", why)
        C_PartyInfo.SetLootMethod(FFA)
      end
    end
    formed, hadStrangers = true, false
  end
end

-- Debounced: rosters change several times in a row, and a new member only gets its slot once its info arrives.
local lootPending
MF:Listen("TEAM_CHANGED", function(self)
  if lootPending then return end
  lootPending = true
  self:After(1, function()
    lootPending = false
    self:UpdateLoot()
  end)
end)

-- Auto-accept invites only from characters we were told are on our team.
MF:OnTeam("PARTY_INVITE_REQUEST", function(self, from)
  if self.db.autoAccept and self.db.team[from] then
    self:Debug("accepting invite from %s", from)
    AcceptGroup()
    StaticPopup_Hide("PARTY_INVITE")
  end
end)

-- Same option: accept resurrections from team members (after the corpse recovery delay, if any: the game's popup
-- keeps its accept button disabled that long).
MF:OnTeam("RESURRECT_REQUEST", function(self, from)
  if not (self.db.autoAccept and from and not self.IsSecret(from) and (self.db.team[from] or self:SlotOf(from))) then
    return
  end
  local delay = GetCorpseRecoveryDelay and GetCorpseRecoveryDelay() or 0
  self:Debug("accepting resurrection from %s%s", from, delay > 0 and (" in %ds"):format(delay) or "")
  self:After(delay, function()
    AcceptResurrect()
    for _, which in ipairs({"RESURRECT", "RESURRECT_NO_SICKNESS", "RESURRECT_NO_TIMER"}) do StaticPopup_Hide(which) end
  end)
end)

-- And summons from team members (not the ones skipping the starting area), once out of combat and able to teleport
-- (the game's popup keeps its accept button disabled until then), while the summon lasts.
MF:OnTeam("CONFIRM_SUMMON", function(self)
  local from = C_SummonInfo.GetSummonConfirmSummoner()
  if not (self.db.autoAccept and from and not self.IsSecret(from)) then return end
  if not (self.db.team[from] or self:SlotOf(from)) then
    self:Debug("summon from %s: not on the team, left to the player", from)
    return
  end
  if C_SummonInfo.IsSummonSkippingStartExperience() then
    self:Debug("summon from %s skips the starting area: left to the player", from)
    return
  end
  local waiting
  local function accept()
    if C_SummonInfo.GetSummonConfirmTimeLeft() <= 0 then return end
    if UnitAffectingCombat("player") or not PlayerCanTeleport() then
      if not waiting then self:Debug("summon from %s: waiting to be out of combat", from) end
      waiting = true
      self:After(1, accept)
      return
    end
    self:Debug("accepting summon from %s to %s", from, C_SummonInfo.GetSummonConfirmAreaName() or "?")
    C_SummonInfo.ConfirmSummon()
    HideSummonConfirmationDialogs()
  end
  accept()
end)

local function sortedTeam(team)
  local names = {}
  for n in pairs(team) do names[#names + 1] = n end
  table.sort(names)
  return names
end

-- When we are the group leader, hand the group lead to `name` (another member of our group).
function MF:PromoteIfLeader(name)
  if UnitIsGroupLeader("player") and name ~= self.myName and self.roster[name] then
    self:Debug("promoting %s to group leader", name)
    C_PartyInfo.PromoteToLeader(self.roster[name])
  end
end

-- Make `name` the lead on every window; whoever is group leader promotes them if needed.
function MF:AnnounceLead(name)
  self:Debug("lead: %s, telling the team", name)
  self:SetLead(name)
  self:SendTeam("L;" .. name)
  if IsInGroup() and not UnitIsGroupLeader("player") and name == self.myName then
    self:Print("asking the team to make us lead")
  end
  self:PromoteIfLeader(name)
end

function MF:MakeMeLead() self:AnnounceLead(self.myName) end

MF.messageHandlers.L = function(self, sender, rest)
  if rest == "" then return end
  self:Print("%s says %s is the lead", sender, rest)
  self:SetLead(rest)
  self:PromoteIfLeader(rest)
end

MF:AddCommand("lead", function(self, rest)
  if rest == "" then
    self:MakeMeLead()
  elseif rest:lower() == "auto" then
    self:SetLead(nil)
  else
    self:AnnounceLead(rest)
  end
  self:Print("lead is %s%s", self:GetLead() or "(none)", self.db.lead and "" or " (follows group leader)")
end, "lead [Full Name|auto] - no name: make this window the lead, the one the other windows assist and follow " ..
                "(best done with the \"Make me lead\" key binding); auto: the group leader is the lead")

MF:AddCommand("team", function(self, rest)
  local sub, arg = rest:match("^(%S*)%s*(.-)$")
  sub = sub:lower()
  local team = self.db.team
  if sub == "add" then
    if arg == "" then
      for n in pairs(self.roster) do team[n] = true end -- no name: add everyone currently grouped with us
    else
      team[arg] = true
    end
  elseif sub == "remove" and arg ~= "" then
    team[arg] = nil
  elseif sub == "clear" then
    wipe(team)
  elseif sub ~= "" and sub ~= "list" then
    self:Print("usage: /mama team [list | add [Full Name] | remove Full Name | clear]")
    return
  end
  local names = sortedTeam(team)
  self:Print("team (%d): %s", #names, table.concat(names, ", "))
end, "team [list|add [name]|remove name|clear] - characters we auto-accept invites and resurrections from")

-- Away: a team member doing its own thing for a while, grouped or not. It keeps its slot, trading, stats and whisper
-- forwarding, but isn't invited, doesn't hold back a complete team, sends no follow alerts and leaves quests and the
-- lead's dialogs alone. Saved, and synced with "X;Name,Name" (every away slot holder, empty for none).
function MF:IsAway(name)
  name = name or self.myName
  return name and self.db.away[name] or false
end

function MF:AwayNames()
  local names = {}
  for _, n in pairs(self.db.slots) do if self.db.away[n] then names[#names + 1] = n end end
  table.sort(names)
  return names
end

local function setAway(self, name, on, by)
  on = on or nil
  if self.db.away[name] == on then return false end
  self.db.away[name] = on
  self:Print("%s%s is %s", by and (by .. " says ") or "", name,
             on and "away (not invited, no follow alerts, quests and dialogs left alone)" or "back")
  return true
end

local function changeAway(self, names, on)
  local changed = false
  for _, n in ipairs(names) do if setAway(self, n, on) then changed = true end end
  if not changed then return end
  self:Fire("TEAM_CHANGED")
  self:SendTeam("X;" .. table.concat(self:AwayNames(), ","))
end

function MF:ToggleAway(name) changeAway(self, {name}, not self:IsAway(name)) end

MF.messageHandlers.X = function(self, sender, rest)
  local list = {}
  for n in rest:gmatch("[^,]+") do list[n] = true end
  local changed = false
  for _, n in pairs(self.db.slots) do if setAway(self, n, list[n], sender) then changed = true end end
  for n in pairs(list) do if setAway(self, n, true, sender) then changed = true end end -- not known to us yet
  if changed then self:Fire("TEAM_CHANGED") end
end

-- "3 4" (slots) or "Full Name".
local function awayTargets(self, rest)
  if not rest:match("^[%d%s]+$") then return {rest} end
  local names = {}
  for d in rest:gmatch("%d+") do
    local n = self.db.slots[tonumber(d)]
    if n then
      names[#names + 1] = n
    else
      self:Print("slot %s is empty", d)
    end
  end
  return names
end

local function printAway(self)
  local names = self:AwayNames()
  self:Print("away: %s", #names > 0 and table.concat(names, ", ") or "(nobody)")
end

MF:AddCommand("away", function(self, rest)
  if rest ~= "" then changeAway(self, awayTargets(self, rest), true) end
  printAway(self)
end, "away [N ...|Full Name] - team member doing its own thing: not invited, no follow alerts, no quest or dialog" ..
                " sync (still trades and forwards whispers); no argument: list")

MF:AddCommand("back", function(self, rest)
  local names
  if rest:lower() == "all" then
    names = {}
    for n in pairs(self.db.away) do names[#names + 1] = n end
  elseif rest ~= "" then
    names = awayTargets(self, rest)
  else
    self:Print("usage: /mama back N ...||Full Name||all") -- "||": "|a" is an escape
    return
  end
  changeAway(self, names, false)
  printAway(self)
end, "back N ...|Full Name|all - away team members are back")

-- Team size set by /mama complete (on every window: Z message), kept with this character's team: slots above it are
-- ignored, so a character still holding the token for a slot of an older or bigger team (same secret) doesn't join
-- again. nil: no limit.
function MF:TeamCap()
  local c = self.myName and self.db.chars and self.db.chars[self.myName]
  return c and c.size
end

function MF:SetTeamCap(n)
  local c = self.db.chars[self.myName]
  if n then n = math.max(n, self.db.slot) end
  if n and n >= self.maxSlot then n = nil end
  if c.size ~= n then self:Debug("team size limit %s -> %s", tostring(c.size), tostring(n)) end
  c.size = n
end

-- Drop the slots above `n` and ignore them from now on (nil: above the highest slot that is actually present, i.e.
-- grouped with us, away, or heard from in another group when split) so a team that is complete stops waiting.
function MF:TrimTeam(n)
  if not n then
    n = 0
    for s, name in pairs(self.db.slots) do
      local present = name == self.myName or self.roster[name] or self:IsAway(name) or
                        (self.online[name] and not self:InMyGroup(name))
      if s > n and present then n = s end
    end
    n = math.max(n, self.db.slot)
  end
  local changed = false
  for s in pairs(self.db.slots) do
    if s > n then
      self.db.slots[s] = nil
      changed = true
    end
  end
  self:SetTeamCap(n)
  if changed then self:Fire("TEAM_CHANGED") end
  return n
end

function MF:TeamComplete(n)
  if n == "off" then
    self:SetTeamCap(nil)
    self:SendTeam("Z;" .. self.maxSlot) -- older versions just trim nothing
    self:Print("team size limit removed, on all windows")
    return
  end
  n = self:TrimTeam(n)
  self:SendTeam("Z;" .. n)
  self:Print("team is complete with %d characters: higher slots are ignored (/mama complete N or off to change it)", n)
end

MF.messageHandlers.Z = function(self, sender, rest)
  local n = tonumber(rest)
  if not n then return end
  if n >= self.maxSlot then
    self:SetTeamCap(nil)
    self:Print("%s removed the team size limit", sender)
    return
  end
  self:TrimTeam(n)
  self:Print("%s says the team is %d characters", sender, n)
end

MF:AddCommand("complete", function(self, rest)
  local n = tonumber(rest)
  if rest == "off" then
    n = rest
  elseif rest ~= "" and (not n or n < 1 or n ~= math.floor(n)) then
    self:Print("usage: /mama complete [number of characters||off]") -- "||": a literal "|"
    return
  end
  self:TeamComplete(n)
end, "complete [N|off] - team is complete: forget and ignore slots above N (default: above the last one that's" ..
                " grouped), on all windows; off: no limit")

MF:AddCommand("invite", function(self) self:InviteMissing() end,
              "invite - invite the team members that aren't in the group yet (converts to raid above 5)")

local inviteQueue
local inviteCount

-- Invites take as long as whispers to arrive (~2 min on the beta server): automatic invites skip whoever we invited
-- less than INVITE_AGAIN seconds ago (clicking invite always invites).
local INVITE_AGAIN = 150
local invitedAt = {} -- name -> GetTime() of our last invite
local JOIN_WAIT = 2 -- seconds to wait for an invited member to join before inviting the next one

-- One invite at a time, so the party is listed by slot: after inviting a member we heard from (the others may not be
-- logged in), the next invite waits until it joins (TEAM_CHANGED below) or JOIN_WAIT passed.
local processInvites
local waitingFor, waitStart, waitTimer

local function doneWaiting(joined)
  MF:Debug("%s %s after %.2fs", waitingFor, joined and "joined" or "not joined", GetTime() - waitStart)
  waitingFor = nil
  waitTimer:Cancel()
  processInvites(0)
end

MF:Listen("TEAM_CHANGED", function(self) if waitingFor and self.roster[waitingFor] then doneWaiting(true) end end)

-- Invites the missing team members in slot order; above 5 it waits for the group to exist, then converts to raid.
processInvites = function(tries)
  while inviteQueue and #inviteQueue > 0 do
    local name = inviteQueue[1]
    if MF.roster[name] then
      table.remove(inviteQueue, 1)
    else
      if inviteCount >= 5 and not IsInRaid() then
        if MF:SplitMode() then
          MF:Error("group is full: merge the groups into a raid (Shift+Left click on the status window, /mama merge)")
          inviteQueue = nil
          return
        end
        if tries > 20 then
          MF:Error("giving up inviting: couldn't convert to a raid (are the characters too low level?)")
          inviteQueue = nil
          return
        end
        if IsInGroup() and UnitIsGroupLeader("player") then MF:ConvertGroup(true, "more than 5 to invite") end
        C_Timer.After(0.5, function() processInvites(tries + 1) end)
        return
      end
      MF:Print("inviting %s", name)
      -- not the login's blind invites to members not heard from (likely not logged in yet: they get invited when
      -- they announce themselves)
      if MF.online[name] then invitedAt[name] = GetTime() end
      C_PartyInfo.InviteUnit(name)
      inviteCount = inviteCount + 1
      table.remove(inviteQueue, 1)
      if #inviteQueue > 0 and MF.online[name] then
        waitingFor, waitStart = name, GetTime()
        waitTimer = C_Timer.NewTimer(JOIN_WAIT, function() MF:Call(doneWaiting, false) end)
        return
      end
    end
  end
  inviteQueue = nil
end

-- onlyOnline: just the ones we heard from this session (automatic invites; offline ones would only error).
-- quiet: no message when nobody is missing. Away members are skipped (clicking their status row invites them).
function MF:InviteMissing(onlyOnline, quiet)
  if inviteQueue then return end -- already running
  inviteQueue = {}
  local slots = {}
  local lo, hi = self:GroupRange()
  for s in pairs(self.db.slots) do if s >= lo and s <= hi then slots[#slots + 1] = s end end
  table.sort(slots)
  for _, s in ipairs(slots) do
    local n = self.db.slots[s]
    local recent = onlyOnline and invitedAt[n] and GetTime() - invitedAt[n] < INVITE_AGAIN
    if n ~= self.myName and not self.roster[n] and (self.online[n] or not onlyOnline) and not recent and
      not self:IsAway(n) then inviteQueue[#inviteQueue + 1] = n end
  end
  if #inviteQueue == 0 then
    inviteQueue = nil
    if not onlyOnline and not quiet then self:Print("everyone is already in the group") end
    return
  end
  inviteCount = math.max(1, GetNumGroupMembers())
  processInvites(0)
end

-- The master invites its team as soon as it logs in, without waiting to hear from them (they auto-accept): with
-- lagging whispers that saves a whole round trip. Members not logged in yet only give a "not found" error.
MF:Listen("LOGIN", function(self)
  self:After(5, function()
    if not (self.db.autoInvite and self:IsGroupInviter()) or self:Disabled() then return end
    if IsInGroup() and not UnitIsGroupLeader("player") then return end
    self:Debug("inviting the team at login")
    self:InviteMissing(false, true)
  end)
end)

-- Several teammates tend to announce themselves at once: collect them into a single invite pass.
local invitePending
function MF:ScheduleInvites()
  if invitePending or self:Disabled() then return end
  invitePending = true
  C_Timer.After(1.5, function()
    invitePending = false
    local missing = false
    for _, n in pairs(self.db.slots) do
      if n ~= self.myName and not self.roster[n] and self.online[n] and not self:IsAway(n) and self:InMyGroup(n) then
        missing = true
      end
    end
    if missing then self:InviteMissing(true) end
  end)
end

function MF:PartyToggle()
  if IsInRaid() then
    self:Print("switching to party (if possible)")
    self:ConvertGroup(false, "raid toggle")
  else
    self:Print("switching to raid")
    self:ConvertGroup(true, "raid toggle")
  end
end

-- Merge and split: every window acts on its own part, so the key binding pressed on all windows at once is quick.
-- Done on slot 1 only (status window click): a merge whispers the other groups' first slots ("M;r"), which can take a
-- minute or two to arrive, and they whisper "M;d" back once their group is disbanded; a split goes to the team ("M;s").

-- The first slot of every group but ours (split by db.groupSize, whatever our mode).
local function otherLeads(self)
  local n, list = self.db.groupSize, {}
  for s, name in pairs(self.db.slots) do
    if s > 1 and (s - 1) % n == 0 and name ~= self.myName then list[#list + 1] = name end
  end
  return list
end

local function groupedWithOutsiders(self)
  for name in pairs(self.roster) do if self:SlotOf(name) and not self:InMyGroup(name) then return true end end
  return false
end

-- Grouped with a team member of another group (split by db.groupSize, whatever our mode): the groups are merged.
function MF:Merged()
  local n = self.db.groupSize
  local mine = math.floor((self.db.slot - 1) / n)
  for name in pairs(self.roster) do
    local s = self:SlotOf(name)
    if s and math.floor((s - 1) / n) ~= mine then return true end
  end
  return false
end

-- A group's first slot, once out of its group: tells slot 1 to invite us (and the rest of our former group).
local function readyToJoin(self, master, tries)
  if self:GroupMode() ~= "raid" or self.roster[master] then return end
  if IsInGroup() then
    if tries < 30 then C_Timer.After(0.5, function() self:Call(readyToJoin, self, master, tries + 1) end) end
    return
  end
  -- the rest of our group left on our "M;r" at the same time
  C_Timer.After(1, function() self:SendWhisper(master, "M;d", "ready to join the raid") end)
end

local function isFirstSlot(self) return self.db.slot > 0 and (self.db.slot - 1) % self.db.groupSize == 0 end

-- Slot 1: the whole team in one raid. Others: out of any group without slot 1. Each window leaves by itself: uninvites
-- from addon code are blocked (UninviteUnit needs a click or key press), so a group's first slot passes "M;r" on to
-- its group (the key binding on all windows does it all at once).
function MF:MergeGroups()
  setGroupMode(self, "raid")
  if self.db.slot == 1 then
    self:Print("merging the groups into one raid")
    local leads = otherLeads(self)
    for _, name in ipairs(leads) do self:SendWhisper(name, "M;r", "merging the groups") end
    -- the others' groups first have to be gone: invites on each lead's "M;d" (quick with the key binding on all
    -- windows); a late pass for groups whose lead doesn't answer (Mama off), else right away
    C_Timer.After(#leads > 0 and 15 or 1,
                  function() if self:GroupMode() == "raid" then self:InviteMissing(false, true) end end)
    return
  end
  local master = self.db.slots[1]
  if not master or self.roster[master] then return end
  if IsInGroup() then
    if isFirstSlot(self) then
      self:SendGroup("M;r")
      self:After(1, function() -- once sent
        if self.roster[master] then return end
        self:Debug("leaving the group to merge")
        C_PartyInfo.LeaveParty()
      end)
    else
      self:Debug("leaving the group to merge")
      C_PartyInfo.LeaveParty()
    end
  end
  -- a group's first slot tells slot 1 once out (also when the key binding already did it all: harmless)
  if isFirstSlot(self) then C_Timer.After(0.5, function() self:Call(readyToJoin, self, master, 0) end) end
end

-- Once no member of another group is left in ours: back to a party, then our group's first slot invites its group.
local function settleSplit(self, tries)
  if self:GroupMode() ~= "split" then return end
  if groupedWithOutsiders(self) then
    if tries < 30 then C_Timer.After(1, function() self:Call(settleSplit, self, tries + 1) end) end
    return
  end
  if IsInRaid() and UnitIsGroupLeader("player") and GetNumGroupMembers() <= 5 then
    self:ConvertGroup(false, "split done")
  end
  -- the others of our group may still be leaving the raid
  if self.db.slot == self:GroupRange() then
    C_Timer.After(2, function() if self:SplitMode() then self:InviteMissing(false, true) end end)
  end
end

-- Groups of db.groupSize: members leave a group led by another group's member (uninvites are blocked from addon code,
-- see MergeGroups); each group's first slot then invites its group. Slot 1 tells the team on the raid ("M;s", no
-- whisper lag).
function MF:SplitGroups()
  setGroupMode(self, "split")
  self:Print("splitting the team in groups of %d", self.db.groupSize)
  if self.db.slot == 1 then self:SendTeam("M;s", true) end
  if IsInGroup() and not UnitIsGroupLeader("player") and groupedWithOutsiders(self) then
    local leader
    for name, u in pairs(self.roster) do if UnitIsGroupLeader(u) then leader = name end end
    if not (leader and self:InMyGroup(leader)) then
      self:Debug("leaving the group of %s to split", tostring(leader))
      C_PartyInfo.LeaveParty()
    end
  end
  C_Timer.After(1, function() self:Call(settleSplit, self, 0) end)
end

-- Merged <-> split (from the group we're in) when the team is bigger than a group, else party <-> raid.
function MF:ToggleGroups()
  if self:TeamSize() <= self.db.groupSize then return self:PartyToggle() end
  if self:Merged() then
    self:SplitGroups()
  else
    self:MergeGroups()
  end
end

-- From slot 1: "r" merge, "s" split; "r" also from our group's first slot (passing it on). "d" (to slot 1): that group
-- is gone, invite them. Whispers can arrive late: one sent before our last merge or split is ignored.
MF.messageHandlers.M = function(self, sender, rest, delay)
  if rest == "d" then
    if self.db.slot == 1 and self:GroupMode() == "raid" then self:InviteMissing(false, true) end
    return
  end
  local from, n = self:SlotOf(sender), self.db.groupSize
  local first = self.db.slot > 0 and math.floor((self.db.slot - 1) / n) * n + 1
  if from ~= 1 and not (rest == "r" and from == first) then return end
  local c = self.db.chars[self.myName]
  if c.groupModeAt and c.groupModeAt > GetServerTime() - (delay or 0) then
    self:Debug("ignoring %s's group change from before ours", sender)
    return
  end
  self:Print("%s asks to %s", sender, rest == "r" and "merge the groups into a raid" or "split the team")
  if rest == "r" then
    self:MergeGroups()
  elseif rest == "s" then
    self:SplitGroups()
  end
end

-- Leader: uninvite the team members. Otherwise just leave the group.
function MF:Disband()
  if not IsInGroup() then return end
  if UnitIsGroupLeader("player") then
    for name in pairs(self.roster) do
      if self:SlotOf(name) then
        self:Print("uninviting %s", name)
        C_PartyInfo.UninviteUnit(name)
      end
    end
  else
    self:Print("disband requested, we aren't the group leader so we're just leaving")
    C_PartyInfo.LeaveParty()
  end
end

MF:AddCommand("disband", function(self) self:Disband() end,
              "disband - leader: uninvite the team; otherwise leave the group")
MF:AddCommand("raid", function(self) self:ToggleGroups() end,
              "raid - team bigger than a group: merge the groups into a raid / split it again; else party / raid")
MF:AddCommand("merge", function(self) self:MergeGroups() end,
              "merge - the whole team in one raid (this session; key binding on all windows: instant)")
MF:AddCommand("split", function(self) self:SplitGroups() end,
              "split - split the team in groups by slot (this session; key binding on all windows: instant)")
MF:AddCommand("groups", function(self, rest)
  local n = tonumber(rest)
  if rest ~= "" and not (n and n >= 2 and n <= 5 and n == math.floor(n)) then
    self:Print("usage: /mama groups [2-5]")
    return
  end
  if n then self:SetOption("groupSize", n) end
  self:Print("groups of %d (%s now)", self.db.groupSize, self:SplitMode() and "split" or "one raid")
end, "groups [2-5] - size of the groups the team splits in (auto raid off, or /mama split)")
MF:AddCommand("autoinvite", function(self, rest)
  self:SetOption("autoInvite", self:ParseOnOff(rest, self.db.autoInvite))
  self:Print("auto invite is now %s", tostring(self.db.autoInvite))
end, "autoinvite [on|off] - slot 1 (when split: each group's first slot) invites team members as they come online")

-- What a bug report needs to be read, in one line (the token's master, never its secret): /mama status, and the last
-- line of /mama bug.
function MF:StateText()
  local tok = self:Token()
  local grouped, heard = 0, 0
  for _, name in pairs(self.db.slots) do
    if self.roster[name] then
      grouped = grouped + 1
    elseif self.online[name] then
      heard = heard + 1
    end
  end
  local group = "not grouped"
  if IsInGroup() then
    group = ("%s of %d%s"):format(IsInRaid() and "raid" or "party", GetNumGroupMembers(),
                                  UnitIsGroupLeader("player") and " (leader)" or "")
  end
  local method = MF.LootMethodName(C_PartyInfo.GetLootMethod())
  local options = {}
  for key, default in pairs(self.defaults) do
    local value = self.db[key]
    if key ~= "slot" and key ~= "token" and key ~= "lead" and value ~= default then
      options[#options + 1] = key .. "=" .. tostring(value)
    end
  end
  table.sort(options)
  local _, _, _, client = GetBuildInfo()
  local parts = {
    "Mama " .. self.version, "client " .. tostring(client),
    ("%s (%s %s)"):format(tostring(self.myName), tostring(self.ruleset), tostring(self.faction)),
    "slot " .. self.db.slot,
    ("team of %d%s (%d grouped with us, %d more heard from)"):format(self:TeamSize(), self:TeamCap() and
                                                                       (" (complete at " .. self:TeamCap() .. ")") or "",
                                                                     grouped, heard),
    "master " .. (tok and tok.master or "(no token)"), "lead " .. (self:GetLead() or "(none)"), group,
    ("groups: %s of %d"):format(self:GroupMode(), self.db.groupSize),
    ("loot: %s threshold %s"):format(tostring(method), tostring(GetLootThreshold())),
    "options changed: " .. (#options > 0 and table.concat(options, " ") or "none")
  }
  if self:Disabled() then table.insert(parts, 4, "DISABLED") end
  if self:IsAway() then table.insert(parts, 4, "away") end
  return table.concat(parts, ", ")
end

MF:AddCommand("status", function(self) self:Print("%s", self:StateText()) end,
              "status - show this window's state (version, slot, team, lead, group, loot, changed options)")
