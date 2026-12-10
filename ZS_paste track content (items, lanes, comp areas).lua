-- @description Paste copied track content (items, fixed lanes, comp areas, lane names) onto the selected empty tracks
-- @author Zibrat Studio
-- @version 1.0
-- @changelog
--   v1.0 + first version
-- @about
--   Pair of actions with "ZS_copy track content (items, lanes, comp areas)".
--   Copy first, then select the empty destination track(s) and run this. Each destination keeps
--   its own FX, sends, groups, volume, name and colour, and gets the copied items, fixed lanes,
--   lane solo / play state, lane names and comp areas. The items are new copies (new IDs).
--   Destinations that already have items are skipped (see ALLOW_NON_EMPTY).
--   The destination is rebuilt from its track chunk, so its FX reload once: fine for EQs and
--   compressors, use it with care on instrument tracks. If anything goes wrong the track is
--   restored and the chunks are written to ZS_paste_debug_*.txt in the REAPER resource folder.
--   Ctrl+Z undoes it.

local r = reaper

-- SETTINGS ----------------------------------------------------------------
local ALLOW_NON_EMPTY = false   -- true: also paste onto tracks that already have items (they are replaced)
local DEBUG_DUMP = true         -- on failure, write the chunks to the REAPER resource folder
-- --------------------------------------------------------------------------

local TITLE = "Paste track content"
local FILE = r.GetResourcePath() .. "/ZS_track_content_clipboard.txt"

local LANE_KEYS = { FREEMODE = true, FIXEDLANES = true, LANESOLO = true, LANENAME = true }
local CONTENT_KEYS = { ITEMLANES = true, LINKEDLANE = true, ITEM = true }

local function msg(t) r.ShowMessageBox(t, TITLE, 0) end

local function split_lines(s)
  local t = {}
  for line in (s .. "\n"):gmatch("(.-)\r?\n") do t[#t + 1] = line end
  while #t > 0 and t[#t] == "" do t[#t] = nil end
  return t
end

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

-- Read the copy
local f = io.open(FILE, "rb")
if not f then msg("Nothing copied yet. Select a track with items and run \"ZS_copy track content\" first.") return end
local data = f:read("*a")
f:close()
local clip = split_lines(data)
if clip[1] ~= "ZS_TRACK_CONTENT_V1" then msg("The copy file isn't in the expected format.") return end
local src_name, nitems = clip[2], tonumber(clip[3]) or 0
local clip_chunk = { "<TRACK" }
for i = 4, #clip do clip_chunk[#clip_chunk + 1] = clip[i] end
clip_chunk[#clip_chunk + 1] = ">"
local _, clip_entries = parse_chunk(table.concat(clip_chunk, "\n"))

local lane_entries, content_entries = {}, {}
for _, e in ipairs(clip_entries) do
  if LANE_KEYS[e.key] then lane_entries[#lane_entries + 1] = e
  elseif CONTENT_KEYS[e.key] then content_entries[#content_entries + 1] = e end
end

-- New IDs for everything that must be unique, so the pasted items are independent copies.
-- Pooled MIDI keeps its link inside this paste, but not to the originals.
local function fresh_lines(entries)
  local pool = {}
  local out = {}
  for _, e in ipairs(entries) do
    for _, l in ipairs(e.lines) do
      local pre, kind, sp, g, rest = l:match("^(%s*)([IE]?GUID)(%s+)(%b{})(.*)$")
      if not kind then pre, kind, sp, g, rest = l:match("^(%s*)(FXID)(%s+)(%b{})(.*)$") end
      if kind then
        l = pre .. kind .. sp .. r.genGuid("") .. rest
      else
        pre, kind, sp, g, rest = l:match("^(%s*)(POOLEDEVTS)(%s+)(%b{})(.*)$")
        if kind then
          pool[g] = pool[g] or r.genGuid("")
          l = pre .. kind .. sp .. pool[g] .. rest
        elseif l:match("^%s*IID%s") then
          l = nil
        end
      end
      if l then out[#out + 1] = l end
    end
  end
  return out
end

local function paste_onto(dst)
  local ok, dst_chunk = r.GetTrackStateChunk(dst, "", false)
  if not ok then return false, "couldn't read the track" end
  local first, dst_entries, last = parse_chunk(dst_chunk)

  local out = { first }
  local lane_done = false
  local function add_lane_entries()
    for _, e in ipairs(lane_entries) do
      for _, l in ipairs(e.lines) do out[#out + 1] = l end
    end
    lane_done = true
  end
  for _, e in ipairs(dst_entries) do
    if LANE_KEYS[e.key] then
      if not lane_done then add_lane_entries() end
    elseif CONTENT_KEYS[e.key] then
      -- replaced below
    else
      for _, l in ipairs(e.lines) do out[#out + 1] = l end
      if e.key == "SHOWINMIX" and not lane_done then add_lane_entries() end
    end
  end
  for _, l in ipairs(fresh_lines(content_entries)) do out[#out + 1] = l end
  out[#out + 1] = last
  local new_chunk = table.concat(out, "\n") .. "\n"

  local set_ok = r.SetTrackStateChunk(dst, new_chunk, false)
  local ndst = r.CountTrackMediaItems(dst)
  if not set_ok or ndst ~= nitems then
    r.SetTrackStateChunk(dst, dst_chunk, false)
    if DEBUG_DUMP then
      local base = r.GetResourcePath() .. "/ZS_paste_debug_"
      local function dump(name, text)
        local fh = io.open(base .. name .. ".txt", "wb")
        if fh then fh:write(text) fh:close() end
      end
      dump("dst_chunk", dst_chunk)
      dump("built_chunk", new_chunk)
    end
    return false, string.format("expected %d items, got %d (set ok: %s). Track restored.%s", nitems, ndst, tostring(set_ok),
      DEBUG_DUMP and " Debug files: ZS_paste_debug_*.txt in the REAPER resource folder." or "")
  end
  return true
end

-- Destinations: the selected tracks
local targets, skipped = {}, {}
for i = 0, r.CountSelectedTracks(0) - 1 do
  local tr = r.GetSelectedTrack(0, i)
  local _, n = r.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
  if r.CountTrackMediaItems(tr) > 0 and not ALLOW_NON_EMPTY then
    skipped[#skipped + 1] = n .. " (already has items)"
  else
    targets[#targets + 1] = tr
  end
end
if #targets == 0 then
  msg("Select the empty track(s) to paste onto." .. (#skipped > 0 and ("\n\nSkipped:\n" .. table.concat(skipped, "\n")) or "")) return
end

r.Undo_BeginBlock()
r.PreventUIRefresh(1)
local done, failed = 0, {}
for _, tr in ipairs(targets) do
  local ok, err = paste_onto(tr)
  local _, n = r.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
  if ok then done = done + 1 else failed[#failed + 1] = n .. ": " .. tostring(err) end
end
r.PreventUIRefresh(-1)
r.UpdateArrange()
r.TrackList_AdjustWindows(false)
r.UpdateTimeline()
r.Undo_EndBlock(TITLE, -1)

if #failed > 0 or #skipped > 0 then
  local report = string.format("Pasted the content of \"%s\" onto %d track(s).", src_name, done)
  if #failed > 0 then report = report .. "\n\nFailed:\n" .. table.concat(failed, "\n") end
  if #skipped > 0 then report = report .. "\n\nSkipped:\n" .. table.concat(skipped, "\n") end
  msg(report)
else
  local x, y = r.GetMousePosition()
  r.TrackCtl_SetToolTip(string.format("Pasted %d items onto %d track(s)", nitems, done), x + 10, y + 10, true)
end
