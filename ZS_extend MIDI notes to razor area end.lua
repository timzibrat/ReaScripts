-- @description Extend MIDI notes to the right edge of the razor area
-- @author Zibrat Studio
-- @version 1.0
-- @changelog
--   v1.0 + first version
-- @about
--   Every MIDI note in the razor area is lengthened to the area's right edge. Notes that
--   already ring past it stay as they are (nothing gets shorter). A note stops early if the
--   same pitch is played again before the edge, and at the end of its item.
--   Muted notes are ignored. Works on all tracks with a razor area.

------------------------------ SETTINGS ------------------------------
local MIN_INSIDE_MS = 30 -- a note from before the area must ring this far into it to count (skips legato overlaps)
local REPEAT_GAP_MS = 30 -- if the same pitch follows, end this much before it
----------------------------------------------------------------------

local r = reaper

local function round(x) return math.floor(x + 0.5) end

local function tip(text)
  local x, y = r.GetMousePosition()
  r.TrackCtl_SetToolTip(text, x + 16, y + 16, true)
end

-- MIDI takes under razor areas: { {take=, s=, e= (item edges, seconds), areas={{s,e},...}}, ... }
-- Envelope areas are skipped; on fixed lanes only the lanes under the area count.
local function razor_jobs()
  local jobs, any_area = {}, false
  for t = 0, r.CountTracks(0) - 1 do
    local track = r.GetTrack(0, t)
    local _, str = r.GetSetMediaTrackInfo_String(track, "P_RAZOREDITS_EXT", "", false)
    local areas = {}
    for area in str:gmatch("[^,]+") do
      local f = {}
      for w in area:gmatch("%S+") do f[#f + 1] = w end
      local s, e = tonumber(f[1]), tonumber(f[2])
      if s and e and e > s and (not f[3] or f[3] == '""') then
        areas[#areas + 1] = { s = s, e = e, top = tonumber(f[4]) or -1, bottom = tonumber(f[5]) or 2 }
        any_area = true
      end
    end
    table.sort(areas, function(a, b) return a.s < b.s end)
    for i = 0, (#areas > 0 and r.CountTrackMediaItems(track) or 0) - 1 do
      local item = r.GetTrackMediaItem(track, i)
      local take = r.GetActiveTake(item)
      if take and r.TakeIsMIDI(take) and r.GetMediaItemInfo_Value(item, "B_MUTE") == 0 then
        local pos = r.GetMediaItemInfo_Value(item, "D_POSITION")
        local fin = pos + r.GetMediaItemInfo_Value(item, "D_LENGTH")
        local mid = r.GetMediaItemInfo_Value(item, "F_FREEMODE_Y") + r.GetMediaItemInfo_Value(item, "F_FREEMODE_H") / 2
        local hit = {}
        for _, a in ipairs(areas) do
          if a.s < fin and a.e > pos and mid > a.top and mid < a.bottom then hit[#hit + 1] = a end
        end
        if #hit > 0 then jobs[#jobs + 1] = { take = take, s = pos, e = fin, areas = hit } end
      end
    end
  end
  return jobs, any_area
end

-- New note ends for one take: { {idx=, e=}, ... }
local function plan(job)
  local take = job.take
  local function ppq(time) return round(r.MIDI_GetPPQPosFromProjTime(take, time)) end
  local function time(pos) return r.MIDI_GetProjTimeFromPPQPos(take, pos) end
  local vis_s, vis_e = ppq(job.s), ppq(job.e)

  local notes, starts = {}, {} -- starts: note starts per channel + pitch
  local _, count = r.MIDI_CountEvts(take)
  for i = 0, count - 1 do
    local _, _, muted, s, e, chan, pitch = r.MIDI_GetNote(take, i)
    if not muted then
      local k = chan * 128 + pitch
      starts[k] = starts[k] or {}
      table.insert(starts[k], s)
      if s < vis_e and e > vis_s then notes[#notes + 1] = { idx = i, s = s, e = e, old = e, k = k } end
    end
  end

  for _, a in ipairs(job.areas) do
    local a_s, a_e = ppq(a.s), math.min(ppq(a.e), vis_e)
    for _, n in ipairs(notes) do
      local inside = n.s < a_e and n.e > a_s
        and (n.s >= a_s or (time(n.e) - time(a_s)) * 1000 > MIN_INSIDE_MS)
      if inside then
        local new_e, next_same = a_e, nil
        for _, s in ipairs(starts[n.k]) do
          if s > n.s and s <= a_e and (not next_same or s < next_same) then next_same = s end
        end
        if next_same then new_e = math.min(new_e, ppq(time(next_same) - REPEAT_GAP_MS / 1000)) end
        if new_e > n.e then n.e = new_e end
      end
    end
  end

  local edits = {}
  for _, n in ipairs(notes) do
    if n.e ~= n.old then edits[#edits + 1] = { idx = n.idx, e = n.e } end
  end
  return edits
end

local jobs, any_area = razor_jobs()
local changed = 0
for _, job in ipairs(jobs) do
  local edits = plan(job)
  if #edits > 0 then
    if changed == 0 then
      r.Undo_BeginBlock()
      r.PreventUIRefresh(1)
    end
    for _, n in ipairs(edits) do
      r.MIDI_SetNote(job.take, n.idx, nil, nil, nil, n.e, nil, nil, nil, true)
    end
    r.MIDI_Sort(job.take)
    changed = changed + #edits
  end
end

if changed > 0 then
  r.PreventUIRefresh(-1)
  r.UpdateArrange()
  r.Undo_EndBlock("Extend MIDI notes to razor area end", -1)
else
  tip(any_area and "No MIDI notes to extend in the razor area" or "No razor area")
  r.defer(function() end) -- no undo point
end
