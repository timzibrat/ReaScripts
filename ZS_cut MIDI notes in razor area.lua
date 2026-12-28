-- @description Cut MIDI notes in the razor area (shorten notes from the arrange view)
-- @author Zibrat Studio
-- @version 1.0
-- @changelog
--   v1.0 + first version
-- @about
--   Splits the MIDI notes at the edges of the razor area and deletes what's inside it.
--   A note that rings into the area ends at its left edge, a note that starts inside and
--   rings past it starts at the right edge, a note across the whole area becomes two.
--   The items themselves, the CCs and muted notes stay as they are. Articulations
--   (notation text on a note) go with their note. Works on all tracks with a razor area.

------------------------------ SETTINGS ------------------------------
local MIN_LEFTOVER_MS = 30 -- a piece shorter than this is deleted too (e.g. what a legato overlap leaves behind)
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

local function key(ppq, chan, pitch) return string.format("%d:%d:%d", round(ppq), chan, pitch) end

-- Notation events of notes (articulations): { {idx=, key=, sel=, muted=, msg=}, ... }
local function note_texts(take)
  local list = {}
  local _, _, _, count = r.MIDI_CountEvts(take)
  for i = 0, count - 1 do
    local ok, sel, muted, ppq, typ, msg = r.MIDI_GetTextSysexEvt(take, i)
    if ok and typ == 15 then
      local chan, pitch = msg:match("^NOTE (%d+) (%d+)")
      if chan then
        list[#list + 1] = { idx = i, key = key(ppq, tonumber(chan), tonumber(pitch)), sel = sel, muted = muted, msg = msg }
      end
    end
  end
  return list
end

-- What's left of a note after taking the areas out: { {s,e}, ... }, or nil if no area touches it
local function leftovers(take, s, e, ranges)
  local pieces, touched = { { s, e } }, false
  for _, a in ipairs(ranges) do
    local new = {}
    for _, p in ipairs(pieces) do
      if a.e <= p[1] or a.s >= p[2] then
        new[#new + 1] = p
      else
        touched = true
        if a.s > p[1] then new[#new + 1] = { p[1], a.s } end
        if a.e < p[2] then new[#new + 1] = { a.e, p[2] } end
      end
    end
    pieces = new
  end
  if not touched then return end
  local keep = {}
  for _, p in ipairs(pieces) do
    local len = r.MIDI_GetProjTimeFromPPQPos(take, p[2]) - r.MIDI_GetProjTimeFromPPQPos(take, p[1])
    if len * 1000 >= MIN_LEFTOVER_MS then keep[#keep + 1] = p end
  end
  return keep
end

local function plan(job)
  local take, edits = job.take, {}
  local vis_s = r.MIDI_GetPPQPosFromProjTime(take, job.s)
  local vis_e = r.MIDI_GetPPQPosFromProjTime(take, job.e)
  local ranges = {}
  for _, a in ipairs(job.areas) do
    ranges[#ranges + 1] = {
      s = round(r.MIDI_GetPPQPosFromProjTime(take, a.s)),
      e = round(r.MIDI_GetPPQPosFromProjTime(take, a.e)),
    }
  end
  local _, count = r.MIDI_CountEvts(take)
  for i = 0, count - 1 do
    local _, sel, muted, s, e, chan, pitch, vel = r.MIDI_GetNote(take, i)
    if not muted and s < vis_e and e > vis_s then -- only what's visible in the item
      local pieces = leftovers(take, s, e, ranges)
      if pieces then
        edits[#edits + 1] = { idx = i, sel = sel, s = s, e = e, chan = chan, pitch = pitch, vel = vel, pieces = pieces }
      end
    end
  end
  return edits
end

local function apply(take, edits)
  local texts = {}
  for _, t in ipairs(note_texts(take)) do
    texts[t.key] = texts[t.key] or {}
    table.insert(texts[t.key], t)
  end

  -- last note first: note starts only move right, so the indexes still to come stay valid
  for i = #edits, 1, -1 do
    local n = edits[i]
    local p = n.pieces[1]
    if p then
      r.MIDI_SetNote(take, n.idx, nil, nil, p[1], p[2], nil, nil, nil, true)
    else
      r.MIDI_DeleteNote(take, n.idx)
    end
  end
  for _, n in ipairs(edits) do
    for k = 2, #n.pieces do
      r.MIDI_InsertNote(take, n.sel, false, n.pieces[k][1], n.pieces[k][2], n.chan, n.pitch, n.vel, true)
    end
  end
  r.MIDI_Sort(take)

  -- articulations: remove them where no note starts any more, add them to the new starts
  local gone = {}
  for _, n in ipairs(edits) do
    if not n.pieces[1] or n.pieces[1][1] ~= n.s then gone[key(n.s, n.chan, n.pitch)] = true end
  end
  local now, present = note_texts(take), {}
  for i = #now, 1, -1 do
    if gone[now[i].key] then r.MIDI_DeleteTextSysexEvt(take, now[i].idx) else present[now[i].key] = true end
  end
  for _, n in ipairs(edits) do
    for _, p in ipairs(n.pieces) do
      local new_key = key(p[1], n.chan, n.pitch)
      if p[1] ~= n.s and not present[new_key] then
        for _, t in ipairs(texts[key(n.s, n.chan, n.pitch)] or {}) do
          r.MIDI_InsertTextSysexEvt(take, t.sel, t.muted, p[1], 15, t.msg)
        end
      end
    end
  end
  r.MIDI_Sort(take)
end

local jobs, any_area = razor_jobs()
local changed = 0
for _, job in ipairs(jobs) do
  local edits = plan(job) -- planned right before the edit, so pooled items are never cut from old data
  if #edits > 0 then
    if changed == 0 then
      r.Undo_BeginBlock()
      r.PreventUIRefresh(1)
    end
    apply(job.take, edits)
    changed = changed + #edits
  end
end

if changed > 0 then
  r.PreventUIRefresh(-1)
  r.UpdateArrange()
  r.Undo_EndBlock("Cut MIDI notes in razor area", -1)
else
  tip(any_area and "No MIDI notes in the razor area" or "No razor area")
  r.defer(function() end) -- no undo point
end
