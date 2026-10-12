-- SPDX-License-Identifier: GPL-3.0-or-later
--[[
    badge.servers - which server's badge table is live, and what a colour
    means on it. No game in here (TEST-2: lib/badge/test/badge_test.lua); the
    entry reads the gamestate, the pin and akacross.rp and hands them over.

    ONE TABLE PER SERVER, AND NONE UNTIL WE KNOW WHICH. The servers disagree
    about what a colour means (0x2B60DE was LSPD on Paraiso and is nothing on
    Horizon), so a wrong guess draws a confident, wrong badge. pick() returns
    nil while disconnected and on a server rp has not recognised; the manual
    pin in /bsettings is the escape hatch for one that renamed itself.
]]

local badgesM = require('akacross.badges')

local M = { _VERSION = '0.2.0' }  -- 0.2.0: Unity Roleplay replaces Paraiso as the second choice

--- The pin choices, in /bsettings order (0 = auto). `rpId` is akacross.rp's
--- profile id, `list` the akacross.badges table it draws from. The pin is
--- saved as the INDEX, so a change of order needs a config migration (badge
--- schema 2 cleared the pins that meant Paraiso).
M.SERVERS = {
    {id = 'hzrp', short = 'HZRP', label = 'Horizon Roleplay',
     rpId = 'hrp', list = badgesM.lists.hrp},
    -- empty until Unity's faction colours are captured: recognised, no badge
    {id = 'urp', short = 'URP', label = 'Unity Roleplay',
     rpId = 'urp', list = badgesM.lists.urp},
}

--[[
    pick{connected, pin, detected, profileId} -> server or nil

    `connected` first: rp's server name outlives a disconnect, so without it
    the badge would stay live on a server we have left. Then the pin (an index
    into SERVERS), then rp's detected profile.
]]
function M.pick(o)
    if not o.connected then return nil end
    local pinned = M.SERVERS[o.pin or 0]
    if pinned then return pinned end
    if not o.detected then return nil end
    for _, server in ipairs(M.SERVERS) do
        if server.rpId == o.profileId then return server end
    end
    return nil
end

--- colour (0xRRGGBB) -> label, for a server's list (empty for none).
function M.byColor(server)
    local map = {}
    for _, entry in ipairs(server and server.list or {}) do map[entry.color] = entry.label end
    return map
end

--[[
    announceUnknown(connected, server, nameKnown, announced) -> say, announced

    "Unrecognised server": once per connection, only once rp has read a name
    (the first second after a connect is not reported), and forgotten on a
    disconnect or a match.
]]
function M.announceUnknown(connected, server, nameKnown, announced)
    if server or not connected then return false, false end
    if announced or not nameKnown then return false, announced end
    return true, true
end

return M
