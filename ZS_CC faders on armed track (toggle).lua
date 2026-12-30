-- @description CC faders on armed track: MIDI CCs on the FaderPort motor faders, one button
-- @author Zibrat Studio
-- @version 1.1
-- @changelog
--   v1.1 * No longer a toggle: every press puts the CCs on the faders, also when the plugins are already there.
--          Turning it off is a separate action, "ZS_CC faders off", installed together with this one.
--        * FIX: "script is already running" dialog, and having to press twice after it.
--        * ReaSonus is called a moment after the plugins are added, and a tooltip says so if it doesn't answer.
--   v1.0 + first version
-- @about
--   Needs: "ZS_CC faders (motor feedback).jsfx", ReaSonus Native 0.13+ (FaderPort 8/16) and a fader mapping for that
--   JSFX (made once in ReaSonus with Link).
--   Adds the JSFX to the record-armed track if it isn't there yet (one copy at the end of the input FX, one at the end
--   of the track FX) and puts the CC sliders on the faders. The FaderPort's Track button goes back to volumes, another
--   press of this action goes back to the CCs.
--   Pressed with another track armed, it moves over to that track.
--   Several tracks armed: the selected one wins, otherwise the first armed one.
--   ReaSonus closes all floating FX windows when it takes over a plugin.

local r = reaper
if r.set_action_options then r.set_action_options(1 | 2) end  -- pressed again while running: restart, no dialog

-- ---- SETTINGS --------------------------------------------------------------
local JSFX_NAME = "ZS_CC faders (motor feedback)"   -- file name without extension
local JSFX_FOLDERS = {                              -- inside REAPER's Effects folder, first match wins
  "ZS ReaScripts/Control surfaces/",
  "ZS test/",
}
local SHOW_WINDOW = false    -- true = leave the JSFX window open
local ADD_PAUSE_S = 0.2      -- pause between adding the JSFX and calling ReaSonus
local ANSWER_S    = 1.0      -- how long ReaSonus gets to answer
local TIP_SECONDS = 4        -- how long an error tooltip stays
-- ----------------------------------------------------------------------------

local INPUT_FX = 0x1000000   -- offset REAPER uses for input FX indexes
local JSFX_DESC = JSFX_NAME:gsub("_", " ")

-- Runs fn after the given number of seconds, without blocking REAPER.
local function later(seconds, fn)
  local t0 = r.time_precise()
  local function wait()
    if r.time_precise() - t0 < seconds then r.defer(wait) else fn() end
  end
  wait()
end

local function tip(msg)
  local x, y = r.GetMousePosition()
  r.TrackCtl_SetToolTip("CC faders: " .. msg, x + 15, y + 15, true)
  later(TIP_SECONDS, function() r.TrackCtl_SetToolTip("", 0, 0, false) end)
end

local function track_name(track)
  local _, name = r.GetTrackName(track)
  return name
end

local function find_jsfx()
  for _, folder in ipairs(JSFX_FOLDERS) do
    local file = folder .. JSFX_NAME .. ".jsfx"
    if r.file_exists(r.GetResourcePath() .. "/Effects/" .. file) then
      return "JS:" .. file
    end
  end
end

local function is_ours(track, fx)
  local _, ident = r.TrackFX_GetNamedConfigParm(track, fx, "fx_ident")
  if ident and ident:find(JSFX_NAME, 1, true) then return true end
  local _, name = r.TrackFX_GetFXName(track, fx, "")
  return name ~= nil and name:find(JSFX_DESC, 1, true) ~= nil
end

-- Indexes of our JSFX on a track: input FX and track FX, last one first so they can be deleted in this order.
local function our_fx(track)
  local input, playback = {}, {}
  for i = r.TrackFX_GetRecCount(track) - 1, 0, -1 do
    if is_ours(track, INPUT_FX + i) then input[#input + 1] = INPUT_FX + i end
  end
  for i = r.TrackFX_GetCount(track) - 1, 0, -1 do
    if is_ours(track, i) then playback[#playback + 1] = i end
  end
  return input, playback
end

local function remove_all()
  for t = 0, r.CountTracks(0) - 1 do
    local track = r.GetTrack(0, t)
    local input, playback = our_fx(track)
    for _, fx in ipairs(input) do r.TrackFX_Delete(track, fx) end
    for _, fx in ipairs(playback) do r.TrackFX_Delete(track, fx) end
  end
end

local function armed_track()
  local first
  for i = 0, r.CountTracks(0) - 1 do
    local track = r.GetTrack(0, i)
    if r.GetMediaTrackInfo_Value(track, "I_RECARM") == 1 then
      if r.IsTrackSelected(track) then return track end
      first = first or track
    end
  end
  return first
end

local function set_role_faders(track, fx)
  for p = 0, r.TrackFX_GetNumParams(track, fx) - 1 do
    local _, name = r.TrackFX_GetParamName(track, fx, p, "")
    if name == "Role" then
      r.TrackFX_SetParam(track, fx, p, 1)
      return true
    end
  end
  return false
end

-- Returns the index of the input copy, or nil if something couldn't be added.
local function add_both(track, jsfx)
  local playback = r.TrackFX_AddByName(track, jsfx, false, -1)
  if playback < 0 then return nil end
  r.TrackFX_Show(track, playback, 2)  -- in case REAPER opens new FX by itself
  if r.TrackFX_AddByName(track, jsfx, true, -1) < 0 then return nil end
  local fx = INPUT_FX + r.TrackFX_GetRecCount(track) - 1
  if not (is_ours(track, fx) and set_role_faders(track, fx)) then return nil end
  r.TrackFX_Show(track, fx, 2)
  return fx
end

local function has_mapping(track, fx)
  local _, name = r.TrackFX_GetFXName(track, fx, "")
  local file = "/ReaSonus/Plugins/JSFX/" .. name:gsub("^JS: ", "") .. ".js.ini"
  return r.file_exists(r.GetResourcePath() .. file), name
end

local function faders_to_plugin(track, fx)
  if not r.ValidatePtr2(0, track, "MediaTrack*") then return end
  local mapped, name = has_mapping(track, fx)
  if not mapped then
    tip("ReaSonus has no fader mapping for \"" .. name .. "\"")
    return
  end

  r.ReaSonus_FP8_ControlPlugin(track, fx)

  -- ReaSonus clears this value when it has taken the call, and opens the JSFX window.
  local t0 = r.time_precise()
  local function wait()
    if not r.ValidatePtr2(0, track, "MediaTrack*") then return end
    local taken = r.GetExtState("ReaSonus", "FP_PLUGIN_CONTROL") == ""
    if taken then
      if not SHOW_WINDOW then r.TrackFX_Show(track, fx, 2) end
    elseif r.time_precise() - t0 < ANSWER_S then
      r.defer(wait)
    else
      tip("ReaSonus didn't answer")
    end
  end
  r.defer(wait)
end

local function main()
  if not r.APIExists("ReaSonus_FP8_ControlPlugin") then
    tip("ReaSonus Native 0.13 or newer is needed")
    return
  end

  local track = armed_track()
  if not track then
    tip("arm a track first")
    return
  end

  local input, playback = our_fx(track)
  if #input == 1 and #playback == 1 then
    faders_to_plugin(track, input[1])
    return
  end

  local jsfx = find_jsfx()
  if not jsfx then
    tip(JSFX_NAME .. ".jsfx isn't installed")
    return
  end

  r.Undo_BeginBlock()
  r.PreventUIRefresh(1)
  remove_all()
  local fx = add_both(track, jsfx)
  if not fx then remove_all() end
  r.PreventUIRefresh(-1)
  r.Undo_EndBlock("CC faders on: " .. track_name(track), -1)

  if fx then
    later(ADD_PAUSE_S, function() faders_to_plugin(track, fx) end)
  else
    tip("couldn't add the JSFX to " .. track_name(track))
  end
end

main()
