-- @description CC faders off: faders back to track volumes, CC fader plugins removed
-- @author Zibrat Studio
-- @version 1.1
-- @changelog
--   v1.1 + first version (split off from "ZS_CC faders on armed track")
-- @about
--   The off button for "ZS_CC faders on armed track". Puts the FaderPort back on track volumes and removes every copy
--   of "ZS_CC faders (motor feedback).jsfx" in the project, also ones added by hand.

local r = reaper

-- ---- SETTINGS --------------------------------------------------------------
local JSFX_NAME = "ZS_CC faders (motor feedback)"   -- file name without extension
-- ----------------------------------------------------------------------------

local INPUT_FX = 0x1000000   -- offset REAPER uses for input FX indexes
local JSFX_DESC = JSFX_NAME:gsub("_", " ")

local function is_ours(track, fx)
  local _, ident = r.TrackFX_GetNamedConfigParm(track, fx, "fx_ident")
  if ident and ident:find(JSFX_NAME, 1, true) then return true end
  local _, name = r.TrackFX_GetFXName(track, fx, "")
  return name ~= nil and name:find(JSFX_DESC, 1, true) ~= nil
end

-- offset = INPUT_FX for the input FX, 0 for the track FX
local function remove_from(track, count, offset)
  for i = count - 1, 0, -1 do
    if is_ours(track, offset + i) then r.TrackFX_Delete(track, offset + i) end
  end
end

if r.APIExists("ReaSonus_FP8_SetFaderModeTrack") then r.ReaSonus_FP8_SetFaderModeTrack() end

r.Undo_BeginBlock()
r.PreventUIRefresh(1)
for t = 0, r.CountTracks(0) - 1 do
  local track = r.GetTrack(0, t)
  remove_from(track, r.TrackFX_GetRecCount(track), INPUT_FX)
  remove_from(track, r.TrackFX_GetCount(track), 0)
end
r.PreventUIRefresh(-1)
r.Undo_EndBlock("CC faders off", -1)
