-- Comm: one-time pairing of our own windows (slot + shared token) and the signed addon-message protocol.
--
-- Setup, once per window:  /mama s 1  (first window: shows a token to copy)
--                          /mama s 2  (second window: paste the token, Enter), etc.
-- The token is "teamId:secret:MasterName" + 1 checksum character. Every message is signed with the secret
-- (HMAC-SHA256, see Hash.lua) and carries a timestamp and a nonce so strangers can't spoof us and messages can't be
-- replayed.
-- Messages are whispered to the master (slot 1) by full name (works ungrouped and across home realms)
-- and sent on the party/raid channel once grouped. The master relays who is on the team.
-- Whispers can arrive minutes late (seen on the beta server), group and guild messages don't: a "whisper" to someone
-- grouped with us goes on the group channel, addressed to them ("T;Name;payload"), else on the guild channel once we
-- heard from them there (MF.guild).
local _, MF = ...

local PREFIX = "MAMAFOREVER"
MF.maxSlot = 40
MF.online = {} -- names we've heard from directly this session

local ALNUM = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
local MOD = 4294967296
local FUTURE_LIMIT, PAST_LIMIT = -5, 120 -- seconds a message may be from the future / past
-- Whispered info ("slot N is X") is still useful when it arrives late, and whispers can't be seen (so replayed) by
-- others: accept it for longer. Same for merge/split ("M;", ignored when older than our last change). Other kinds
-- (abandon, settings...) could undo something done since.
local LATE_INFO_LIMIT = 600

local function now() return GetServerTime() end

local function randomId(n)
  local t = {}
  for i = 1, n do
    local k = math.random(#ALNUM)
    t[i] = ALNUM:sub(k, k)
  end
  return table.concat(t)
end

-- Two 32 bit non cryptographic hashes (djb2 and sdbm style), only used for the token's typo checksum.
local function hashes(str)
  local h1, h2 = 5381, 0
  for i = 1, #str do
    local c = str:byte(i)
    h1 = (h1 * 33 + c) % MOD
    h2 = (c + h2 * 65599) % MOD
  end
  return h1, h2
end

local function checkChar(str)
  local a, b = hashes(str)
  local k = (a + b) % #ALNUM
  return ALNUM:sub(k + 1, k + 1)
end

-- 64 bits of HMAC-SHA256 (16 hex characters).
function MF:Sign(str, secret) return self:Hmac(secret, str, 2) end

function MF:MakeToken(master)
  local body = randomId(6) .. ":" .. randomId(12) .. ":" .. master .. ":"
  return body .. checkChar(body)
end

-- Returns {team, secret, master} or nil when the text isn't a valid token (typo, truncated paste...).
function MF:ParseToken(text)
  if type(text) ~= "string" then return nil end
  text = text:match("^%s*(.-)%s*$")
  local body, check = text:match("^(.+:)(%w)$")
  if not body or checkChar(body) ~= check then return nil end
  local team, secret, master = body:match("^(%w+):(%w+):(.+):$")
  if not team then return nil end
  return {team = team, secret = secret, master = master}
end

function MF:Token() return self.db.token and self:ParseToken(self.db.token) or nil end

-- The token is account wide, remembered per character with its team (see PLAYER_LOGIN in Mama.lua); the slot map
-- and candidate history are per ruleset and faction (no cross ruleset or faction grouping).
-- tokenFaction remembers which faction the token's master character belongs to.
function MF:SetToken(text)
  self.db.token = text
  self.db.tokenFaction = text and self.faction or nil
  self:RememberTeam()
  if text then self:ShareToken() end
end

-- The token is also kept machine wide (Blizzard's console saved variables are per PC, not per account): a window of
-- another account on this PC without a token picks it up at login. Each client reads that table at login and writes
-- its own copy at /reload or logout (last writer wins), so slot 1 must /reload once for the others to see it.
local function shared()
  local sv = _G.Blizzard_Console_SavedVars
  return type(sv) == "table" and sv or nil -- never create it: the console's ADDON_LOADED would reset it
end

function MF:CanShareToken() return shared() ~= nil end

-- sv.Mama = ruleset -> {token, faction}. Before rulesets (up to v2.14.2) it was a single {token, faction}: kept for the
-- ruleset of the characters holding it, dropped when there's none (windows save theirs at login when the PC has none).
local function sharedTokens(self)
  local sv = shared()
  if not sv then return nil end
  if type(sv.Mama) ~= "table" then
    sv.Mama = {}
  elseif sv.Mama.token then
    local r = self:TokenRuleset(sv.Mama.token)
    sv.Mama = r and {[r] = {token = sv.Mama.token, faction = sv.Mama.faction}} or {}
    self:Debug("pre-ruleset PC token -> %s", tostring(r))
  end
  return sv.Mama
end

function MF:ShareToken()
  local tokens = self.db.token and sharedTokens(self)
  if tokens then tokens[self.ruleset] = {token = self.db.token, faction = self.db.tokenFaction} end
end

-- Returns this ruleset's token saved on this PC and its master's faction, nil when there is none (or it's not valid, or
-- held by characters of another ruleset).
function MF:SharedToken()
  local tokens = sharedTokens(self)
  local m = tokens and type(tokens[self.ruleset]) == "table" and tokens[self.ruleset]
  if not (m and self:ParseToken(m.token)) then return nil end
  local r = self:TokenRuleset(m.token)
  if r and r ~= self.ruleset then return nil end
  return m.token, m.faction
end

-- At login (not when Mama is off for this character): no token yet -> take this PC's; ours and none saved on the PC
-- -> save it (a window that loaded before the token existed and logs out last would otherwise wipe it). A different
-- token on the PC is left alone (several teams on one PC: only pasting or /mama s 1 switches it).
-- Returns true when there's a token on this PC (so a window without a slot can be asked for one).
function MF:UseSharedToken()
  local token, faction = self:SharedToken()
  if not token then
    self:ShareToken()
    return false
  end
  if not self:Token() then
    self.db.token, self.db.tokenFaction = token, faction
    self:RememberTeam()
    self:Print("using the team token saved on this PC (team master %s)", self:Token().master)
  end
  return true
end

function MF:TokenText() return self.db.token or "" end

-- Slot 1 of each faction is that faction's master: it is the one invited by / inviting the other slots.
function MF:IsMaster() return self:Token() ~= nil and self.db.slot == 1 end

-- Full name to whisper as our master: the slot 1 we know in this faction, else the token's master if same faction.
function MF:MasterTarget()
  local m = self.db.slots[1]
  if m and m ~= self.myName then return m end
  local tok = self:Token()
  if tok and tok.master ~= self.myName and self.db.tokenFaction == self.faction then return tok.master end
end

function MF:SecureMessage(payload, tok)
  local base = ("%s:%s:%s:%d:"):format(tok.team, payload, randomId(4), now())
  return base .. self:Sign(base, tok.secret)
end

-- Signatures of the messages accepted within the timestamp window: each message is only accepted once.
local accepted = {}
C_Timer.NewTicker(PAST_LIMIT, function()
  local t = now()
  for sig, at in pairs(accepted) do if t - at > LATE_INFO_LIMIT - FUTURE_LIMIT then accepted[sig] = nil end end
end)

-- Returns true, payload, seconds since it was sent for a valid message of our team; false, reason otherwise.
function MF:VerifyMessage(msg, tok, channel)
  local base, team, payload, ts, sig = msg:match("^(([^:]+):(.-):%w%w%w%w:(%d+):)(%x+)$")
  if not base then return false, "malformed" end
  if team ~= tok.team then return false, "other team" end
  if self:Sign(base, tok.secret) ~= sig then return false, "bad signature" end
  local delta = now() - tonumber(ts)
  if delta < FUTURE_LIMIT then return false, "from the future" end
  local late = payload:sub(1, 2) == "I;" or payload:sub(1, 2) == "M;"
  local limit = (channel == "WHISPER" and late) and LATE_INFO_LIMIT or PAST_LIMIT
  if delta > limit then return false, ("too old (%ds)"):format(delta) end
  if accepted[sig] then return false, "replayed" end
  accepted[sig] = now()
  return true, payload, delta
end

-- Addon messages are throttled per prefix (a burst of about 10, then about 1 per second; the client drops the rest,
-- e.g. a reload's hellos and relays): one queue, sends 0.25s apart, and a throttled message is tried again every 1s
-- (re-signed) before the rest of the queue goes. fn(tries, job) sends one message (tries = earlier throttled attempts).
local SPACING, RETRY_WAIT, MAX_TRIES = 0.25, 1, 30
local queue, nextSend, pumping = {}, 0, false
local throttled -- set by send() for the job being run

local function pump()
  local job = queue[1]
  if not job or MF:Disabled() then
    wipe(queue)
    pumping = false
    return
  end
  throttled = false
  MF:Call(job.fn, job.tries, job)
  nextSend = GetTime() + SPACING
  if throttled and job.tries < MAX_TRIES then
    if job.tries == 0 then MF:Debug("throttled: retrying every %ds", RETRY_WAIT) end
    job.tries = job.tries + 1
    C_Timer.After(RETRY_WAIT, pump)
    return
  end
  if throttled then
    MF:Debug("throttled message dropped after %d tries", job.tries + 1)
  elseif job.tries > 0 then
    MF:Debug("throttled message sent after %d retries", job.tries)
  end
  table.remove(queue, 1)
  if queue[1] then
    C_Timer.After(SPACING, pump)
  else
    pumping = false
  end
end

-- urgent (group messages): ahead of the queued whispers (a team of 15 split in 3: 10 whispers per team message), after
-- the job being sent and the urgent ones already queued.
local function schedule(fn, job, urgent)
  if MF:Disabled() then return end
  job = job or {}
  job.fn, job.tries, job.urgent = fn, 0, urgent
  local at = #queue + 1
  if urgent and at > 2 then
    at = 2
    while queue[at] and queue[at].urgent do at = at + 1 end
  end
  table.insert(queue, at, job)
  if pumping then return end
  pumping = true
  local wait = nextSend - GetTime()
  if wait > 0 then
    C_Timer.After(wait, pump)
  else
    pump()
  end
end

local function groupChannel() return IsInRaid() and "RAID" or "PARTY" end

-- Sends and logs when the client didn't: to tell our own traffic apart from server lag. Throttled = retried by pump().
local function send(msg, channel, to)
  local ok, r = pcall(C_ChatInfo.SendAddonMessage, PREFIX, msg, channel, to)
  if ok and (r == nil or r == true or r == 0) then return end
  local why = r -- error message, or result code
  if ok then for k, v in pairs(Enum.SendAddonMessageResult or {}) do if v == r then why = k end end end
  if why == "AddonMessageThrottle" or why == "ChannelThrottle" then
    throttled = true
  else
    MF:Debug("%s message not sent: %s", channel, tostring(why))
  end
end

-- Team members heard from on the guild channel this session (signed with our token: in our guild, running Mama).
-- Messages for them go on the guild channel rather than whispers: one message for all of them, and no lag (whispers
-- can take 90s or more; a guild announce arrived the same second as its party copy, 2026-11-11).
MF.guild = {}
function MF:GuildReachable(name) return self.guild[name] and IsInGuild() or false end

-- How a message reaches a team member: "group", "guild" (not for private ones) or "whisper".
local function route(self, name, private)
  if self.roster[name] and IsInGroup() then return "group" end
  if not private and self:GuildReachable(name) then return "guild" end
  return "whisper"
end

-- Signed once, when first sent (so queueing doesn't age it), and kept for its other copies and throttled retries:
-- a member getting it on several channels (group and guild, a late whisper) acts on it once (replayed).
local function signedOnce(self, job, payload, tok)
  job.msg = job.msg or self:SecureMessage(payload, tok)
  return job.msg
end

-- Payload fine for the whole team to see (team info: slots, away list, professions, stats) for a member reachable on
-- the group or guild channel: merged with the same queued payload for others into one plain message per channel (all
-- the answers to a reload's announces, or several reloads at once, go out once). Held GATHER seconds first, for the
-- other askers.
local GATHER = 0.5
local gathering = {} -- payload -> job not queued yet
local function sendShared(self, tok, to, payload, why)
  local pending = gathering[payload]
  if not pending then for _, job in ipairs(queue) do if job.shared == payload then pending = job end end end
  if pending then
    for _, n in ipairs(pending.names) do if n == to then return end end
    pending.names[#pending.names + 1] = to
    return
  end
  local job = {shared = payload, names = {to}}
  gathering[payload] = job
  C_Timer.After(GATHER, function()
    gathering[payload] = nil
    schedule(job.send, job)
  end)
  job.send = function(tries)
    local by = {group = {}, guild = {}, whisper = {}}
    for _, name in ipairs(job.names) do table.insert(by[route(self, name)], name) end -- may have changed meanwhile
    local msg = signedOnce(self, job, payload, tok)
    for kind, names in pairs({group = by.group, guild = by.guild}) do
      if #names > 0 then
        if tries == 0 then MF:Debug("%s msg for %s: %s%s", kind, table.concat(names, ", "), payload, why) end
        send(msg, kind == "group" and groupChannel() or "GUILD")
      end
    end
    for _, name in ipairs(by.whisper) do -- left the group or the guild while queued
      if tries == 0 then MF:Debug("whisper to %s: %s%s", name, payload, why) end
      send(msg, "WHISPER", name)
    end
  end
end

-- why: optional reason, shown in the debug log; groupOK: see sendShared; private: never on the guild channel.
function MF:SendWhisper(to, payload, why, groupOK, private)
  local tok = self:Token()
  if not tok or to == self.myName then return end
  why = why and (" (" .. why .. ")") or ""
  if groupOK and route(self, to) ~= "whisper" then return sendShared(self, tok, to, payload, why) end
  schedule(function(tries, job)
    local r = route(self, to, private)
    if r == "whisper" then
      local msg = self:SecureMessage(payload, tok)
      if tries == 0 then self:Debug("whisper to %s: %s%s", to, payload, why) end
      send(msg, "WHISPER", to)
      return
    end
    -- addressed to them: the others on that channel ignore it
    local msg = signedOnce(self, job, "T;" .. to .. ";" .. payload, tok)
    if tries == 0 then self:Debug("%s msg to %s: %s%s", r, to, payload, why) end
    send(msg, r == "group" and groupChannel() or "GUILD")
  end)
end

function MF:SendGroup(payload)
  local tok = self:Token()
  if not tok or not IsInGroup() then return end
  schedule(function(tries)
    local msg = self:SecureMessage(payload, tok) -- signed when actually sent, so queueing doesn't age it
    if tries == 0 then self:Debug("group msg: %s", payload) end
    send(msg, groupChannel())
  end, nil, true)
end

local function infoPayload(slot, name, flag) return ("I;%d;%s;%d"):format(slot, name, flag) end

-- flag 1 means "please tell me about yourself too", flag 0 is a plain information message.
function MF:SendInfo(to, flag, why, groupOK)
  self:SendWhisper(to, infoPayload(self.db.slot, self.myName, flag), why, groupOK)
end

local MAX_PER_SLOT = 3 -- most recent characters of this faction to try per slot
local HISTORY_DELAY = 3 -- seconds the current slot owners get to answer before we try older characters

local function here(self, name) return name == self.myName or self.online[name] or self.roster[name] end

-- The master and the current owner of each slot, as {name, reason} (reason only for the debug log).
function MF:SlotCandidates()
  local list = {}
  local master = self:MasterTarget()
  if master then list[1] = {master, "master"} end
  for s, name in pairs(self.db.slots) do
    if s ~= self.db.slot and name ~= master then list[#list + 1] = {name, "slot " .. s} end
  end
  return list
end

-- For the slots whose current owner we haven't heard from (or that have none): first who held it in the team this
-- account played last (when this character was in another one), then its recent holders (newest first): that slot may
-- be played with another character today. History of slots no longer part of the team (/mama complete, token new) is
-- skipped.
function MF:HistoryCandidates()
  local seen, list = {}, {}
  local cap = self:TeamCap()
  for s, n in pairs(self.otherTeam or {}) do
    local owner = self.db.slots[s]
    if s ~= self.db.slot and n ~= owner and n ~= self.myName and not (owner and here(self, owner)) and
      not (cap and s > cap) then
      seen[n] = true
      list[#list + 1] = {n, ("slot %d in this account's last team"):format(s)}
    end
  end
  for s, names in pairs(self.rs.history[self.faction] or {}) do
    local owner = self.db.slots[s]
    if s ~= self.db.slot and owner and not here(self, owner) then
      for i = 1, math.min(#names, MAX_PER_SLOT) do
        local n = names[i]
        if n ~= owner and n ~= self.myName and not seen[n] then
          seen[n] = true
          list[#list + 1] = {n, ("held slot %d before %s, who hasn't answered"):format(s, owner)}
        end
      end
    end
  end
  return list
end

-- Guild addon messages are the only broadcast channel left (say/yell addon messages don't exist in Forever).
function MF:Broadcast(payload)
  local tok = self:Token()
  if not tok or not IsInGuild() then return end
  schedule(function(tries)
    local msg = self:SecureMessage(payload, tok) -- signed when actually sent, so queueing doesn't age it
    if tries == 0 then self:Debug("broadcast on GUILD: %s", payload) end
    send(msg, "GUILD")
  end, nil, true)
end

-- Once we heard from someone directly, we both have each other's info (either they asked and we answered, or they
-- answered our ask), so routine announces skip them. force: tell everyone again (slot/token change, manual resend).
function MF:AnnounceDirect(force)
  local tok = self:Token()
  if not tok then return end
  -- first: ahead of the whispers
  self:Broadcast(infoPayload(self.db.slot, self.myName, 1))
  local sent = {}
  local function sendTo(list) -- grouped ones get the group message instead, guild ones the broadcast
    for _, c in ipairs(list) do
      local name, why = c[1], c[2]
      if not sent[name] and route(self, name) == "whisper" and (force or not self.online[name]) then
        sent[name] = true
        self:SendInfo(name, 1, why)
      end
    end
  end
  sendTo(self:SlotCandidates())
  self:After(HISTORY_DELAY,
             function() if self.db.slot > 0 and self:Token() then sendTo(self:HistoryCandidates()) end end)
end

-- Someone in our group we haven't heard from yet (a new member, or one that hasn't announced itself), asked fewer
-- than MAX_PINGS times: a stranger without our token never answers, so stop asking them after a few tries.
local MAX_PINGS = 3
local pings = {} -- name -> group info messages sent while they hadn't answered
function MF:ShouldPingGroup()
  local any = false
  for name in pairs(self.roster) do
    if not self.online[name] and (pings[name] or 0) < MAX_PINGS then
      pings[name] = (pings[name] or 0) + 1
      any = true
    end
  end
  return any
end

function MF:Announce(force)
  local tok = self:Token()
  if self.db.slot == 0 or not tok or self:Disabled() then return end
  self:AnnounceDirect(force)
  if force or self:ShouldPingGroup() then self:SendGroup(infoPayload(self.db.slot, self.myName, 1)) end
  self:KeepAnnouncing()
end

-- Whispers to offline characters are silently lost, so keep announcing until we hear from someone directly. Whispers
-- can also take minutes to arrive (beta server): wait longer each time, so a lagging answer isn't buried under retries.
local RETRY_FIRST, RETRY_MAX = 20, 120
local retryRunning
function MF:KeepAnnouncing()
  if retryRunning then return end
  retryRunning = true
  local delay = RETRY_FIRST / 2
  local function tick()
    if next(self.online) or self.db.slot == 0 or not self:Token() then
      retryRunning = false
      return
    end
    delay = math.min(delay * 2, RETRY_MAX)
    C_Timer.After(delay, function()
      if next(self.online) or self.db.slot == 0 or not self:Token() or self:Disabled() then
        retryRunning = false
        return
      end
      self:Debug("nobody heard from yet, announcing again")
      self:AnnounceDirect()
      tick()
    end)
  end
  tick()
end

function MF:SlotOf(name) for s, n in pairs(self.db.slots) do if n == name then return s end end end

function MF:SetOwnSlot()
  local slots = self.db.slots
  for s, n in pairs(slots) do if n == self.myName or s == self.db.slot then slots[s] = nil end end
  if self.db.slot > 0 then slots[self.db.slot] = self.myName end
end

-- Returns true when recorded. sender: who told us (name itself, or the master relaying it).
function MF:RecordMember(slot, name, sender)
  if name == self.myName then return false end
  if slot < 1 or slot > self.maxSlot then return false end
  local slots = self.db.slots
  if slot == self.db.slot then
    local tok = self:Token()
    local fromMaster = tok and sender == tok.master
    if fromMaster and self.slotPicked then
      -- Our slot was only a guess from the login dialog and the master says who holds it: move to a free one.
      local free = 2
      while free == slot or (slots[free] and slots[free] ~= self.myName) do free = free + 1 end
      self:Print("slot %d is already %s's: this window moves to slot %d (/mama s N to change it)", slot, name, free)
      self:SetSlot(free, true)
      return self:RecordMember(slot, name, sender)
    end
    if fromMaster or self:SlotOf(name) then
      self:Error("%s also claims our slot %d, each window needs its own slot", name, slot)
    else -- a newcomer: the master's answer tells it the slot is taken
      self:Debug("%s also claims our slot %d: left to the master", name, slot)
    end
    return false
  end
  -- A character not on our team map doesn't take the slot of a member we heard from this session (e.g. a new window
  -- that typed the same slot): the master's answer tells it who holds that slot, and a guessed slot moves (above).
  -- Members already on the map may move freely (swapping two slots).
  local holder = slots[slot]
  if holder and holder ~= name and self.online[holder] and not self:SlotOf(name) then
    self:Debug("%s claims slot %d, held by %s: ignored", name, slot, holder)
    return false
  end
  local changed = slots[slot] ~= name
  for s, n in pairs(slots) do
    if n == name and s ~= slot then
      slots[s] = nil -- the character moved to another slot
      changed = true
    end
  end
  slots[slot] = name
  self.db.team[name] = true -- verified team member: auto-accept their invites
  local hist = self.rs.history[self.faction]
  hist[slot] = hist[slot] or {}
  for i = #hist[slot], 1, -1 do if hist[slot][i] == name then table.remove(hist[slot], i) end end
  table.insert(hist[slot], 1, name)
  while #hist[slot] > 5 do table.remove(hist[slot]) end
  if changed then
    self:Print("slot %d is %s", slot, name)
    self:Fire("TEAM_CHANGED")
  end
  return true
end

-- A member keeps re-announcing until our answer reaches it, which can take minutes when whispers lag: answer the same
-- member (same slot) at most once per ANSWER_EVERY seconds, the copies of the announce still in flight add nothing.
local ANSWER_EVERY = 60
local answered = {} -- name -> {at = GetTime(), slot = slot} of our last answer to their announce

-- Members a and b (heard from) hear each other directly: both grouped with us, or both on the guild channel.
local function inTouch(self, a, b)
  if not self.online[b] then return false end
  return self.roster[a] and self.roster[b] or self:GuildReachable(a) and self:GuildReachable(b)
end

local RELAY_DELAY = 2
local function relay(self, name, slot, recorded)
  if not self:IsMaster() or self:Disabled() then return end
  for s, n in pairs(self.db.slots) do
    if n ~= name and n ~= self.myName and not inTouch(self, name, n) then
      if recorded and self.online[n] then
        self:SendWhisper(n, infoPayload(slot, name, 0), "relaying " .. name, true)
      end
      self:SendWhisper(name, infoPayload(s, n, 0), "relaying slot " .. s .. " to them", true)
    end
  end
  -- the away members too, they may have changed while it was offline (empty list: nobody is away)
  self:SendWhisper(name, "X;" .. table.concat(self:AwayNames(), ","), "relaying away members", true)
end

local capNoted = {} -- name -> printed once this session that its slot is above the team size
function MF:HandleInfo(sender, slot, name, flag)
  local cap = self:TeamCap()
  if cap and slot > cap and name ~= self.myName then
    -- not recorded nor answered: it may hold the token of an older or bigger team (see MF:TeamCap)
    if capNoted[name] then
      self:Debug("%s (slot %d, from %s) ignored: team complete with %d", name, slot, sender, cap)
    else
      capNoted[name] = true
      self:Print(
        "%s (slot %d) ignored: the team is complete with %d (/mama complete %d or /mama complete off to add it)", name,
        slot, cap, slot)
    end
    return
  end
  local direct = sender == name -- otherwise it's relayed by the master
  local recorded = self:RecordMember(slot, name, sender)
  if not direct then return end
  local isNew = not self.online[name]
  if isNew then
    self.online[name] = true
    self:Fire('TEAM_CHANGED')
  end
  -- new to us, or asking (they just logged in or reloaded, and may have missed what we sent before)
  local asking = isNew or flag == 1
  local last = answered[name]
  if asking and not isNew and last and last.slot == slot and GetTime() - last.at < ANSWER_EVERY then
    self:Debug("%s asked again, answered %ds ago: not answering again yet", name, math.floor(GetTime() - last.at))
    asking = false
  end
  if asking then answered[name] = {at = GetTime(), slot = slot} end
  if asking then self:Fire("MEMBER_SEEN", name) end
  if asking and flag == 1 then self:SendInfo(name, 0, "answering their announce", true) end
  if self.db.autoInvite and self:IsGroupInviter() and self:InMyGroup(name) and not self.roster[name] then
    self:Debug("%s isn't grouped with us: scheduling invites", name)
    self:ScheduleInvites()
  end
  -- The master shares the team with a newcomer (or one asking, e.g. after a reload), not on every reply: who holds
  -- each slot (only the slot map: relayed info marks nobody online), and the newcomer to the members it may not reach.
  -- Not between two members that hear each other directly (inTouch: grouped with us, or on the guild channel).
  -- RELAY_DELAY later, so the others of a whole team reload are heard from first.
  if self:IsMaster() and asking then
    C_Timer.After(RELAY_DELAY, function() self:Call(relay, self, name, slot, recorded) end)
  end
end

MF:OnTeam("CHAT_MSG_ADDON", function(self, prefix, text, channel, sender)
  if prefix ~= PREFIX or sender == self.myName then return end
  local tok = self:Token()
  if not tok then
    self:Debug("ignoring %s message from %s: we have no token", tostring(channel), tostring(sender))
    return
  end
  local ok, payload, delay = self:VerifyMessage(text, tok, channel)
  if not ok then
    -- replayed: mostly our own copies of one message on several channels (see signedOnce)
    if payload ~= "replayed" then
      self:Debug("ignoring %s message from %s: %s", tostring(channel), tostring(sender), payload)
    end
    return
  end
  if channel == "GUILD" and not self.guild[sender] then
    self.guild[sender] = true
    self:Debug("%s can be reached on the guild channel", tostring(sender))
  end
  local via = channel == "GUILD" and "guild" or "group"
  local to, inner = payload:match("^T;([^;]+);(.*)$")
  if to then
    if to ~= self.myName then -- addressed to another member on that channel
      self:Debug("%s msg from %s for %s: %s", via, tostring(sender), to, inner:match("^(%a)") or "?")
      return
    end
    payload = inner
  end
  self:Debug("%s msg from %s%s: %s", to and via or tostring(channel), tostring(sender),
             delay > 1 and (" (%ds late)"):format(delay) or "", payload)
  local kind, rest = payload:match("^(%a);(.*)$")
  local handler = kind ~= "T" and kind and self.messageHandlers[kind]
  if handler then handler(self, sender, rest, delay) end
end)

-- kind letter -> function(MF, sender, rest of payload) lives in MF.messageHandlers (defined in Mama.lua).
MF.messageHandlers.I = function(self, sender, rest)
  local slot, name, flag = rest:match("^(%d+);([^;]+);(%d)$")
  if slot then self:HandleInfo(sender, tonumber(slot), name, tonumber(flag)) end
end

-- Send to every other team member we know: one group message for those grouped with us, whispers for the rest
-- (onlineOnly: only to those we heard from, for frequent messages, whispers to offline characters are lost anyway).
function MF:SendTeam(payload, onlineOnly)
  local tok = self:Token()
  if not tok then return end
  local by = {group = {}, guild = {}, whisper = {}}
  for _, name in pairs(self.db.slots) do
    local r = name ~= self.myName and route(self, name)
    if r and (r ~= "whisper" or self.online[name] or not onlineOnly) then table.insert(by[r], name) end
  end
  local signed = {} -- one signature for every copy (see signedOnce)
  if #by.group + #by.guild > 0 then -- first: whispers are queued 0.25s apart
    schedule(function(tries)
      local msg = signedOnce(self, signed, payload, tok)
      for kind, names in pairs({group = by.group, guild = by.guild}) do
        if #names > 0 and (kind == "group" and IsInGroup() or kind == "guild" and IsInGuild()) then
          if tries == 0 then self:Debug("%s msg: %s", kind, payload) end
          send(msg, kind == "group" and groupChannel() or "GUILD")
        end
      end
    end, nil, true)
  end
  for _, name in ipairs(by.whisper) do
    schedule(function(tries)
      if tries == 0 then self:Debug("whisper to %s: %s", name, payload) end
      send(signedOnce(self, signed, payload, tok), "WHISPER", name)
    end)
  end
end

local function askSlot(self) if self.db.slot == 0 and not InCinematic() then self:ShowSlotDialog() end end

MF:Listen("LOGIN", function(self)
  C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
  self:HashSelfTest()
  local onPC = not self:Disabled() and self:UseSharedToken()
  self:SetOwnSlot()
  self:After(5, function() self:Announce() end)
  local c = self.db.chars[self.myName]
  if onPC and self.db.slot == 0 and not c.slotOff then
    self.askSlotAfterCinematic = true
    C_Timer.After(2, function() askSlot(self) end)
  end
end)

-- A new character's intro cinematic closes open windows (the slot dialog too): ask (again) once it's over.
MF:On("CINEMATIC_STOP", function(self)
  if not self.askSlotAfterCinematic then return end
  self.askSlotAfterCinematic = nil
  C_Timer.After(1, function() askSlot(self) end)
end)

MF:On("GROUP_ROSTER_UPDATE", function(self)
  if self.announcePending or self.db.slot == 0 then return end
  self.announcePending = true
  C_Timer.After(2, function() -- debounce: rosters change several times in a row when inviting
    self.announcePending = nil
    -- only when someone in the group hasn't heard from us yet (rosters also "change" on leader or loot changes)
    if IsInGroup() and self:Token() and self:ShouldPingGroup() then
      self:SendGroup(infoPayload(self.db.slot, self.myName, 1))
    end
  end)
end)

function MF:AcceptToken(text)
  local tok = self:ParseToken(text)
  if not tok then return false, "that is not a valid token (typo or truncated copy?)" end
  if tok.master == self.myName and self.db.slot ~= 1 then
    return false, "this token was created by this very character; copy it from slot 1 into the other windows"
  end
  self:SetToken(text:match("^%s*(.-)%s*$"))
  -- Forget the slots we knew: they may be from an older team, whose slot 1 would be taken as master over the token's.
  -- The master sends the current team back when it answers our announce.
  wipe(self.db.slots)
  self:SetTeamCap(nil)
  self:SetOwnSlot()
  self:Fire("TEAM_CHANGED")
  self:Print("token accepted, team master is %s", tok.master)
  self:Announce(true)
  return true
end

-- Slot 1: make a token, or point the existing one's master at this character (same team id and secret, so the
-- other windows keep verifying our messages; they need the refreshed token to know their new master).
function MF:ClaimToken()
  local tok = self:Token()
  if not tok then
    self:SetToken(self:MakeToken(self.myName))
  elseif tok.master ~= self.myName then
    local body = ("%s:%s:%s:"):format(tok.team, tok.secret, self.myName)
    self:SetToken(body .. checkChar(body))
    self:Print("token refreshed: team master is now %s", self.myName)
  end
end

-- fromPrompt: chosen in the slot dialog shown at login, with the token saved on this PC (no need to paste one).
function MF:SetSlot(n, fromPrompt)
  self.db.slot = n
  self:RememberTeam()
  self.db.chars[self.myName].slotOff = n == 0 or nil -- an explicit /mama s 0: don't ask for a slot at login
  local cap = self:TeamCap()
  if cap and n > cap then self:SetTeamCap(nil) end -- joining a bigger team
  self.slotPicked = fromPrompt -- a guess: moves when the master says another member holds it (see RecordMember)
  if n == 0 then
    self:SetOwnSlot()
    self:Fire("TEAM_CHANGED") -- hides the status window
    self:Print("slot cleared, team features are off in this window")
    return
  end
  local tok = self:Token()
  self:SetOwnSlot()
  self:Fire("TEAM_CHANGED")
  if n == 1 then
    self:ClaimToken()
    self:SetOwnSlot()
    self:Print(
      "this window is slot 1 (team master). Copy the token (Ctrl-C), then paste it in the other windows after /mama s N")
    self:ShowTokenDialog("copy")
    self:Announce(true)
  else
    if tok and tok.master == self.myName then
      self:SetToken(nil) -- we were the master before; need the new master's token
      tok = nil
    end
    self:Print("this window is slot %d", n)
    self:Fire('TEAM_CHANGED')
    if tok then
      self:Announce(true)
      -- the kept token may be an older team's (e.g. from another character of this account): offer to replace it
      if not fromPrompt then
        self:ShowTokenDialog("paste", ("Current team master: %s (Escape keeps it)."):format(tok.master))
      end
    else
      self:ShowTokenDialog("paste")
    end
  end
end

MF:AddCommand("s", function(self, rest)
  local n = tonumber(rest)
  if not n or n < 0 or n > self.maxSlot or n ~= math.floor(n) then
    self:Error("use /mama s N with N from 0 to %d (0 turns it off); %q is not valid", self.maxSlot, rest)
    return
  end
  self:SetSlot(n)
end, "s N - set this window's slot (once per window: 1 = master window shows the token, others paste it)")

MF:AddCommand("token", function(self, rest)
  if rest == "new" then
    if self.db.slot ~= 1 then
      self:Error("only slot 1 makes a new token (/mama s 1 first to make this window the team master)")
      return
    end
    self:SetToken(self:MakeToken(self.myName))
    wipe(self.db.slots)
    self:SetTeamCap(nil)
    self:SetOwnSlot()
    self:Fire("TEAM_CHANGED")
    self:ShowTokenDialog("copy")
  elseif rest ~= "" then
    local ok, err = self:AcceptToken(rest)
    if not ok then self:Error("%s", err) end
  elseif self.db.slot == 1 and self:Token() then
    self:ClaimToken()
    self:ShowTokenDialog("copy")
  else
    self:ShowTokenDialog("paste")
  end
end, "token [new|<token>] - show the token (slot 1), paste one (other slots), or make a new one (slot 1)")
