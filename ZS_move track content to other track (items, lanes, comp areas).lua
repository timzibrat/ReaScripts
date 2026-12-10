-- @description Move everything on a track (items, fixed lanes, comp areas, lane names) to another track
-- @author Zibrat Studio
-- @version 1.1
-- @changelog
--   v1.1 + source items are removed before the destination is rebuilt (duplicate GUIDs made the
--          move fail with "item count differs"); on failure both tracks are restored and the
--          track chunks are written to ZS_move_debug_*.txt in the REAPER resource folder
--   v1.0 + first version
-- @about
--   Dragging items to another track loses the comp areas and lane settings, because those
--   belong to the track, not to the items. This script copies them over as well:
--   the items, the fixed lanes, the lane solo / play state, the lane names and the comp areas.
--   The destination keeps everything else it has (FX, sends, groups, volume, name, colour).
--
--   How to use: select the track that holds the content and the empty track that should
--   receive it, then run it. Exactly two tracks selected = one pair (the one with items is
--   the source). More than two selected = batch: tracks are paired by name, one with items
--   and one without. Pairs that don't match are listed and skipped.
--
--   Note: the destination track is rebuilt from its track chunk, so its FX reload once.
--   That is harmless for EQs and compressors, but use it on instrument tracks with care.
--   Ctrl+Z undoes it. Test it on one track of a copy of the project first.

local r = reaper

-- SETTINGS ----------------------------------------------------------------
local DELETE_SOURCE_ITEMS = true   -- remove the items from the source track after a successful move
local ASK_FIRST = true             -- list the pairs and ask before changing anything
local DEBUG_DUMP = true            -- if a move fails, write the track chunks to the REAPER resource folder
-- --------------------------------------------------------------------------

local TITLE = "Move track content"

-- track-level lines that describe the lanes (copied from the source)
local LANE_KEYS = { FREEMODE = true, FIXEDLANES = true, LANESOLO = true, LANENAME = true }
-- track-level entries that make up the content (replaced by the source's)
local CONTENT_KEYS = { ITEMLANES = true, LINKEDLANE = true, ITEM = true }

local function msg(t) r.ShowMessageBox(t, TITLE, 0) end

local function track_name(tr)
  local _, n = r.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
  return n or ""
end

local function split_lines(s)
  local t = {}
  for line in (s .. "\n"):gmatch("(.-)\r?\n") do t[#t + 1] = line end
  while #t > 0 and t[#t] == "" do t[#t] = nil end
  return t
end

-- Parse a track chunk into: first line, list of top-level entries, last line.
-- A top-level entry is one line with 2 spaces of indent, or a <BLOCK ... > at that indent.
local function parse_chunk(chunk)
  local lines = split_lines(chunk)
  local first, last = lines[1], lines[#lines]
  local entries = {}
  local i = 2
  while i < #lines do
    local l = lines[i]
    local key = l:match("^  <?([%w_]+)")
    if l:match("^  <") then
      local j = i
      while j < #lines and lines[j] ~= "  >" do j = j + 1 end
      entries[#entries + 1] = { key = key, lines = { table.unpack(lines, i, j) } }
      i = j + 1
    else
      entries[#entries + 1] = { key = key, lines = { l } }
      i = i + 1
    end
  end
  return first, entries, last
end

local function move_content(src, dst)
  local ok1, src_chunk = r.GetTrackStateChunk(src, "", false)
  local ok2, dst_chunk = r.GetTrackStateChunk(dst, "", false)
  if not ok1 or not ok2 then return false, "couldn't read the track chunk" end

  local _, src_entries = parse_chunk(src_chunk)
  local first, dst_entries, last = parse_chunk(dst_chunk)

  local src_lane, src_content = {}, {}
  for _, e in ipairs(src_entries) do
    if LANE_KEYS[e.key] then src_lane[#src_lane + 1] = e
    elseif CONTENT_KEYS[e.key] then src_content[#src_content + 1] = e end
  end

  -- Rebuild the destination: its own entries, lane lines swapped, content swapped
  local out = { first }
  local lane_done = false
  local function add_lane_entries()
    for _, e in ipairs(src_lane) do
      for _, l in ipairs(e.lines) do out[#out + 1] = l end
    end
    lane_done = true
  end
  for _, e in ipairs(dst_entries) do
    if LANE_KEYS[e.key] then
      if not lane_done then add_lane_entries() end   -- first old lane line: put the new ones here
    elseif CONTENT_KEYS[e.key] then
      -- dropped, the source's content is appended below
    else
      for _, l in ipairs(e.lines) do out[#out + 1] = l end
      if e.key == "SHOWINMIX" and not lane_done then add_lane_entries() end
    end
  end
  for _, e in ipairs(src_content) do
    for _, l in ipairs(e.lines) do out[#out + 1] = l end
  end
  out[#out + 1] = last

  local nsrc = r.CountTrackMediaItems(src)
  local new_chunk = table.concat(out, "\n") .. "\n"

  -- Remove the source items first: the items keep their GUIDs in the new chunk, and REAPER
  -- would not accept two items with the same GUID at once.
  if DELETE_SOURCE_ITEMS then
    for k = nsrc - 1, 0, -1 do
      r.DeleteTrackMediaItem(src, r.GetTrackMediaItem(src, k))
    end
  end

  local set_ok = r.SetTrackStateChunk(dst, new_chunk, false)
  local ndst = r.CountTrackMediaItems(dst)
  if not set_ok or ndst ~= nsrc then
    -- put both tracks back as they were
    r.SetTrackStateChunk(dst, dst_chunk, false)
    if DELETE_SOURCE_ITEMS then r.SetTrackStateChunk(src, src_chunk, false) end
    if DEBUG_DUMP then
      local base = r.GetResourcePath() .. "/ZS_move_debug_"
      local function dump(name, text)
        local f = io.open(base .. name .. ".txt", "wb")
        if f then f:write(text) f:close() end
      end
      dump("src_chunk", src_chunk)
      dump("dst_chunk", dst_chunk)
      dump("built_chunk", new_chunk)
    end
    return false, string.format("source had %d items, destination had %d after the move (set ok: %s). Both tracks were restored.%s",
      nsrc, ndst, tostring(set_ok), DEBUG_DUMP and " Debug files: ZS_move_debug_*.txt in the REAPER resource folder." or "")
  end
  return true, nsrc
end

-- Collect the selected tracks
local sel = {}
for i = 0, r.CountSelectedTracks(0) - 1 do sel[#sel + 1] = r.GetSelectedTrack(0, i) end
if #sel < 2 then msg("Select the track with the content and the empty track that should receive it, then run again.") return end

local pairs_list, problems = {}, {}
if #sel == 2 then
  local a, b = sel[1], sel[2]
  local na, nb = r.CountTrackMediaItems(a), r.CountTrackMediaItems(b)
  if na > 0 and nb > 0 then msg("Both tracks have items. The destination must be empty.") return end
  if na == 0 and nb == 0 then msg("Neither track has items.") return end
  if na > 0 then pairs_list[1] = { a, b } else pairs_list[1] = { b, a } end
else
  local by_name = {}
  for _, tr in ipairs(sel) do
    local key = track_name(tr):lower():gsub("^%s+", ""):gsub("%s+$", "")
    by_name[key] = by_name[key] or {}
    table.insert(by_name[key], tr)
  end
  for key, list in pairs(by_name) do
    local with, without = {}, {}
    for _, tr in ipairs(list) do
      if r.CountTrackMediaItems(tr) > 0 then with[#with + 1] = tr else without[#without + 1] = tr end
    end
    if #with == 1 and #without == 1 then
      pairs_list[#pairs_list + 1] = { with[1], without[1] }
    elseif #with > 0 then
      problems[#problems + 1] = (key == "" and "(unnamed)" or key) .. ": " .. #with .. " with items, " .. #without .. " empty"
    end
  end
end

if #pairs_list == 0 then
  msg("No pairs found.\n\n" .. table.concat(problems, "\n")) return
end

if ASK_FIRST then
  local names = {}
  for _, p in ipairs(pairs_list) do names[#names + 1] = track_name(p[1]) end
  table.sort(names)
  local text = string.format("Move content of %d track(s) to their empty twin:\n\n%s%s\n\nContinue?",
    #pairs_list, table.concat(names, ", "),
    #problems > 0 and ("\n\nSkipped (no unique pair):\n" .. table.concat(problems, "\n")) or "")
  if r.ShowMessageBox(text, TITLE, 4) ~= 6 then return end
end

r.Undo_BeginBlock()
r.PreventUIRefresh(1)
local done, failed = 0, {}
for _, p in ipairs(pairs_list) do
  local ok, info = move_content(p[1], p[2])
  if ok then done = done + 1 else failed[#failed + 1] = track_name(p[1]) .. ": " .. tostring(info) end
end
r.PreventUIRefresh(-1)
r.UpdateArrange()
r.TrackList_AdjustWindows(false)
r.UpdateTimeline()
r.Undo_EndBlock(TITLE, -1)

local report = string.format("Moved the content of %d track(s).", done)
if #failed > 0 then report = report .. "\n\nFailed:\n" .. table.concat(failed, "\n") end
if #problems > 0 then report = report .. "\n\nSkipped (no unique pair):\n" .. table.concat(problems, "\n") end
msg(report)
