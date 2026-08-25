--[[
* Addons - Copyright (c) 2024 Ashita Development Team
* Contact: https://www.ashitaxi.com/
* Contact: https://discord.gg/Ashita
*
* This file is part of Ashita.
*
* Ashita is free software: you can redistribute it and/or modify
* it under the terms of the GNU General Public License as published by
* the Free Software Foundation, either version 3 of the License, or
* (at your option) any later version.
*
* Ashita is distributed in the hope that it will be useful,
* but WITHOUT ANY WARRANTY; without even the implied warranty of
* MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
* GNU General Public License for more details.
*
* You should have received a copy of the GNU General Public License
* along with Ashita.  If not, see <https://www.gnu.org/licenses/>.
--]]

addon.name      = 'conquest';
addon.author    = 'AddonsXI';
addon.version   = '1.0.3';
addon.link      = 'https://github.com/AddonsXI';
addon.desc      = 'Shows who controls each conquest region.';

require('common');
local chat = require('chat');

-- 0x5E carries one controller byte per region from 0x1D, spaced four apart.
local BASE_OFFSET = 0x1D;
local OFFSET_STEP = 4;

-- Order is the packet layout, not display order. Reordering mislabels every region.
local REGIONS = T{
    'Ronfaure',
    'Zulkheim',
    'Norvallen',
    'Gustaberg',
    'Derfland',
    'Sarutabaruta',
    'Kolshushu',
    'Aragoneu',
    'Fauregandi',
    'Valdeaunia',
    'Qufim',
    'Li\'Telor',
    'Kuzotz',
    'Vollbow',
    'Elshimo Lowlands',
    'Elshimo Uplands',
    'Tu\'Lia',
    'Movalpolos',
    'Tavnazian Archipelago',
};

-- Keyed by the controller byte. Colors are the game's chat codes, see libs/chat.lua.
local CONTROLLERS = T{
    [0] = { name = 'Neutral',    color = 67 }, -- grey
    [1] = { name = 'San d\'Oria', color = 76 }, -- red
    [2] = { name = 'Bastok',     color = 71 }, -- blue
    [3] = { name = 'Windurst',   color = 69 }, -- yellow
    [4] = { name = 'Beastmen',   color = 79 }, -- lime
};

-- A packet shorter than this would unpack past its end.
local MIN_PACKET_SIZE = BASE_OFFSET + (#REGIONS - 1) * OFFSET_STEP + 1;

-- Seconds. A real reply lands in well under one; past this a 0x5E is the weekly tally.
local REPLY_WINDOW = 10;

local conquest = T{
    regionControllers = T{},

    -- Only our own reply prints. Packets the server sends by itself update it silently.
    awaitingPacket = false,
    requestedAt = 0,

    -- Which request is outstanding, so an earlier timer cannot call a later one unanswered.
    requestId = 0,
};

-- The same request the client sends when you open the conquest menu.
local function requestConquest()
    conquest.awaitingPacket = true;
    conquest.requestedAt = ashita.time.get_tick();
    conquest.requestId = conquest.requestId + 1;

    local packet = struct.pack('L', 0);
    AshitaCore:GetPacketManager():AddOutgoingPacket(0x5A, packet:totable());

    -- Without this an unanswered request prints nothing and looks like it did nothing.
    local id = conquest.requestId;
    ashita.tasks.once(REPLY_WINDOW, function ()
        if (conquest.awaitingPacket and conquest.requestId == id) then
            conquest.awaitingPacket = false;
            print(chat.header(addon.name)
                :append(chat.message('No answer from the server. Try again in a moment.')));
        end
    end);
end

-- 0 is out, 1 is loading, 2 is in the world.
local function inWorld()
    return AshitaCore:GetMemoryManager():GetPlayer():GetLoginStatus() == 2;
end

-- Grouped by faction, most held first, alphabetical within a faction.
local function printRegions()
    -- Walked from CONTROLLERS so a faction added there needs no second edit.
    local buckets = T{};
    for id in pairs(CONTROLLERS) do
        buckets[id] = T{ regions = T{}, count = 0 };
    end

    -- 0 is a real answer, meaning no nation holds it. Only outside 0 to 4 is unrecognized.
    local unknown = T{};

    for i, regionName in ipairs(REGIONS) do
        local ctrlId = conquest.regionControllers[i];
        local bucket = buckets[ctrlId];

        if bucket then
            bucket.count = bucket.count + 1;
            bucket.regions:append(regionName);
        else
            unknown:append(regionName);
        end
    end

    local order = T{};
    for id, bucket in pairs(buckets) do
        if bucket.count > 0 then
            table.sort(bucket.regions);
            order:append(id);
        end
    end

    table.sort(order, function(a, b)
        return buckets[a].count > buckets[b].count;
    end);

    for _, id in ipairs(order) do
        local ctrl = CONTROLLERS[id];
        local bucket = buckets[id];

        print(
            chat.header(addon.name)
                :append(chat.color1(
                    ctrl.color,
                    ('%s (%d): %s'):fmt(
                        ctrl.name,
                        bucket.count,
                        table.concat(bucket.regions, ', ')
                    )
                ))
        );
    end

    if #unknown > 0 then
        table.sort(unknown);
        print(
            chat.header(addon.name)
                :append(chat.message('Unknown: ' .. table.concat(unknown, ', ')))
        );
    end
end

ashita.events.register('command', 'command_cb', function(e)
    local args = e.command:args();
    if (#args == 0) then return; end

    local cmd = args[1]:lower();
    if (cmd ~= '/conquest' and cmd ~= '/regions') then return; end

    e.blocked = true;

    if (next(conquest.regionControllers)) then
        printRegions();
    elseif (not inWorld()) then
        print(chat.header(addon.name)
            :append(chat.message('Not in the world yet, so there is nobody to ask.')));
    else
        requestConquest();
    end
end);

ashita.events.register('packet_in', 'conquest_packet_cb', function(e)
    if (e.id ~= 0x5E) then return; end
    -- e.data is what actually gets unpacked, and another addon may have rewritten it.
    if (e.size < MIN_PACKET_SIZE) or (#e.data < MIN_PACKET_SIZE) then return; end

    -- Every copy updates the cache, not only ours. The tally lands for everyone at once,
    -- so a client left running across it corrects itself.
    for i = 1, #REGIONS do
        -- +1 turns the packet's zero based offset into Lua's one based indexing.
        local offset = BASE_OFFSET + (i - 1) * OFFSET_STEP;
        conquest.regionControllers[i] = struct.unpack('B', e.data, offset + 1);
    end

    -- Printing stays tied to the request. The flag clears either way, or an unanswered
    -- request would leave it set and the next tally would print unasked.
    if (conquest.awaitingPacket) then
        local fresh = (ashita.time.get_tick() - conquest.requestedAt) <= REPLY_WINDOW * 1000;
        conquest.awaitingPacket = false;
        if (fresh) then
            printRegions();
        end
    end
end);