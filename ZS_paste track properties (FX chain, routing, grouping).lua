-- @description Paste properties onto the selected tracks: FX chain (added), routing (replaced), grouping (replaced)
-- @author Zibrat Studio
-- @version 1.1
-- @changelog
--   v1.1 + honours the copy script's SKIP_INSTRUMENTS (the "no instrument" copy variant): instruments are not added
--   v1.0 + first version
-- @about
--   Pair of actions with "ZS_copy track properties (FX chain, routing, grouping)".
--   Select one or more tracks and run this. What the copy action stored is applied to each:
--     FX chain  = the source track's FX are ADDED after the destination's existing FX (REPLACE_FX = true replaces them).
--     Routing   = REPLACED: the destination's sends, receives and hardware outputs are removed, then the
--                 source's are recreated. A source with no routing therefore clears the destination.
--     Grouping  = REPLACED: the destination gets exactly the source's group membership (none = removed from all).
--   A source with no FX adds nothing. Nothing stale is left over from an earlier copy.
--   The source track must still exist (the FX are read from it live). The source itself is skipped if selected.
--   Sends / receives to the destination itself are skipped. Routes to tracks that don't exist in this
--   project (e.g. pasting in another project tab) are skipped and counted; hardware outputs always work.
--   One undo step per run.

local r = reaper

-- ---- SETTINGS --------------------------------------------------------------
local REPLACE_FX = false   -- false: add the source's FX after the existing ones; true: remove the existing ones first
-- --------------------------------------------------------------------------

local TITLE = "Paste track properties"
local FILE = r.GetResourcePath() .. "/ZS_track_properties_clipboard.txt"

local SEND_KEYS = {
  "B_MUTE", "B_PHASE", "B_MONO", "D_VOL", "D_PAN", "D_PANLAW",
  "I_SENDMODE", "I_AUTOMODE", "I_SRCCHAN", "I_DSTCHAN", "I_MIDIFLAGS",
}

local function msg(t) r.ShowMessageBox(t, TITLE, 0) end

-- instrument = VSTi, VST3i, CLAPi, AUi, DXi: REAPER's FX type / name prefix ends in a lowercase "i"
local function is_instrument(tr, fx)
  local ok, t = r.TrackFX_GetNamedConfigParm(tr, fx, "fx_type")
  if ok and t and #t >= 3 and t:sub(-1) == "i" then return true end
  local _, nm = r.TrackFX_GetFXName(tr, fx, "")
  local prefix = nm and nm:match("^(%w+):")
  return prefix ~= nil and #prefix >= 3 and prefix:sub(-1) == "i"
end

-- ---- read the copy ---------------------------------------------------------
local f = io.open(FILE, "rb")
if not f then msg("Nothing copied yet. Run \"ZS_copy track properties\" first.") return end
local content = f:read("*a")
f:close()

local src_guid, src_name = nil, ""
local what = { fx = false, routing = false, grouping = false, mainsend = false, skip_instruments = false }
local routes, groups, mainsend = {}, {}, nil

local first = true
for line in content:gmatch("([^\r\n]+)") do
  if first then
    if line ~= "ZS_TRACK_PROPS_V1" then msg("The saved copy is in an unknown format.") return end
    first = false
  else
    local p = {}
    for field in (line .. "\t"):gmatch("(.-)\t") do p[#p + 1] = field end
    if p[1] == "SRC" then
      src_guid, src_name = p[2], p[3] or ""
    elseif p[1] == "WHAT" then
      what.fx, what.routing, what.grouping, what.mainsend = p[2] == "1", p[3] == "1", p[4] == "1", p[5] == "1"
      what.skip_instruments = p[6] == "1"
    elseif p[1] == "ROUTE" then
      local vals = {}
      for k, v in (p[4] or ""):gmatch("([%w_]+)=([^;]+)") do vals[k] = tonumber(v) end
      routes[#routes + 1] = { cat = tonumber(p[2]), other = p[3], vals = vals }
    elseif p[1] == "GROUP" then
      groups[#groups + 1] = { param = p[2], bits = math.tointeger(tonumber(p[3])) or 0 }
    elseif p[1] == "MAINSEND" then
      mainsend = { tonumber(p[2]), tonumber(p[3]), tonumber(p[4]) }
    end
  end
end
if not src_guid then msg("The saved copy is empty. Run \"ZS_copy track properties\" first.") return end

-- ---- find tracks -----------------------------------------------------------
local function find_track(guid, only_project)
  if guid == nil or guid == "" then return nil end
  local i = 0
  while true do
    local proj = r.EnumProjects(i)
    if not proj then break end
    if (not only_project) or proj == only_project then
      for t = 0, r.CountTracks(proj) - 1 do
        local tr = r.GetTrack(proj, t)
        if r.GetTrackGUID(tr) == guid then return tr, proj end
      end
    end
    i = i + 1
  end
  return nil
end

local function find_in_current(guid)
  if guid == nil or guid == "" then return nil end
  for t = 0, r.CountTracks(0) - 1 do
    local tr = r.GetTrack(0, t)
    if r.GetTrackGUID(tr) == guid then return tr end
  end
  return nil
end

local src = nil
if what.fx then
  src = find_track(src_guid)
  if not src then
    msg("The track you copied from (\"" .. src_name .. "\") no longer exists, so its FX can't be pasted.\nCopy again from another track.")
    return
  end
end

local dests = {}
for i = 0, r.CountSelectedTracks(0) - 1 do
  local tr = r.GetSelectedTrack(0, i)
  if r.GetTrackGUID(tr) ~= src_guid then dests[#dests + 1] = tr end
end
if #dests == 0 then msg("Select the track(s) to paste onto (not the one you copied from).") return end

-- ---- paste -----------------------------------------------------------------
r.Undo_BeginBlock()
r.PreventUIRefresh(1)

local n_fx, n_routes, n_skipped, n_instr = 0, 0, 0, 0

for _, dst in ipairs(dests) do
  -- FX chain: add (or replace)
  if what.fx and src then
    if REPLACE_FX then
      for i = r.TrackFX_GetCount(dst) - 1, 0, -1 do r.TrackFX_Delete(dst, i) end
    end
    for i = 0, r.TrackFX_GetCount(src) - 1 do
      if what.skip_instruments and is_instrument(src, i) then
        n_instr = n_instr + 1
      else
        r.TrackFX_CopyToTrack(src, i, dst, r.TrackFX_GetCount(dst), false)
        n_fx = n_fx + 1
      end
    end
  end

  -- Routing: remove everything, then recreate
  if what.routing then
    for _, cat in ipairs({ 0, -1, 1 }) do
      for i = r.GetTrackNumSends(dst, cat) - 1, 0, -1 do r.RemoveTrackSend(dst, cat, i) end
    end
    for _, rt in ipairs(routes) do
      local idx, owner, ocat
      if rt.cat == 1 then
        idx = r.CreateTrackSend(dst, nil)
        owner, ocat = dst, 1
      else
        local other = find_in_current(rt.other)
        if other and other ~= dst then
          if rt.cat == 0 then
            idx = r.CreateTrackSend(dst, other)
            owner, ocat = dst, 0
          else
            idx = r.CreateTrackSend(other, dst)
            owner, ocat = other, 0
          end
        else
          if not other then n_skipped = n_skipped + 1 end
        end
      end
      if idx and idx >= 0 then
        for _, k in ipairs(SEND_KEYS) do
          if rt.vals[k] ~= nil then r.SetTrackSendInfo_Value(owner, ocat, idx, k, rt.vals[k]) end
        end
        n_routes = n_routes + 1
      end
    end
  end

  if what.mainsend and mainsend then
    r.SetMediaTrackInfo_Value(dst, "B_MAINSEND", mainsend[1])
    r.SetMediaTrackInfo_Value(dst, "C_MAINSEND_OFFS", mainsend[2])
    r.SetMediaTrackInfo_Value(dst, "C_MAINSEND_NCH", mainsend[3])
  end

  -- Grouping: replace
  if what.grouping then
    for _, g in ipairs(groups) do
      r.GetSetTrackGroupMembership(dst, g.param, 0xFFFFFFFF, g.bits & 0xFFFFFFFF)
      r.GetSetTrackGroupMembershipHigh(dst, g.param, 0xFFFFFFFF, (g.bits >> 32) & 0xFFFFFFFF)
    end
  end
end

r.PreventUIRefresh(-1)
r.TrackList_AdjustWindows(false)
r.UpdateArrange()
r.Undo_EndBlock("Paste track properties", -1)

local text = string.format("Pasted onto %d track(s): %d FX added, %d routes", #dests, n_fx, n_routes)
if what.skip_instruments then text = text .. " (instruments left out)" end
if n_skipped > 0 then text = text .. string.format(", %d skipped (track not in this project)", n_skipped) end
local x, y = r.GetMousePosition()
r.TrackCtl_SetToolTip(text, x + 10, y + 10, true)
