-- @description Reset control surfaces: restart ControlCore (Nektar Panorama CS12), then run "Reset all MIDI control surface devices"
-- @author Zibrat Studio
-- @version 1.2
-- @changelog
--   v1.2 * Order is now: reset MIDI control surfaces, restart ControlCore, reset again. The first reset is for the
--          FaderPort (it answers the reset at once); the second one brings the CS12 back. PRE_RESET = false skips the first.
--   v1.1 * FIX: REAPER froze when the script started ControlCore. ExecProcess waits for the output pipe to close, and the
--          new ControlCore inherited that pipe, so REAPER waited until ControlCore exited. Now started with "no wait".
--        * The reset now runs AFTER REAPER has registered with the new ControlCore (it does that by itself, but the
--          controls stay dead until the reset). Tim confirmed 16 Dec that the reset action alone is what brings them back.
--        * "Control surface: refresh all surfaces" is off by default (REFRESH_SURFACES).
--   v1.0 + first version
-- @about
--   One key instead of: stop ControlCore, start ControlCore, then reset the control surface in REAPER.
--   What it does, in order:
--     0. Runs the action "Reset all MIDI control surface devices" once (the FaderPort reacts to it straight away).
--     1. Kills ControlCore.exe and starts it again (the CS12 goes dark for a few seconds).
--     2. Waits until ControlCore's log says the server is up, then until REAPER has registered with it.
--     3. Runs "Reset all MIDI control surface devices" again (found by name, not by number).
--     4. Shows a tooltip with the result.
--   Set RESTART_CONTROLCORE = false to only run the reset (e.g. for the FaderPort, which is not behind ControlCore).
--   Changes nothing in the project, so no undo point. The script never blocks REAPER while it waits.

local r = reaper

-- ---- SETTINGS --------------------------------------------------------------
local RESTART_CONTROLCORE = true   -- false = only the reset action
local RESET_MIDI_SURFACES = true   -- "Reset all MIDI control surface devices"
local PRE_RESET = true             -- also run that reset BEFORE restarting ControlCore (FaderPort)
local PRE_RESET_PAUSE_S = 1.0      -- pause after the first reset, before ControlCore is killed
local REFRESH_SURFACES    = false  -- "Control surface: refresh all surfaces" (not needed, per Tim 16 Dec)
local CONTROLCORE_EXE = [[C:\Program Files\Nektar\ControlCore\ControlCore.exe]]
local CONTROLCORE_LOG = (os.getenv("APPDATA") or "") .. [[\Nektar\ControlCore\ControlCore.log]]
local WAIT_AFTER_KILL_S  = 1.5     -- pause between killing and starting ControlCore
local WAIT_CORE_S        = 20      -- max wait for "Server initialized successfully"
local WAIT_CLIENT_S      = 12      -- max wait for REAPER to register with the new ControlCore
local SETTLE_S           = 2.0     -- pause after registration, before the reset
local WAIT_AFTER_RESET_S = 8       -- max wait for the registration that follows the reset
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

local log_offset_global = 0   -- log size when the script started; only newer lines count

local function count_registrations()
  local n = 0
  for _ in log_since(log_offset_global):gmatch("Registered Reaper client") do n = n + 1 end
  return n
end

local function run_named_action(fragment)
  local cmd = find_action(fragment)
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

log_offset_global = log_size()
local stage
if RESTART_CONTROLCORE then
  stage = (PRE_RESET and RESET_MIDI_SURFACES) and "prereset" or "kill"
else
  stage = "reset"
end
local t_stage = r.time_precise()
local summary = ""
local regs_before_reset = 0

local function go(next_stage)
  stage = next_stage
  t_stage = r.time_precise()
end

local function loop()
  local elapsed = r.time_precise() - t_stage

  if stage == "prereset" then
    tip("Resetting control surfaces ...")
    run_named_action("reset all midi control surface devices")
    go("prewait")

  elseif stage == "prewait" then
    if elapsed >= PRE_RESET_PAUSE_S then go("kill") end

  elseif stage == "kill" then
    tip("Restarting ControlCore ...")
    r.ExecProcess('cmd.exe /C taskkill /F /IM ControlCore.exe', 5000)
    go("launch")

  elseif stage == "launch" then
    if elapsed >= WAIT_AFTER_KILL_S then
      -- timeout -1 = do not wait for the process or read its output pipe. With a normal timeout REAPER
      -- waits for the pipe to close, and the ControlCore started here would hold it open: REAPER froze (v1.0).
      -- Only log lines from the NEW ControlCore count: the first reset may already have logged a registration.
      log_offset_global = log_size()
      r.ExecProcess('"' .. CONTROLCORE_EXE .. '"', -1)
      go("core")
    end

  elseif stage == "core" then
    local text = log_since(log_offset_global)
    if text:find("Server initialized successfully", 1, true) then
      go("client")
    elseif elapsed >= WAIT_CORE_S then
      summary = "ControlCore did not report ready; reset anyway. "
      go("reset")
    end

  elseif stage == "client" then
    local text = log_since(log_offset_global)
    if text:find("Registered Reaper client", 1, true) then
      go("settle")
    elseif elapsed >= WAIT_CLIENT_S then
      summary = "REAPER did not register by itself; reset anyway. "
      go("reset")
    end

  elseif stage == "settle" then
    if elapsed >= SETTLE_S then go("reset") end

  elseif stage == "reset" then
    tip("Resetting control surfaces ...")
    regs_before_reset = count_registrations()
    if RESET_MIDI_SURFACES then run_named_action("reset all midi control surface devices") end
    if REFRESH_SURFACES then run_named_action("refresh all surfaces") end
    if RESTART_CONTROLCORE then
      go("verify")
    else
      tip("Control surfaces reset.")
      go("done")
    end

  elseif stage == "verify" then
    if count_registrations() > regs_before_reset then
      tip(summary .. "CS12 reset and reconnected.")
      go("done")
    elseif elapsed >= WAIT_AFTER_RESET_S then
      tip(summary .. "Reset done. If the CS12 is still dead, run the script again.")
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
