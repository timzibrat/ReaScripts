-- @description CC faders on armed track (toggle): MIDI CCs on the FaderPort motor faders, one button
-- @author Zibrat Studio
-- @version 1.0
-- @changelog
--   v1.0 + first version
-- @about
--   Needs: "ZS_CC faders (motor feedback).jsfx", ReaSonus Native 0.13+ (FaderPort 8/16) and a fader mapping for that
--   JSFX (made once in ReaSonus with Link).
--   Press once: adds the JSFX to the record-armed track (one copy at the end of the input FX, one at the end of the
--   track FX) and puts the CC sliders on the faders.
--   Press again: removes both copies and puts the faders back on track volumes.
--   Pressed with another track armed, it moves over to that track.
--   Several tracks armed: the selected one wins, otherwise the first armed one.
--   Every copy of the JSFX in the project is removed, also ones added by hand.
--   ReaSonus closes all floating FX windows when it takes over a plugin.

local r = reaper

-- ---- SETTINGS --------------------------------------------------------------
local JSFX_NAME = "ZS_CC faders (motor feedback)"   -- file name without extension
local JSFX_FOLDERS = {                              -- inside REAPER's Effects folder, first match wins
  "ZS ReaScripts/Control surfaces/",
  "ZS test/",
}
local SHOW_WINDOW = false    -- true = leave the JSFX window open
local TIP_SECONDS = 1.5      -- how long the tooltip stays
-- ----------------------------------------------------------------------------

local INPUT_FX = 0x1000000   -- offset REAPER uses for input FX indexes
local JSFX_DESC = JSFX_NAME:gsub("_", " ")

local _, _, section, cmd = r.get_action_context()

local function set_button(on)
  r.SetToggleCommandState(section, cmd, on and 1 or 0)
  r.RefreshToolbar2(section, cmd)
end

local function tip(msg)
  local x, y = r.GetMousePosition()
  r.TrackCtl_SetToolTip(msg, x + 15, y + 15, true)
  local t0 = r.time_precise()
  local function wait()
    if r.time_precise() - t0 < TIP_SECONDS then
      r.defer(wait)
    else
      r.TrackCtl_SetToolTip("", 0, 0, false)
    end
  end
  wait()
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

-- Indexes of our JSFX on a track, last one first, so they can be deleted in this order.
local function our_fx(track)
  local list = {}
  for i = r.TrackFX_GetRecCount(track) - 1, 0, -1 do
    if is_ours(track, INPUT_FX + i) then list[#list + 1] = INPUT_FX + i end
  end
  for i = r.TrackFX_GetCount(track) - 1, 0, -1 do
    if is_ours(track, i) then list[#list + 1] = i end
  end
  return list
end

local function tracks_with_ours()
  local list = {}
  for i = 0, r.CountTracks(0) - 1 do
    local track = r.GetTrack(0, i)
    if #our_fx(track) > 0 then list[#list + 1] = track end
  end
  return list
end

local function remove_all(tracks)
  for _, track in ipairs(tracks) do
    for _, fx in ipairs(our_fx(track)) do r.TrackFX_Delete(track, fx) end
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
  if r.TrackFX_AddByName(track, jsfx, false, -1) < 0 then return nil end
  if r.TrackFX_AddByName(track, jsfx, true, -1) < 0 then return nil end
  local fx = INPUT_FX + r.TrackFX_GetRecCount(track) - 1
  if not (is_ours(track, fx) and set_role_faders(track, fx)) then return nil end
  return fx
end

-- ReaSonus opens the JSFX window a moment after the call: close it as soon as it's there.
local function close_window_later(track, fx)
  local t0 = r.time_precise()
  local function wait()
    if not r.ValidatePtr2(0, track, "MediaTrack*") then return end
    if r.TrackFX_GetFloatingWindow(track, fx) then
      r.TrackFX_Show(track, fx, 2)
    elseif r.time_precise() - t0 < 1 then
      r.defer(wait)
    end
  end
  wait()
end

local function turn_off(tracks)
  r.Undo_BeginBlock()
  r.PreventUIRefresh(1)
  remove_all(tracks)
  r.PreventUIRefresh(-1)
  r.Undo_EndBlock("CC faders off", -1)
  set_button(false)
  tip("CC faders off")
end

local function turn_on(track, old_tracks, jsfx)
  r.Undo_BeginBlock()
  r.PreventUIRefresh(1)
  remove_all(old_tracks)
  local fx = add_both(track, jsfx)
  if not fx then remove_all({ track }) end
  r.PreventUIRefresh(-1)
  r.Undo_EndBlock("CC faders on: " .. track_name(track), -1)

  set_button(fx ~= nil)
  if not fx then
    tip("CC faders: couldn't add the JSFX to " .. track_name(track))
    return
  end
  r.ReaSonus_FP8_ControlPlugin(track, fx)
  if not SHOW_WINDOW then close_window_later(track, fx) end
  tip("CC faders on: " .. track_name(track))
end

local function main()
  if not r.APIExists("ReaSonus_FP8_ControlPlugin") then
    tip("CC faders: ReaSonus Native 0.13 or newer is needed")
    return
  end

  local current = tracks_with_ours()
  local target = armed_track()
  local on_target = target ~= nil and #our_fx(target) > 0

  if #current > 0 and (target == nil or on_target) then
    -- Faders back to volumes first, so ReaSonus isn't reading an FX that is being deleted.
    r.ReaSonus_FP8_SetFaderModeTrack()
    local t0 = r.time_precise()
    local function wait()
      if r.time_precise() - t0 < 0.15 then r.defer(wait) else turn_off(current) end
    end
    wait()
    return
  end

  if not target then
    tip("CC faders: arm a track first")
    return
  end

  local jsfx = find_jsfx()
  if not jsfx then
    tip("CC faders: " .. JSFX_NAME .. ".jsfx isn't installed")
    return
  end
  turn_on(target, current, jsfx)
end

main()
