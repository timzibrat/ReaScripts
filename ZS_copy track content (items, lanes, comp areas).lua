-- @description Copy the content of the selected track: items, fixed lanes, comp areas, lane names
-- @author Zibrat Studio
-- @version 1.0
-- @changelog
--   v1.0 + first version
-- @about
--   Pair of actions with "ZS_paste track content (items, lanes, comp areas)".
--   Select one track with items and run this: its items, fixed lanes, lane solo / play state,
--   lane names and comp areas are remembered. Then select an empty track (in the same project,
--   or in another project tab) and run the paste action.
--   Comp areas and lane settings belong to the track, so copying only the items loses them.
--   The track itself is not changed. The copy is kept in a file in the REAPER resource folder
--   (ZS_track_content_clipboard.txt), so it survives restarts.
--   Note: items in another project keep their audio file paths as stored; files outside the
--   project folder work, files that were relative to the first project's folder may not.

local r = reaper

local TITLE = "Copy track content"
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

-- top-level entries of a track chunk (2 spaces of indent; a <BLOCK ... > counts as one entry)
local function parse_chunk(chunk)
  local lines = split_lines(chunk)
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
  return entries
end

if r.CountSelectedTracks(0) ~= 1 then msg("Select exactly one track (the one that holds the items).") return end
local tr = r.GetSelectedTrack(0, 0)
if r.CountTrackMediaItems(tr) == 0 then msg("The selected track has no items.") return end

local ok, chunk = r.GetTrackStateChunk(tr, "", false)
if not ok then msg("Couldn't read the track.") return end

local out, nitems = {}, 0
for _, e in ipairs(parse_chunk(chunk)) do
  if LANE_KEYS[e.key] or CONTENT_KEYS[e.key] then
    for _, l in ipairs(e.lines) do out[#out + 1] = l end
    if e.key == "ITEM" then nitems = nitems + 1 end
  end
end

local _, name = r.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
local f = io.open(FILE, "wb")
if not f then msg("Couldn't write the copy to:\n" .. FILE) return end
f:write("ZS_TRACK_CONTENT_V1\n", name, "\n", tostring(nitems), "\n", table.concat(out, "\n"), "\n")
f:close()

local x, y = r.GetMousePosition()
r.TrackCtl_SetToolTip(string.format("Copied %d items from \"%s\" (with lanes and comp areas)", nitems, name), x + 10, y + 10, true)
