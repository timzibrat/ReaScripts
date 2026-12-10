-- @description Renumber track groups: moves group membership and group names from old numbers to new ones
-- @author Zibrat Studio
-- @version 1.0
-- @changelog
--   v1.0 + first version (built for the Kristusovi MX template, Dec 2026)
-- @about
--   REAPER can't reorder the Grouping Matrix: it always lists groups 1-64 in number order.
--   This script renumbers groups instead. Edit the MAP below (old number = new number),
--   run it once, and every track keeps exactly the same groups, just under the new numbers.
--   It moves all group parameters (volume VCA lead/follow, mute, solo, pan, record arm, ...)
--   on every track including the master, and the group names.
--   Group colours can't be reached by the API: they stay on the old numbers.
--   Ctrl+Z undoes the membership changes. Group names are not part of undo, so run it
--   on a copy of the project first.

local r = reaper

-- SETTINGS ----------------------------------------------------------------
-- old group number = new group number (1-64). Groups not listed stay where they are.
local MAP = {
  -- section VCAs (new 10-18)
  [49] = 10,  -- STR VCA
  [47] = 11,  -- WW VCA
  [48] = 12,  -- BRS VCA
  [50] = 13,  -- KEYS VCA
  [51] = 14,  -- PRC VCA
  [52] = 15,  -- VOX choir VCA
  [46] = 16,  -- VOX solo VCA
  [53] = 17,  -- SYNTH VCA
  [54] = 18,  -- WI VCA
  -- strings layers (new 19-22)
  [6] = 19,   -- STR cls
  [7] = 20,   -- STR amb
  [8] = 21,   -- STR shrt
  [9] = 22,   -- STR live
  -- string rows, the MIDI tracks (new 23-27)
  [1] = 23,   -- Vi1
  [2] = 24,   -- Vi2
  [3] = 25,   -- Va
  [4] = 26,   -- Vc
  [5] = 27,   -- Cb
  -- woodwind families (new 28-31)
  [59] = 28,  -- flutes
  [57] = 29,  -- oboes
  [56] = 30,  -- clarinets
  [55] = 31,  -- bassoons
  -- brass families (new 32-36)
  [60] = 32,  -- live horns
  [64] = 33,  -- horns
  [63] = 34,  -- trumpets
  [62] = 35,  -- trombones
  [61] = 36,  -- low brass
}
local ASK_FIRST = true   -- show what will happen and ask before changing anything
-- --------------------------------------------------------------------------

local TITLE = "Renumber track groups"
local PARAMS = {
  "VOLUME_LEAD", "VOLUME_FOLLOW", "VOLUME_VCA_LEAD", "VOLUME_VCA_FOLLOW",
  "PAN_LEAD", "PAN_FOLLOW", "WIDTH_LEAD", "WIDTH_FOLLOW",
  "MUTE_LEAD", "MUTE_FOLLOW", "SOLO_LEAD", "SOLO_FOLLOW",
  "RECARM_LEAD", "RECARM_FOLLOW", "POLARITY_LEAD", "POLARITY_FOLLOW",
  "AUTOMODE_LEAD", "AUTOMODE_FOLLOW",
  "VOLUME_REVERSE", "PAN_REVERSE", "WIDTH_REVERSE",
  "NO_LEAD_WHEN_FOLLOW", "VOLUME_VCA_FOLLOW_ISPREFX",
}

local function msg(t) r.ShowMessageBox(t, TITLE, 0) end

-- Check the MAP: numbers 1-64, no two groups sent to the same new number
local targets = {}
for old, new in pairs(MAP) do
  if type(old) ~= "number" or type(new) ~= "number" or old < 1 or old > 64 or new < 1 or new > 64 then
    msg("The MAP has a number outside 1-64 (" .. tostring(old) .. " = " .. tostring(new) .. ").")
    return
  end
  if targets[new] then
    msg("Two old groups (" .. targets[new] .. " and " .. old .. ") are sent to the same new number " .. new .. ".")
    return
  end
  targets[new] = old
end

-- Every track, master first
local tracks = { r.GetMasterTrack(0) }
for i = 0, r.CountTracks(0) - 1 do tracks[#tracks + 1] = r.GetTrack(0, i) end

-- Read a track's membership for one parameter as one 64-bit mask (bit 0 = group 1)
local function read_bits(tr, param)
  local lo = r.GetSetTrackGroupMembership(tr, param, 0, 0) or 0
  local hi = r.GetSetTrackGroupMembershipHigh(tr, param, 0, 0) or 0
  return (math.tointeger(lo) or 0) | ((math.tointeger(hi) or 0) << 32)
end

local function remap_bits(bits)
  local out = 0
  for b = 0, 63 do
    if (bits >> b) & 1 == 1 then
      local new = MAP[b + 1]
      out = out | (1 << ((new and (new - 1)) or b))
    end
  end
  return out
end

-- Pass 1: which groups are in use, and what would change
local used = {}          -- group number -> true
local changes = {}       -- { {track, param, oldbits, newbits}, ... }
local changed_tracks = {}
for _, tr in ipairs(tracks) do
  for _, p in ipairs(PARAMS) do
    local bits = read_bits(tr, p)
    if bits ~= 0 then
      for b = 0, 63 do if (bits >> b) & 1 == 1 then used[b + 1] = true end end
      local nb = remap_bits(bits)
      if nb ~= bits then
        changes[#changes + 1] = { tr, p, bits, nb }
        changed_tracks[tr] = true
      end
    end
  end
end

-- A group that is not in the MAP must not sit on a number another group is moving to
local clashes = {}
for n in pairs(used) do
  if not MAP[n] and targets[n] then clashes[#clashes + 1] = n end
end
if #clashes > 0 then
  table.sort(clashes)
  msg("Group(s) " .. table.concat(clashes, ", ") .. " are in use but not in the MAP, and another group is moving to that number.\n\nAdd them to the MAP (to a free number) and run again. Nothing was changed.")
  return
end

if #changes == 0 then
  msg("Nothing to change: no track uses any of the groups in the MAP.")
  return
end

local ntracks = 0
for _ in pairs(changed_tracks) do ntracks = ntracks + 1 end
local moved = {}
for old, new in pairs(MAP) do if used[old] then moved[#moved + 1] = old .. "->" .. new end end
table.sort(moved, function(a, b) return tonumber(a:match("^(%d+)")) < tonumber(b:match("^(%d+)")) end)

if ASK_FIRST then
  local text = string.format("%d groups will be renumbered on %d tracks:\n\n%s\n\nGroup names move with them. Group colours stay on the old numbers.\nRun it on a copy of the project first.\n\nContinue?",
    #moved, ntracks, table.concat(moved, "  "))
  if r.ShowMessageBox(text, TITLE, 4) ~= 6 then return end
end

-- Group names: read all 64 before touching anything
local names_old, names_new = {}, {}
for n = 1, 64 do
  local _, name = r.GetSetProjectInfo_String(0, "TRACK_GROUP_NAME:" .. n, "", false)
  names_old[n] = name or ""
  names_new[n] = names_old[n]
end
for old in pairs(MAP) do names_new[old] = "" end
for old, new in pairs(MAP) do names_new[new] = names_old[old] end

r.Undo_BeginBlock()
r.PreventUIRefresh(1)

for _, c in ipairs(changes) do
  local tr, p, nb = c[1], c[2], c[4]
  r.GetSetTrackGroupMembership(tr, p, 0xFFFFFFFF, nb & 0xFFFFFFFF)
  r.GetSetTrackGroupMembershipHigh(tr, p, 0xFFFFFFFF, (nb >> 32) & 0xFFFFFFFF)
end

for n = 1, 64 do
  if names_new[n] ~= names_old[n] then
    r.GetSetProjectInfo_String(0, "TRACK_GROUP_NAME:" .. n, names_new[n], true)
  end
end

r.PreventUIRefresh(-1)
r.UpdateArrange()
r.TrackList_AdjustWindows(false)
r.Undo_EndBlock(TITLE, -1)

msg(string.format("Done: %d groups renumbered on %d tracks.\nOpen the Grouping Matrix to check, then save.", #moved, ntracks))
