--[[
   * Category:    MIDI Editor
   * Description: Legato with overlap - MIDI editor: selected notes, else time selection, else all notes
   * Based on:    Archie - Set note ends to start of next note (legato)
   * Version:     1.9
   * Changelog:   v1.9 + no hold pedal on tracks tagged iw / ib (Infinite: CC64 = legato bypass)
   *              v1.8 +hold pedal goes down 181 ms before the first note ends (was 160), ahead of
   *                     the articulation script's negative delay
   *              v1.7 +repeated notes get a hold pedal (CC64) so they retrigger, and end 80 ms
   *                     early; very short ones end halfway to the next note
   *                   + chords: rolled onsets count as one chord, held chord notes stay held
   *              v1.6 + with notes selected, only those are changed (fix: harmonies got shortened)
   *              v1.5 + works on the takes open in the MIDI editor instead of selected items
   *              v1.4 + registered in the MIDI Editor action section
   *              v1.3 + repeated notes get no overlap; they end 30 ms before the next note
   *              v1.2 + ignore muted notes
   *              v1.1 + ignore notes outside the visible item
   * Extension:   Reaper 6.37+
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


    -------------------
    -- Editable takes in the active MIDI editor
    local editor = reaper.MIDIEditor_GetActive();
    if not editor then no_undo() return end;

    local takes = {};
    local i = 0;
    while true do;
        local tk = reaper.MIDIEditor_EnumTakes(editor,i,true);
        if not tk then break end;
        takes[#takes+1] = tk;
        i = i+1;
    end;
    if #takes == 0 then;
        local tk = reaper.MIDIEditor_GetTake(editor);
        if tk then takes[1] = tk end;
    end;
    if #takes == 0 then no_undo() return end;

    -- selected notes win over the time selection
    local selOnly = false;
    for _,tk in ipairs(takes) do;
        if reaper.MIDI_EnumSelNotes(tk,-1) ~= -1 then selOnly = true break end;
    end;

    local tsStart,tsEnd = reaper.GetSet_LoopTimeRange(false,false,0,0,false);
    local useTS = not selOnly and tsEnd > tsStart;
    -------------------

    -------------------
    reaper.Undo_BeginBlock();
    reaper.PreventUIRefresh(1);
    -------------------

    for _,tk in ipairs(takes) do;
        LegatoTake(tk,useTS and tsStart,useTS and tsEnd,selOnly);
    end;

    -------------------
    reaper.PreventUIRefresh(-1);
    reaper.UpdateArrange();
    reaper.Undo_EndBlock("Legato with overlap - MIDI editor"..(selOnly and " (selected notes)" or useTS and " (time selection)" or ""),-1);
    -------------------
