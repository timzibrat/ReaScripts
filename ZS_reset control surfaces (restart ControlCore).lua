-- @description Reset control surfaces: restart ControlCore (Nektar Panorama CS12), then reset and refresh all REAPER control surfaces
-- @author Zibrat Studio
-- @version 1.0
-- @changelog
--   v1.0 + first version
-- @about
--   One key instead of: stop ControlCore, start ControlCore, then reset the control surface in REAPER.
--   What it does, in order:
--     1. Kills ControlCore.exe and starts it again (the CS12 goes dark for a few seconds).
--     2. Waits until ControlCore's log says the server is up.
--     3. Runs "Reset all MIDI control surface devices", then "Control surface: refresh all surfaces".
--        (Which of the two does the trick was not known on 16 Dec 2026, so both run. The actions are
--        found by name, not by number.)
--     4. Waits for ControlCore's log to say REAPER's client registered, and shows a tooltip with the result.
--   Set RESTART_CONTROLCORE = false to only run step 3 (e.g. for the FaderPort, which is not behind ControlCore).
--   Changes nothing in the project, so no undo point. The script never blocks REAPER while it waits.

local r = reaper

-- ---- SETTINGS --------------------------------------------------------------
local RESTART_CONTROLCORE = true   -- false = skip steps 1, 2 and 4
local RESET_MIDI_SURFACES = true   -- "Reset all MIDI control surface devices"
local REFRESH_SURFACES    = true   -- "Control surface: refresh all surfaces"
local CONTROLCORE_EXE = [[C:\Program Files\Nektar\ControlCore\ControlCore.exe]]
local CONTROLCORE_LOG = (os.getenv("APPDATA") or "") .. [[\Nektar\ControlCore\ControlCore.log]]
local WAIT_AFTER_KILL_S  = 1.5     -- pause between killing and starting ControlCore
local WAIT_CORE_S        = 20      -- max wait for "Server initialized successfully"
local WAIT_CLIENT_S      = 15      -- max wait for "Registered Reaper client"
local GAP_BETWEEN_ACTIONS_S = 1.0
-- --------------------------------------------------------------------------

local function tip(msg)
  local x, y = r.GetMousePosition()
  r.TrackCtl_SetToolTip(msg, x + 15, y + 15, true)
end

local function clear_tip()
  r.TrackCtl_SetToolTip("", 0, 0, false)
end

-- Finds a main-section action by a piece of its name (case-insensitive), returns its command id.
local function find_action(fragment)
  local section = r.SectionFromUniqueID(0)
  fragment = fragment:lower()
  for cmd = 1, 70000 do
    local name = r.kbd_getTextFromCmd(cmd, section)
    if name and name ~= "" and name:lower():find(fragment, 1, true) then
      return cmd, name
    end
  end
  return nil
end

local function log_size()
  local f = io.open(CONTROLCORE_LOG, "rb")
  if not f then return 0 end
  local n = f:seek("end")
  f:close()
  return n or 0
end

local function log_since(offset)
  local f = io.open(CONTROLCORE_LOG, "rb")
  if not f then return "" end
  local size = f:seek("end") or 0
  if size < offset then offset = 0 end   -- log was replaced
  f:seek("set", offset)
  local s = f:read("*a") or ""
  f:close()
  return s
end

local function run_named_action(fragment)
  local cmd, name = find_action(fragment)
  if not cmd then
    r.ShowConsoleMsg("ZS reset control surfaces: action not found: " .. fragment .. "\n")
    return false
  end
  r.Main_OnCommand(cmd, 0)
  return true
end

if RESTART_CONTROLCORE and not r.file_exists(CONTROLCORE_EXE) then
  r.MB("ControlCore not found at:\n" .. CONTROLCORE_EXE .. "\n\nChange CONTROLCORE_EXE at the top of the script.", "Reset control surfaces", 0)
  return
end

local log_offset = log_size()
local stage = RESTART_CONTROLCORE and "kill" or "reset"
local t_stage = r.time_precise()
local summary = ""

local function go(next_stage)
  stage = next_stage
  t_stage = r.time_precise()
end

local function loop()
  local elapsed = r.time_precise() - t_stage

  if stage == "kill" then
    tip("Restarting ControlCore ...")
    r.ExecProcess('cmd.exe /C taskkill /F /IM ControlCore.exe', 5000)
    go("launch")

  elseif stage == "launch" then
    if elapsed >= WAIT_AFTER_KILL_S then
      r.ExecProcess('cmd.exe /C start "" "' .. CONTROLCORE_EXE .. '"', 5000)
      go("core")
    end

  elseif stage == "core" then
    local text = log_since(log_offset)
    if text:find("Server initialized successfully", 1, true) then
      go("reset")
    elseif elapsed >= WAIT_CORE_S then
      summary = "ControlCore did not report ready; reset anyway. "
      go("reset")
    end

  elseif stage == "reset" then
    tip("Resetting control surfaces ...")
    if RESET_MIDI_SURFACES then run_named_action("reset all midi control surface devices") end
    go("refresh")

  elseif stage == "refresh" then
    if elapsed >= GAP_BETWEEN_ACTIONS_S then
      if REFRESH_SURFACES then run_named_action("refresh all surfaces") end
      if RESTART_CONTROLCORE then
        go("client")
      else
        summary = summary .. "Control surfaces reset."
        tip(summary)
        go("done")
      end
    end

  elseif stage == "client" then
    local text = log_since(log_offset)
    if text:find("Registered Reaper client", 1, true) then
      tip(summary .. "CS12 reconnected.")
      go("done")
    elseif elapsed >= WAIT_CLIENT_S then
      tip(summary .. "CS12 did NOT reconnect. Run the script again, or check the unit's USB.")
      go("done")
    end

  elseif stage == "done" then
    if elapsed >= 3 then
      clear_tip()
      return
    end
  end

  r.defer(loop)
end

loop()
