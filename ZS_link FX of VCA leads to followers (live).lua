-- @description Link FX of VCA leads to followers (live): the FX on the selected VCA lead tracks drive the same FX on their VCA followers, as exact copies
-- @author Zibrat Studio
-- @version 1.3
-- @changelog
--   v1.3 * The list of linked leads at start is a dialog you close yourself (SHOW_LEADS_DIALOG); not shown twice
--          when the confirm dialog already listed them.
--   v1.2 + The start tooltip lists the linked leads by name, with their follower count (TIP_SECONDS).
--   v1.1 + The linked VCA leads are remembered in the project: set up once, then just run it with nothing selected.
--        + Selected VCA leads that aren't linked yet are added; selecting only already-linked leads offers to unlink them.
--        * The dialog only appears when something will be copied/replaced or leads are added (ALWAYS_CONFIRM).
--   v1.0 + first version (replaces js_Track FX grouping for "EQ a whole section via its VCA")
-- @about
--   SET UP: select one or more VCA lead tracks and run. They're saved in the project (saved with the .rpp).
--   NEXT TIME: run it with no VCA lead selected; it starts with the saved leads.
--   ADD: select the new VCA lead(s) and run.  UNLINK: select only linked leads, run, answer Yes.
--   (Unlinking leaves the followers' FX where they are, just no longer linked.)
--   While it runs (toolbar button lit):
--     - Every FX on a lead is kept as an EXACT copy on that lead's VCA followers (same name = same FX).
--     - A follower that doesn't have the FX gets a copy (end of its chain, see INSERT_AT_END).
--     - Turning a knob on the lead moves the followers at once; undo, presets, bypass and added/removed
--       EQ bands are picked up within a quarter second.
--   Only the linked leads are watched, so the script reads a few dozen parameters, not the whole project.
--   It makes no undo points of its own while you tweak. Only copying an FX onto followers makes one
--   ("VCA FX link: copy FX to VCA followers").
--   Matching is by FX name as shown in the chain (renamed FX keep their new name when copied).
--   RENAME THE LEAD FX FIRST (e.g. "VCA EQ") if followers have their own FX of the same plugin, or the
--   followers' own instance gets overwritten. The start dialog shows what will be touched.
--   Not linked: removing an FX from the lead (followers keep theirs), FX on followers that are themselves
--   VCA leads (nested VCAs, see SKIP_NESTED_LEADS). Automation on the lead FX is followed only roughly
--   during playback and NOT in an offline render, so don't automate linked FX.
--   Stop: run the action again and choose "Terminate instances" (tick "Remember").
--   Needs REAPER 7 (GetTouchedOrFocusedFX).

local r = reaper

-- ---- SETTINGS --------------------------------------------------------------
local SCAN_INTERVAL_S    = 0.25   -- full check of the lead FX (undo, presets, bypass, bands added/removed)
local FOLLOWER_REFRESH_S = 2.0    -- re-read who follows each lead (group changes, new tracks)
local ADD_MISSING_FX     = true   -- copy a lead FX onto followers that don't have it yet
local INSERT_AT_END      = true   -- where those copies go: true = end of the chain, false = start
local SKIP_NESTED_LEADS  = true   -- a follower that is itself a VCA lead (no audio) is left alone
local ONLY_FX_NAMED      = {}     -- e.g. {"VCA EQ", "VCA Comp"}; empty = every FX on the lead
local IDLE_QUIT_MIN      = 0      -- stop after this many minutes without a change; 0 = never
local ALWAYS_CONFIRM     = false  -- false = dialog only when FX get copied/replaced or leads are added
local SHOW_LEADS_DIALOG  = true   -- at start, list the linked leads in a dialog you close yourself
local TIP_SECONDS        = 5      -- if SHOW_LEADS_DIALOG = false: tooltip instead, for this long
-- --------------------------------------------------------------------------

local proj = r.EnumProjects(-1)
local leads = {}          -- list of lead records
local leadByTrack = {}    -- lead track -> lead record
local lastChange = r.time_precise()
local lastScan, lastRefresh = 0, 0
local stuck = nil         -- set when the same copy keeps being made (see recentlyCopied)

-- Safety: a copy that doesn't "take" must not be repeated every scan.
-- More than 4 copies of the same FX onto the same follower within 5 s = something is wrong.
local function recentlyCopied(L, f, key, now)
  L.copied[f] = L.copied[f] or {}
  local c = L.copied[f][key]
  if c and now - c.t < 5 then
    c.n = c.n + 1
  else
    c = { t = now, n = 1 }
    L.copied[f][key] = c
  end
  return c.n > 4
end

local tipUntil = nil
local function tip(msg, seconds)
  local x, y = r.GetMousePosition()
  r.TrackCtl_SetToolTip(msg, x + 15, y + 15, true)
  tipUntil = r.time_precise() + (seconds or 2)
end

local function trackName(tr)
  local _, name = r.GetTrackName(tr)
  return name
end

local function fxName(tr, fx)
  local ok, name = r.TrackFX_GetFXName(tr, fx, "")
  if ok then return name end
end

local function wanted(name)
  if #ONLY_FX_NAMED == 0 then return true end
  for _, n in ipairs(ONLY_FX_NAMED) do
    if name == n then return true end
  end
  return false
end

-- FX on a track, keyed "name#occurrence" (the 2nd "ReaEQ" on a track is "ReaEQ#2").
local function fxKeys(tr, isLead)
  local keys, idxByKey, names, seen = {}, {}, {}, {}
  local inst = isLead and r.TrackFX_GetInstrument(tr) or -2
  for fx = 0, r.TrackFX_GetCount(tr) - 1 do
    local name = fxName(tr, fx)
    if name and fx ~= inst and (not isLead or wanted(name)) then
      seen[name] = (seen[name] or 0) + 1
      local key = name .. "#" .. seen[name]
      keys[#keys + 1] = key
      idxByKey[key] = fx
      names[key] = name
    end
  end
  return keys, idxByKey, names
end

local function vcaBits(tr, flag)
  return r.GetSetTrackGroupMembership(tr, flag, 0, 0), r.GetSetTrackGroupMembershipHigh(tr, flag, 0, 0)
end

local function refreshFollowers(L)
  local lo, hi = vcaBits(L.track, "VOLUME_VCA_LEAD")
  local list = {}
  for i = 0, r.CountTracks(proj) - 1 do
    local tr = r.GetTrack(proj, i)
    if tr ~= L.track then
      local flo, fhi = vcaBits(tr, "VOLUME_VCA_FOLLOW")
      if (flo & lo) ~= 0 or (fhi & hi) ~= 0 then
        local nested = false
        if SKIP_NESTED_LEADS then
          local llo, lhi = vcaBits(tr, "VOLUME_VCA_LEAD")
          nested = llo ~= 0 or lhi ~= 0
        end
        if not nested then list[#list + 1] = tr end
      end
    end
  end
  L.followers = list
end

local function setFollower(f, fi, vals, params, n)
  if params then
    for _, p in ipairs(params) do r.TrackFX_SetParamNormalized(f, fi, p, vals[p]) end
  else
    for p = 0, n - 1 do r.TrackFX_SetParamNormalized(f, fi, p, vals[p]) end
  end
end

-- Full check of every lead FX; pushes changes, collects copies to make.
local function scan()
  local now = r.time_precise()
  local replaces, inserts = {}, {}

  for li = #leads, 1, -1 do
    local L = leads[li]
    if not r.ValidatePtr2(proj, L.track, "MediaTrack*") then
      leadByTrack[L.track] = nil
      table.remove(leads, li)
    else
      local keys, idxByKey, names = fxKeys(L.track, true)
      L.names, L.keyByIdx = names, {}
      for k, i in pairs(idxByKey) do L.keyByIdx[i] = k end

      L.fmap = {}
      for _, f in ipairs(L.followers) do
        if r.ValidatePtr2(proj, f, "MediaTrack*") then
          local _, fIdx = fxKeys(f, false)
          L.fmap[f] = fIdx
        end
      end

      for _, key in ipairs(keys) do
        local fx = idxByKey[key]
        local n = r.TrackFX_GetNumParams(L.track, fx)
        local en = r.TrackFX_GetEnabled(L.track, fx)
        local snap = L.snap[key]
        local fresh = (not snap) or snap.n ~= n
        local vals, changed = {}, {}
        for p = 0, n - 1 do
          local v = r.TrackFX_GetParamNormalized(L.track, fx, p)
          vals[p] = v
          if not fresh and snap.vals[p] ~= v then changed[#changed + 1] = p end
        end
        local enChanged = fresh or snap.en ~= en
        if snap and (#changed > 0 or enChanged) then lastChange = now end
        L.snap[key] = { n = n, vals = vals, en = en }

        for f, fIdx in pairs(L.fmap) do
          local fi = fIdx[key]
          if not fi then
            if ADD_MISSING_FX and recentlyCopied(L, f, key, now) then
              stuck = trackName(f) .. " / " .. names[key]
            elseif ADD_MISSING_FX then
              inserts[#inserts + 1] = { src = L.track, fx = fx, f = f }
            end
          elseif r.TrackFX_GetNumParams(f, fi) ~= n then
            if recentlyCopied(L, f, key, now) then
              stuck = trackName(f) .. " / " .. names[key]
            else
              replaces[#replaces + 1] = { src = L.track, fx = fx, f = f, at = fi }
            end
          else
            if fresh then
              setFollower(f, fi, vals, nil, n)
            elseif #changed > 0 then
              setFollower(f, fi, vals, changed, n)
            end
            if enChanged and r.TrackFX_GetEnabled(f, fi) ~= en then r.TrackFX_SetEnabled(f, fi, en) end
          end
        end
      end
    end
  end

  if #replaces + #inserts > 0 then
    r.Undo_BeginBlock2(proj)
    r.PreventUIRefresh(1)
    for _, op in ipairs(replaces) do            -- same slot, so other indexes don't move
      r.TrackFX_Delete(op.f, op.at)
      r.TrackFX_CopyToTrack(op.src, op.fx, op.f, op.at, false)
    end
    for _, op in ipairs(inserts) do
      local at = INSERT_AT_END and r.TrackFX_GetCount(op.f) or 0
      r.TrackFX_CopyToTrack(op.src, op.fx, op.f, at, false)
    end
    r.PreventUIRefresh(-1)
    r.Undo_EndBlock2(proj, "VCA FX link: copy FX to VCA followers", -1)
    lastChange = now
  end
end

-- Between scans: the knob being turned right now goes straight to the followers.
local function fastPath()
  local ok, tIdx, itemIdx, _, fxIdx, parm = r.GetTouchedOrFocusedFX(0)
  if not ok or itemIdx ~= -1 or tIdx < 0 or fxIdx >= 0x1000000 then return end
  local tr = r.GetTrack(proj, tIdx)
  local L = tr and leadByTrack[tr]
  if not L or not L.keyByIdx then return end
  local key = L.keyByIdx[fxIdx]
  local snap = key and L.snap[key]
  if not snap or parm >= snap.n then return end
  if fxName(tr, fxIdx) ~= L.names[key] then return end   -- chain changed since the last scan
  local v = r.TrackFX_GetParamNormalized(tr, fxIdx, parm)
  if v == snap.vals[parm] then return end
  snap.vals[parm] = v
  lastChange = r.time_precise()
  for f, fIdx in pairs(L.fmap) do
    local fi = fIdx[key]
    if fi and r.ValidatePtr2(proj, f, "MediaTrack*") and fxName(f, fi) == L.names[key] then
      r.TrackFX_SetParamNormalized(f, fi, parm, v)
    end
  end
end

local function loop()
  if not r.ValidatePtr(proj, "ReaProject*") then return end   -- project tab closed
  local now = r.time_precise()
  if r.EnumProjects(-1) == proj then                          -- paused while another tab is active
    if now - lastRefresh >= FOLLOWER_REFRESH_S then
      for _, L in ipairs(leads) do
        if r.ValidatePtr2(proj, L.track, "MediaTrack*") then refreshFollowers(L) end
      end
      lastRefresh = now
    end
    fastPath()
    if now - lastScan >= SCAN_INTERVAL_S then
      scan()
      lastScan = now
    end
  end
  if tipUntil and now > tipUntil then
    r.TrackCtl_SetToolTip("", 0, 0, false)
    tipUntil = nil
  end
  if stuck then
    r.MB("Stopped: the copy of\n" .. stuck .. "\ndidn't stick (it would be copied again and again).\nTell Rea.", "VCA FX link", 0)
    return
  end
  if #leads == 0 then return end
  if IDLE_QUIT_MIN > 0 and now - lastChange > IDLE_QUIT_MIN * 60 then return end
  r.defer(loop)
end

-- ---- Saved leads (per project, stored in the .rpp) --------------------------
local EXT_SECTION, EXT_KEY = "ZS_VCAFXLink", "leads"

local function isVcaLead(tr)
  local lo, hi = vcaBits(tr, "VOLUME_VCA_LEAD")
  return lo ~= 0 or hi ~= 0
end

local function loadSaved()
  local _, s = r.GetProjExtState(proj, EXT_SECTION, EXT_KEY)
  local wantedGUID, list = {}, {}
  for guid in (s or ""):gmatch("%S+") do wantedGUID[guid] = true end
  if next(wantedGUID) then
    for i = 0, r.CountTracks(proj) - 1 do
      local tr = r.GetTrack(proj, i)
      if wantedGUID[r.GetTrackGUID(tr)] and isVcaLead(tr) then list[#list + 1] = tr end
    end
  end
  return list
end

local function saveList(list)
  local g = {}
  for _, tr in ipairs(list) do g[#g + 1] = r.GetTrackGUID(tr) end
  r.SetProjExtState(proj, EXT_SECTION, EXT_KEY, table.concat(g, " "))
end

-- What starting would do for one lead: dialog lines + number of copies/replacements.
local function plan(L)
  local lines, work = {}, 0
  local keys, idxByKey, names = fxKeys(L.track, true)
  lines[#lines + 1] = trackName(L.track) .. "  (" .. #L.followers .. " followers)"
  if #keys == 0 then lines[#lines + 1] = "    no FX yet: FX you add here get copied to the followers" end
  local fmaps = {}
  for _, f in ipairs(L.followers) do
    local _, fIdx = fxKeys(f, false)
    fmaps[f] = fIdx
  end
  for _, key in ipairs(keys) do
    local n = r.TrackFX_GetNumParams(L.track, idxByKey[key])
    local linked, missing, replaced = 0, 0, 0
    for f, fIdx in pairs(fmaps) do
      local fi = fIdx[key]
      if not fi then missing = missing + 1
      elseif r.TrackFX_GetNumParams(f, fi) ~= n then replaced = replaced + 1
      else linked = linked + 1 end
    end
    local occ = key:match("#(%d+)$")
    local label = names[key] .. (occ ~= "1" and (" (" .. occ .. ")") or "")
    local s = "    " .. label .. ": " .. linked .. " synced to the lead"
    if missing > 0 then s = s .. ", " .. missing .. (ADD_MISSING_FX and " get a copy" or " skipped (no copy)") end
    if replaced > 0 then s = s .. ", " .. replaced .. " replaced (different band/param count)" end
    lines[#lines + 1] = s
    work = work + replaced + (ADD_MISSING_FX and missing or 0)
  end
  return lines, work
end

local function start()
  local list = loadSaved()
  local inList = {}
  for _, tr in ipairs(list) do inList[tr] = true end

  local selNew, selLinked, skipped = {}, {}, 0
  for i = 0, r.CountSelectedTracks(proj) - 1 do
    local tr = r.GetSelectedTrack(proj, i)
    if not isVcaLead(tr) then skipped = skipped + 1
    elseif inList[tr] then selLinked[#selLinked + 1] = tr
    else selNew[#selNew + 1] = tr end
  end

  -- Only already-linked leads selected: offer to unlink them.
  if #selLinked > 0 and #selNew == 0 then
    local nm = {}
    for _, tr in ipairs(selLinked) do nm[#nm + 1] = "    " .. trackName(tr) end
    local a = r.MB("Already linked:\n" .. table.concat(nm, "\n")
      .. "\n\nYes = unlink them (their followers keep the FX as they are now)"
      .. "\nNo = keep them, just start the link", "VCA FX link", 3)
    if a == 2 then return false end
    if a == 6 then
      local keep = {}
      for _, tr in ipairs(selLinked) do inList[tr] = nil end
      for _, tr in ipairs(list) do if inList[tr] then keep[#keep + 1] = tr end end
      list = keep
      saveList(list)
      if #list == 0 then
        r.MB("No VCA leads are linked in this project any more.", "VCA FX link", 0)
        return false
      end
    end
  end

  for _, tr in ipairs(selNew) do list[#list + 1] = tr end
  if #list == 0 then
    r.MB("Select one or more VCA lead tracks first.\n\nThey're remembered in this project, so next time just run it.", "VCA FX link", 0)
    return false
  end

  for _, tr in ipairs(list) do
    local L = { track = tr, snap = {}, followers = {}, copied = {} }
    refreshFollowers(L)
    leads[#leads + 1] = L
    leadByTrack[tr] = L
  end

  local lines, work = {}, 0
  for _, L in ipairs(leads) do
    local l, w = plan(L)
    for _, s in ipairs(l) do lines[#lines + 1] = s end
    work = work + w
  end
  local confirmed = false
  if ALWAYS_CONFIRM or work > 0 or #selNew > 0 then
    confirmed = true
    if #selNew > 0 then lines[#lines + 1] = "\n" .. #selNew .. " new lead(s) will be added to this project's link list." end
    if skipped > 0 then lines[#lines + 1] = skipped .. " selected track(s) are not VCA leads and are ignored." end
    lines[#lines + 1] = "\nFollowers' own FX with the same name get overwritten. Rename the lead FX first if that's a risk."
    lines[#lines + 1] = "Start the link?"
    if r.MB(table.concat(lines, "\n"), "VCA FX link", 1) ~= 1 then return false end
  end

  if #selNew > 0 then saveList(list) end
  -- Which leads are linked: a dialog you close yourself (skipped if the confirm dialog above already listed them).
  if not confirmed then
    local nm = {}
    for _, L in ipairs(leads) do nm[#nm + 1] = "    " .. trackName(L.track) .. "  (" .. #L.followers .. " followers)" end
    local msg = "VCA FX link running, " .. #leads .. " lead(s):\n" .. table.concat(nm, "\n")
    if SHOW_LEADS_DIALOG then r.MB(msg, "VCA FX link", 0) else tip(msg, TIP_SECONDS) end
  end
  return true
end

local _, _, sectionID, cmdID = r.get_action_context()
if start() then
  r.SetToggleCommandState(sectionID, cmdID, 1)
  r.RefreshToolbar2(sectionID, cmdID)
  r.atexit(function()
    r.TrackCtl_SetToolTip("", 0, 0, false)
    r.SetToggleCommandState(sectionID, cmdID, 0)
    r.RefreshToolbar2(sectionID, cmdID)
  end)
  loop()
end
