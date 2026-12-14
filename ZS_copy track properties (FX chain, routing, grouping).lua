-- @description Copy properties of the selected track: FX chain, routing (sends, receives, hardware outs), grouping
-- @author Zibrat Studio
-- @version 1.1
-- @changelog
--   v1.1 + SKIP_INSTRUMENTS setting (used by the "no instrument" variant of this script)
--   v1.0 + first version
-- @about
--   Pair of actions with "ZS_paste track properties (FX chain, routing, grouping)".
--   Select ONE track and run this. Then select one or more other tracks and run the paste action.
--   Replaces the three SWS actions (copy FX chain / routings / grouping). Unlike those, a track with
--   no FX chain, no routing or no grouping really counts as "nothing": the paste then adds no FX,
--   clears the destination's routing, or clears its grouping. No stale clipboard is left behind.
--   Paste behaviour: routing = replaced, grouping = replaced, FX chain = added to the end of the
--   destination's chain (set in the paste script's header).
--   The FX are not stored: paste reads them live from the source track, so the source must still
--   exist when you paste. Routing and grouping are stored at the moment of copying, in a file in the
--   REAPER resource folder (ZS_track_properties_clipboard.txt).
--   Not copied: send / receive envelopes (automation), the master / parent send (see settings).

local r = reaper

-- ---- SETTINGS --------------------------------------------------------------
local COPY_FX       = true    -- FX chain
local COPY_ROUTING  = true    -- sends, receives, hardware outputs
local COPY_GROUPING = true    -- track group membership (all 64 groups, all parameters)
local COPY_MAIN_SEND = false  -- also the "master / parent send" tick (off: like the SWS actions)
local SKIP_INSTRUMENTS = false -- true: the paste leaves out instruments (VSTi, VST3i, CLAPi, AUi) from the FX chain
-- --------------------------------------------------------------------------

local TITLE = "Copy track properties"
local FILE = r.GetResourcePath() .. "/ZS_track_properties_clipboard.txt"

local GROUP_PARAMS = {
  "VOLUME_LEAD", "VOLUME_FOLLOW", "VOLUME_VCA_LEAD", "VOLUME_VCA_FOLLOW",
  "PAN_LEAD", "PAN_FOLLOW", "WIDTH_LEAD", "WIDTH_FOLLOW",
  "MUTE_LEAD", "MUTE_FOLLOW", "SOLO_LEAD", "SOLO_FOLLOW",
  "RECARM_LEAD", "RECARM_FOLLOW", "POLARITY_LEAD", "POLARITY_FOLLOW",
  "AUTOMODE_LEAD", "AUTOMODE_FOLLOW",
  "VOLUME_REVERSE", "PAN_REVERSE", "WIDTH_REVERSE",
  "NO_LEAD_WHEN_FOLLOW", "VOLUME_VCA_FOLLOW_ISPREFX",
}
local SEND_KEYS = {
  "B_MUTE", "B_PHASE", "B_MONO", "D_VOL", "D_PAN", "D_PANLAW",
  "I_SENDMODE", "I_AUTOMODE", "I_SRCCHAN", "I_DSTCHAN", "I_MIDIFLAGS",
}

local function msg(t) r.ShowMessageBox(t, TITLE, 0) end

if r.CountSelectedTracks(0) ~= 1 then msg("Select exactly one track (the one to copy from).") return end
local tr = r.GetSelectedTrack(0, 0)
local _, name = r.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
local guid = r.GetTrackGUID(tr)

local out = { "ZS_TRACK_PROPS_V1" }
out[#out + 1] = table.concat({ "SRC", guid, name }, "\t")
out[#out + 1] = table.concat({ "WHAT", COPY_FX and "1" or "0", COPY_ROUTING and "1" or "0",
  COPY_GROUPING and "1" or "0", COPY_MAIN_SEND and "1" or "0", SKIP_INSTRUMENTS and "1" or "0" }, "\t")

local nfx, nroute, ngroups = 0, 0, 0

if COPY_FX then nfx = r.TrackFX_GetCount(tr) end

if COPY_ROUTING then
  for _, cat in ipairs({ 0, -1, 1 }) do   -- sends, receives, hardware outputs
    for i = 0, r.GetTrackNumSends(tr, cat) - 1 do
      local other = ""
      if cat == 0 then
        local d = r.GetTrackSendInfo_Value(tr, 0, i, "P_DESTTRACK")
        if d then other = r.GetTrackGUID(d) end
      elseif cat == -1 then
        local s = r.GetTrackSendInfo_Value(tr, -1, i, "P_SRCTRACK")
        if s then other = r.GetTrackGUID(s) end
      end
      local vals = {}
      for _, k in ipairs(SEND_KEYS) do
        vals[#vals + 1] = k .. "=" .. string.format("%.17g", r.GetTrackSendInfo_Value(tr, cat, i, k))
      end
      out[#out + 1] = table.concat({ "ROUTE", tostring(cat), other, table.concat(vals, ";") }, "\t")
      nroute = nroute + 1
    end
  end
end

if COPY_MAIN_SEND then
  out[#out + 1] = table.concat({ "MAINSEND",
    string.format("%.17g", r.GetMediaTrackInfo_Value(tr, "B_MAINSEND")),
    string.format("%.17g", r.GetMediaTrackInfo_Value(tr, "C_MAINSEND_OFFS")),
    string.format("%.17g", r.GetMediaTrackInfo_Value(tr, "C_MAINSEND_NCH")) }, "\t")
end

if COPY_GROUPING then
  local any = 0
  for _, p in ipairs(GROUP_PARAMS) do
    local lo = math.tointeger(r.GetSetTrackGroupMembership(tr, p, 0, 0) or 0) or 0
    local hi = math.tointeger(r.GetSetTrackGroupMembershipHigh(tr, p, 0, 0) or 0) or 0
    local bits = lo | (hi << 32)
    out[#out + 1] = table.concat({ "GROUP", p, tostring(bits) }, "\t")
    any = any | bits
  end
  for b = 0, 63 do if (any >> b) & 1 == 1 then ngroups = ngroups + 1 end end
end

local f = io.open(FILE, "wb")
if not f then msg("Couldn't write the copy to:\n" .. FILE) return end
f:write(table.concat(out, "\n"), "\n")
f:close()

local x, y = r.GetMousePosition()
r.TrackCtl_SetToolTip(string.format("Copied from \"%s\": %d FX, %d routes, %d groups", name, nfx, nroute, ngroups), x + 10, y + 10, true)
