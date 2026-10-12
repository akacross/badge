--[[
    akacross.badges - the player-colour -> faction badge map, per server.

    WHY IT IS SHARED
    ----------------
    Three things draw this badge from the same fact: `badge.lua` (the dedicated
    mod), `hud`'s Badge row, and autobind's `FactionBadge` HUD element. Each
    carried its own copy of the table, and they had already drifted:

      badge.lua   two tables, one per server, written as clr_* names where
                  autobind has a name and hex literals where it does not
      hud         NINE signed 32-bit ints (`-14269954` is 0xFF2641FE is
                  clr_TEAM_BLUE_COLOR is Horizon's LSPD), Horizon-only, and
                  missing PB, MW and Prisoner entirely
      autobind    factionData + extraBadges, keyed 0xRRGGBB

    Nobody could check one against another by reading it. This is the one copy.

    KEYED ON 0xRRGGBB, NO ALPHA BYTE
    --------------------------------
    `sampGetPlayerColor` returns 0xAARRGGBB and the alpha byte is the server's
    business, so `colors.stripAlpha` is what turns a live colour into a key.
    `lookup` does that for you; the tables are plain RGB.

    ONE TABLE PER SERVER, AND NOTHING UNTIL THE SERVER IS KNOWN
    -----------------------------------------------------------
    Servers disagree about what a colour MEANS. Horizon's LSPD is 0x2641FE;
    Paraiso (dropped in 0.2.0) had LSPD at 0x2B60DE and LSFMD at 0xFF778E
    where Horizon's is 0xFF8282. A wrong guess does not fail visibly - it draws a
    confident, wrong badge - so `lookup` on an unknown profile returns nil
    rather than falling back to either list.

    Profile ids are akacross.rp's (`hrp`, `urp`), because rp is what answers
    "which server is this" for every other mod here.
]]

local M = { _VERSION = '0.2.0' }  -- 0.2.0: Unity Roleplay (urp, empty until captured) replaces Paraiso (prp)

-- Required for the side effect as much as the table: akacross.colors installs
-- the clr_* globals the lists below are written in terms of.
local colors = require('akacross.colors')

--[[
    The lists, in draw order. `label` is what goes on screen; 'No Badge' is a
    real entry rather than a nil, because white is a colour the server actually
    assigns and "matched, and the answer is nothing" is different from "no
    match" - see lookup().
]]
M.lists = {
    hrp = {
        {color = clr_TEAM_BLUE_COLOR, label = 'LSPD'},
        {color = clr_TEAM_FBI_COLOR,  label = 'FBI'},
        {color = clr_ARES,            label = 'ARES'},
        {color = clr_GOV,             label = 'GOV'},
        {color = clr_SASD,            label = 'SASD'},
        {color = clr_TEAM_MED_COLOR,  label = 'LSFMD'},
        {color = clr_TEAM_NEWS_COLOR, label = 'SANEWS'},
        {color = clr_DD,              label = 'DD'},
        {color = clr_YELLOW,          label = 'PB'},
        {color = clr_TWRED,           label = 'MW'},
        {color = clr_ORANGE,          label = 'Prisoner'},
        {color = clr_WHITE,           label = 'No Badge'},
    },
    --[[
        Unity Roleplay: EMPTY until its colours are captured - a mock. Unity
        runs NGG's script, not Horizon Gaming's, and a colour borrowed from
        Horizon would draw a confident, wrong badge (the failure this module
        exists to avoid). lookup() finds nothing here, so no badge is drawn.
    ]]
    urp = {},
}

--- The list for a profile, or nil. Never a fallback: see the header.
function M.list(profileId)
    return profileId and M.lists[profileId] or nil
end

--[[
    lookup(profileId, color) -> label, rgb

    `color` may carry an alpha byte; it is stripped. Returns nil when the
    profile is unknown or the colour is not in that server's list, which the
    callers render as "no badge" rather than as an error - an unmatched colour
    is the normal case for every player who is not in a faction.
]]
function M.lookup(profileId, color)
    local list = M.list(profileId)
    if not list or type(color) ~= 'number' then return nil end
    local rgb = colors.stripAlpha(color)
    for i = 1, #list do
        if list[i].color == rgb then return list[i].label, rgb end
    end
    return nil
end

--- Every profile id that has a list, for a settings picker.
function M.profileIds()
    local ids = {}
    for id in pairs(M.lists) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

return M
