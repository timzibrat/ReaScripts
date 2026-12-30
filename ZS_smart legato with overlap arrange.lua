--[[
   * Category:    Arrange + MIDI Inline Editor
   * Description: Legato with overlap - selected notes, razor areas, time selection or selected items
   * Based on:    Archie - Set note ends to start of next note (legato)
   * Version:     1.8
   * Changelog:   v1.8 + no hold pedal on tracks tagged iw / ib (Infinite: CC64 = legato bypass)
   *              v1.7 +hold pedal goes down 181 ms before the first note ends (was 160), ahead of
   *                     the articulation script's negative delay
   *              v1.6 +repeated notes get a hold pedal (CC64) so they retrigger, and end 80 ms
   *                     early; very short ones end halfway to the next note
   *                   + chords: rolled onsets count as one chord, held chord notes stay held
   *              v1.5 + selected notes count whenever the item's inline editor is open,
   *                     also from a Main-section shortcut (they were ignored before)
   *              v1.4 + selected notes only count when run from the inline editor
   *                     (leftover selections hijacked razor / time selection in arrange)
   *              v1.3 + one script for arrange and the inline editor
   *                   + priority: selected notes > razor areas > time selection > selected items
   *                   + with no item selected, the item under the mouse is used
   *              v1.2 + razor edits (take priority over item selection)
   *                   + ignore muted notes, muted items and notes outside the visible item
   *              v1.1 + repeated notes get no overlap; they end 30 ms before the next note
   * Extension:   Reaper 6.2+
--]]

    --======================================================================================
    local OVERLAP_MS = 20; -- how far each note extends past the next note's start (milliseconds)
    local REPEAT_GAP_MS = 80; -- repeated notes (same pitch) end this much before the next one (milliseconds)
    local CHORD_MS = 30; -- notes starting within this much of each other are one chord
    local HELD_MS = 250; -- a chord note ringing this far past the next chord is held, not cut
    local HOLD_PEDAL = true; -- add a hold pedal (CC64) over each repeated note
    local PEDAL_BEFORE_END_MS = 181; -- pedal goes down this much before the first note ends
    local PEDAL_AFTER_NEXT_MS = 10; -- pedal comes up this much after the repeated note starts
    local NO_PEDAL_TAGS = {"iw","ib"}; -- no pedal if the track name has one of these as a word ("Fl1 iw")
    --======================================================================================
    local PEDAL_ON,PEDAL_OFF = 126,1; -- marks the script's own pedal events (hand-drawn ones stay)


    -------------------------------------------------------
    -- Writes the hold pedals. A re-run replaces only the script's own pedals (values 126 / 1)
    -- that belong to the notes being worked on; hand-drawn pedal is left alone
    local function WritePedals(take,targets,new);
        local old,open,del = {},{},{};
        local _,_,ccCnt = reaper.MIDI_CountEvts(take);
        for i = 0,ccCnt-1 do;
            local _,_,_,pos,msg,chan,cc,val = reaper.MIDI_GetCC(take,i);
            if msg == 0xB0 and cc == 64 and (val == PEDAL_ON or val == PEDAL_OFF) then;
                del[#del+1] = i;
                if val == PEDAL_ON then;
                    open[chan] = open[chan] or pos;
                elseif open[chan] then;
                    old[#old+1] = {chan=chan,s=open[chan],e=pos};
                    open[chan] = nil;
                end;
            end;
        end;

        local all = {};
        for _,p in ipairs(new) do all[#all+1] = p end;
        for _,p in ipairs(old) do;
            local owned = false;
            for _,n in ipairs(targets) do;
                if n.nextStart and n.chan == p.chan and p.s >= n.s and p.s < n.nextStart then owned = true end;
            end;
            if not owned then all[#all+1] = p end;
        end;

        -- overlapping pedals (chords) become one
        table.sort(all,function(a,b) if a.chan ~= b.chan then return a.chan < b.chan end; return a.s < b.s end);
        local merged = {};
        for _,p in ipairs(all) do;
            local last = merged[#merged];
            if last and last.chan == p.chan and p.s <= last.e then;
                last.e = math.max(last.e,p.e);
            else;
                merged[#merged+1] = {chan=p.chan,s=p.s,e=p.e};
            end;
        end;

        if #del == 0 and #merged == 0 then return 0 end;
        for i = #del,1,-1 do reaper.MIDI_DeleteCC(take,del[i]) end;
        for _,p in ipairs(merged) do;
            reaper.MIDI_InsertCC(take,false,false,p.s,0xB0,p.chan,64,PEDAL_ON);
            reaper.MIDI_InsertCC(take,false,false,p.e,0xB0,p.chan,64,PEDAL_OFF);
        end;
        -- square shape, or a linear CC default would ramp the pedal up and down
        local _,_,newCnt = reaper.MIDI_CountEvts(take);
        for i = 0,newCnt-1 do;
            local _,_,_,_,msg,_,cc,val = reaper.MIDI_GetCC(take,i);
            if msg == 0xB0 and cc == 64 and (val == PEDAL_ON or val == PEDAL_OFF) then;
                reaper.MIDI_SetCCShape(take,i,0,0,true);
            end;
        end;
        return 1;
    end;
    -------------------------------------------------------


    -------------------------------------------------------
    local function no_undo()reaper.defer(function()end)end;
    -------------------------------------------------------


    -------------------------------------------------------
    -- Legato + overlap on one take. Only unmuted notes starting inside the visible item
    -- and inside rStart..rEnd (project time; nil = whole item); with selOnly, only selected notes
    local function LegatoTake(take,rStart,rEnd,selOnly);
        local _,noteCnt = reaper.MIDI_CountEvts(take);
        if noteCnt == 0 then return 0 end;

        local item = reaper.GetMediaItemTake_Item(take);
        local itemPos = reaper.GetMediaItemInfo_Value(item,'D_POSITION');
        local itemEnd = itemPos + reaper.GetMediaItemInfo_Value(item,'D_LENGTH');
        local itemEndPPQ = reaper.MIDI_GetPPQPosFromProjTime(take,itemEnd);

        local _,trackName = reaper.GetSetMediaTrackInfo_String(reaper.GetMediaItem_Track(item),'P_NAME','',false);
        local usePedal = HOLD_PEDAL;
        for _,tag in ipairs(NO_PEDAL_TAGS) do;
            if (" "..trackName:lower().." "):find("[^%w]"..tag.."[^%w]") then usePedal = false end;
        end;

        local rangeStart = math.max(itemPos,rStart or itemPos);
        local rangeEnd   = math.min(itemEnd,rEnd or itemEnd);
        if rangeEnd <= rangeStart then return 0 end;
        local rangeStartPPQ = reaper.MIDI_GetPPQPosFromProjTime(take,rangeStart);
        local rangeEndPPQ   = reaper.MIDI_GetPPQPosFromProjTime(take,rangeEnd);

        local targets,samePitch = {},{};
        for i = 0,noteCnt-1 do;
            local _,sel,muted,s,e,chan,pitch = reaper.MIDI_GetNote(take,i);
            if not muted then; -- muted notes are ignored completely
                local k = chan*128+pitch;
                samePitch[k] = samePitch[k] or {};
                samePitch[k][#samePitch[k]+1] = s;
                if s >= rangeStartPPQ and s < rangeEndPPQ and (sel or not selOnly) then;
                    targets[#targets+1] = {idx=i,s=s,e=e,chan=chan,pitch=pitch};
                end;
            end;
        end;

        local function Time(p) return reaper.MIDI_GetProjTimeFromPPQPos(take,p) end;
        local starts = {};
        for _,n in ipairs(targets) do starts[#starts+1] = n.s end;
        table.sort(starts);

        local chords = {}; -- first and last start of each chord (a single note is a chord of 1)
        for _,p in ipairs(starts) do;
            local c = chords[#chords];
            if c and Time(p)-Time(c.first) <= CHORD_MS/1000 then;
                c.last = p;
                c.size = c.size+1;
            else;
                chords[#chords+1] = {first=p,last=p,size=1};
            end;
        end;

        local changed = 0;
        local pedals = {};
        for _,n in ipairs(targets) do;
            local own;
            for i,c in ipairs(chords) do;
                if n.s >= c.first and n.s <= c.last then own = i break end;
            end;
            local j = own+1;
            -- held voice in a chord: aim for the chord near where it ends now, not the very next one
            if chords[own].size > 1 then;
                local from = Time(n.e)-HELD_MS/1000;
                while chords[j] and Time(chords[j].first) < from do j = j+1 end;
            end;
            local nxt = chords[j];
            n.nextStart = nxt and nxt.first;

            if nxt then; -- last chord of the group stays as is
                local newEnd = reaper.MIDI_GetPPQPosFromProjTime(take,Time(nxt.last)+OVERLAP_MS/1000);
                newEnd = math.floor(newEnd+0.5);
                -- overlap may not run past the item end
                newEnd = math.min(newEnd,itemEndPPQ);
                -- repeated note (same pitch/channel would be hit): no overlap, end REPEAT_GAP_MS early
                local repStart;
                for _,s in ipairs(samePitch[n.chan*128+n.pitch]) do;
                    if s > n.s and s < newEnd and (not repStart or s < repStart) then repStart = s end;
                end;
                if repStart then;
                    local rt = reaper.MIDI_GetProjTimeFromPPQPos(take,repStart);
                    local gap = math.min(REPEAT_GAP_MS/1000,(rt-reaper.MIDI_GetProjTimeFromPPQPos(take,n.s))/2);
                    newEnd = math.floor(reaper.MIDI_GetPPQPosFromProjTime(take,rt-gap)+0.5);
                    if usePedal and newEnd > n.s then;
                        local noteT = reaper.MIDI_GetProjTimeFromPPQPos(take,n.s);
                        local endT = rt-gap;
                        -- not before the previous note's overlap is over, or the pedal would hold it
                        local downT = math.max(endT-PEDAL_BEFORE_END_MS/1000,noteT+(OVERLAP_MS+5)/1000);
                        downT = math.max(noteT,math.min(downT,endT-0.005));
                        local down = math.floor(reaper.MIDI_GetPPQPosFromProjTime(take,downT)+0.5);
                        local up = math.floor(reaper.MIDI_GetPPQPosFromProjTime(take,rt+PEDAL_AFTER_NEXT_MS/1000)+0.5);
                        pedals[#pedals+1] = {chan=n.chan,s=down,e=math.min(up,math.floor(itemEndPPQ)-1)};
                    end;
                end;
                if newEnd > n.s and newEnd ~= n.e then;
                    reaper.MIDI_SetNote(take,n.idx,nil,nil,nil,newEnd,nil,nil,nil,true);
                    changed = changed+1;
                end;
            end;
        end;

        if HOLD_PEDAL and #targets > 0 then changed = changed+WritePedals(take,targets,pedals) end;
        if changed > 0 then reaper.MIDI_Sort(take) end;
        return changed;
    end;
    -------------------------------------------------------


    -------------------------------------------------------
    -- Active MIDI take of an unmuted item, or nil
    local function MidiTake(item);
        if not item or reaper.GetMediaItemInfo_Value(item,'B_MUTE') ~= 0 then return end;
        local tk = reaper.GetActiveTake(item);
        if tk and reaper.TakeIsMIDI(tk) then return tk end;
    end;
    -------------------------------------------------------


    -------------------------------------------------------
    -- What to work on, first match wins:
    -- 1. selected notes, in the selected items or the item under the mouse (inline editor only)
    -- 2. razor areas with MIDI items under them
    -- 3. time selection, on the selected items inside it
    -- 4. the selected items, whole (no item selected: the item under the mouse)
    -- Returns jobs {take,s,e,selOnly} and a label for the undo point
    local function GetJobs();
        local selItems = {};
        for i = 0,reaper.CountSelectedMediaItems(0)-1 do;
            local item = reaper.GetSelectedMediaItem(0,i);
            if MidiTake(item) then selItems[#selItems+1] = item end;
        end;
        local x,y = reaper.GetMousePosition();
        local mouseItem = reaper.GetItemFromPoint(x,y,false);
        if not MidiTake(mouseItem) then mouseItem = nil end;
        local baseItems = selItems;
        if #baseItems == 0 and mouseItem then baseItems = {mouseItem} end;

        local jobs = {};

        -- 1. selected notes, only where they're visible: the item's inline editor is open, or the
        -- script runs from the inline editor section. Reaper keeps notes selected after the editor
        -- closes, and in arrange that leftover selection is invisible.
        -- Shortcuts bound in Main also fire inside the inline editor, so the section alone isn't enough.
        local _,_,section = reaper.get_action_context();
        local function NotesVisible(tk);
            if section == 32062 then return true end; -- MIDI Inline Editor action section
            return reaper.BR_IsMidiOpenInInlineEditor ~= nil and reaper.BR_IsMidiOpenInInlineEditor(tk);
        end;
        local noteItems = {table.unpack(selItems)};
        if mouseItem and not reaper.IsMediaItemSelected(mouseItem) then noteItems[#noteItems+1] = mouseItem end;
        for _,item in ipairs(noteItems) do;
            local tk = MidiTake(item);
            if NotesVisible(tk) and reaper.MIDI_EnumSelNotes(tk,-1) ~= -1 then jobs[#jobs+1] = {take=tk,selOnly=true} end;
        end;
        if #jobs > 0 then return jobs,"selected notes" end;

        -- 2. razor areas (track-level only; envelope razor edits are skipped)
        for t = 0,reaper.CountTracks(0)-1 do;
            local track = reaper.GetTrack(0,t);
            local _,str = reaper.GetSetMediaTrackInfo_String(track,'P_RAZOREDITS','',false);
            local ranges = {};
            for a,b,guid in str:gmatch('(%S+) (%S+) (%S+)') do;
                if guid == '""' then ranges[#ranges+1] = {tonumber(a),tonumber(b)} end;
            end;
            for i = 0,(#ranges > 0 and reaper.CountTrackMediaItems(track) or 0)-1 do;
                local item = reaper.GetTrackMediaItem(track,i);
                local tk = MidiTake(item);
                if tk then;
                    local pos = reaper.GetMediaItemInfo_Value(item,'D_POSITION');
                    local fin = pos + reaper.GetMediaItemInfo_Value(item,'D_LENGTH');
                    for _,r in ipairs(ranges) do;
                        if r[1] < fin and r[2] > pos then jobs[#jobs+1] = {take=tk,s=r[1],e=r[2]} end;
                    end;
                end;
            end;
        end;
        if #jobs > 0 then return jobs,"razor edits" end;

        -- 3. time selection on the selected items inside it
        local tsStart,tsEnd = reaper.GetSet_LoopTimeRange(false,false,0,0,false);
        if tsEnd > tsStart then;
            for _,item in ipairs(baseItems) do;
                local pos = reaper.GetMediaItemInfo_Value(item,'D_POSITION');
                local fin = pos + reaper.GetMediaItemInfo_Value(item,'D_LENGTH');
                if pos < tsEnd and fin > tsStart then jobs[#jobs+1] = {take=MidiTake(item),s=tsStart,e=tsEnd} end;
            end;
            if #jobs > 0 then return jobs,"time selection" end;
        end;

        -- 4. whole items
        for _,item in ipairs(baseItems) do jobs[#jobs+1] = {take=MidiTake(item)} end;
        return jobs,"selected items";
    end;
    -------------------------------------------------------


    -------------------
    local jobs,label = GetJobs();
    if #jobs == 0 then no_undo() return end;
    -------------------

    -------------------
    reaper.Undo_BeginBlock();
    reaper.PreventUIRefresh(1);
    -------------------

    for _,j in ipairs(jobs) do;
        LegatoTake(j.take,j.s,j.e,j.selOnly);
    end;

    -------------------
    reaper.PreventUIRefresh(-1);
    reaper.UpdateArrange();
    reaper.Undo_EndBlock("Legato with overlap - "..label,-1);
    -------------------
