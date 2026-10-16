-- SPDX-License-Identifier: GPL-3.0-or-later
script_name("badge")
script_description("Faction badge overlay driven by your SA-MP player colour.")
script_version("0.4.7")
script_authors("akacross")
script_url("https://gitlab.com/akacross/badge")

-- Profiler first (akacross.perf): it has to see every wait() and event handler
-- this script registers. Inert until /perf turns it on for every mod at once.
do local ok, perf = pcall(require, 'akacross.perf'); if ok then perf.setup{env = getfenv(1)} end end

--[[
    badge - draws your faction badge over the game, picked by your player
    colour.

    WHAT CHANGED IN 0.4.1

    1. The settings menu is mimgui, not the old `imgui` wrapper. That wrapper
       is the ImBool/ImInt/ImBuffer generation: every frame rebuilt a fresh
       ImBool from a Lua bool and threw it away, which is why the old panel
       had lines like `imgui.Checkbox(u8'Toggle', imgui.ImBool(badge.toggle[1]))`
       with the actual state flipped by hand afterwards. mimgui edits cdata in
       place, so the widget IS the setting.

    2. Colour matching is HEX, keyed on 0xRRGGBB, mostly from akacross.colors -
       the same clr_* values autobind builds factionData and extraBadges from.
       The old list was nine signed 32-bit literals (`-14269954` is 0xFF2641FE
       is clr_TEAM_BLUE_COLOR is LSPD), which nobody could check against
       autobind by reading it.

       There is now ONE TABLE PER SERVER, because the servers disagree: PGRP's
       LSPD is 0x2B60DE, Horizon's is 0x2641FE, and PGRP has badges (NG, TOW)
       Horizon does not. Nothing is loaded until a server is identified - see
       SERVERS below for why an empty table beats a guess.

    3. Config moved from config/badge.ini (JSON, despite the extension) to
       config/badge/*.json through akacross.config. The old file is migrated
       on first run and left alone afterwards.

    WHAT DELIBERATELY DID NOT CHANGE

    The badge itself is still MoonLoader's D3D font, not ImGui's. The point of
    this script is a chosen Windows font at a chosen size with border and
    shadow flags; ImGui has one baked face per atlas entry and no outline, so
    drawing the badge through it would cost the feature to gain nothing.
    mimgui owns the settings window; the D3D font owns the badge.

    Since 0.4.5 that font is drawn through akacross.draw as the overlay host's
    `badge:text` stream (CO-7, priority 150: above hud:main, below autobind's
    elements), so the badge stacks with hud's and autobind's drawing in one
    order instead of in script load order.

    WHAT CHANGED IN 0.4.2

    1. NOOSE replaces NG for PGRP (0x930A16).

    2. The two colour tables moved to `akacross.badges`. hud carried nine
       signed ints of the Horizon one and autobind a third copy, and they had
       already drifted - hud's was Horizon-only and had no PB, MW or Prisoner.
       One copy now, and this mod reads it rather than owning it.

    3. OVERLAP IS ARBITRATED, not left to the user. hud and autobind draw the
       same badge from the same colour; before this all of them drew. They
       claim `badge.render` through akacross.claims now. hud claims at priority
       10 and this mod at the default, so where both are loaded hud draws and
       this one stands down - and unloading hud hands it straight back, with
       no flag to remember to flip. Alone, this mod draws exactly as before:
       claims resolves everything to owned when there is nothing to coordinate
       with.

    autobind's FactionBadge joined from b54 and claims at priority -10, so the
    full order is hud (10) > this mod (0) > autobind (-10). The negative is
    load bearing: claims breaks a priority TIE on script name ascending, so
    autobind at the default would beat this mod on the letter A.
]]

local thisScriptRef = thisScript()
local scriptName    = thisScriptRef.name
local scriptVersion = thisScriptRef.version
local shortName     = "badge"
local MOD_ID        = 'badge'
local REPO_URL      = 'https://gitlab.com/akacross/badge'
local RELEASE_REF   = 'v' .. scriptVersion

-- Exit gate. Set true in onScriptTerminate so the OnFrame draw callback stops
-- before the D3D teardown. docs/CRASH_ANALYSIS.md step 0 (the #7/#8/#9 family):
-- the fault fires on a plain /q quit, drawing into a device that is being
-- released, so a renderer that keeps running through teardown is the exposure.
-- carbCrosshair.lua:824 is the reference implementation.
local terminating = false

-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
-- Fourteen dependencies, most of them shared modules that a fresh install may not have yet.
-- That is well past where deps earns its place (docs/SHARED_RUNTIME.md, section
-- 6 step 2: "about three dependencies up"). The bare-require version of this
-- script fails on a fresh install with a stack trace naming whichever module
-- happened to be required first, which says nothing about what to install.
local DEPENDENCIES = {
    {name = 'ffi',                 var = 'ffi'},
    {name = 'akacross.mimgui',     var = 'imgui'},
    {name = 'vkeys',               var = 'keys'},
    {name = 'akacross.colors',     var = 'colorsM'},   -- also installs the clr_* globals
    {name = 'akacross.render',     var = 'renderM'},   -- font flags and alignment factors
    {name = 'akacross.draw',       var = 'drawM'},     -- the badge text, through the overlay host
    {name = 'akacross.config',     var = 'configM'},
    {name = 'akacross.log',        var = 'logM'},
    {name = 'akacross.commands',   var = 'cmdM'},   -- chat commands, handed back on terminate
    {name = 'akacross.scale',      var = 'scaleM'},
    {name = 'akacross.style',      var = 'styleM'},
    {name = 'akacross.window',     var = 'windowM'},
    {name = 'akacross.cursor',     var = 'cursorM'},
    {name = 'akacross.interface',  var = 'ifaceM'},
    {name = 'akacross.imgui_funcs',var = 'imgui_funcs'},
    {name = 'akacross.notifications', var = 'notification'},
    {name = 'akacross.font_atlas', var = 'fontAtlasM'},
    {name = 'akacross.app',        var = 'appM'},
    {name = 'akacross.updater',       var = 'updaterM'},   -- the release flow (UI-free)
    {name = 'akacross.update_ui',     var = 'updateUiM'},   -- its banner, section and window
    {name = 'akacross.hotkeys',    var = 'hotkeysM'},   -- the bind set (editor: akacross.keybinds)
    {name = 'akacross.rp',         var = 'rpM'},        -- which server: the profile it detected
    --[[
        The colour -> badge map. This script carried both server tables; hud
        carried nine signed ints of the Horizon one and autobind a third copy.
        akacross.badges is the single copy - see its header for why they could
        not be checked against each other by reading them.
    ]]
    {name = 'akacross.badges',     var = 'badgesM'},
    {name = 'badge.servers',     var = 'serversM'},   -- which server's table, what a colour means
    --[[
        Cross-script ownership. OPTIONAL: without it this mod draws, which is
        the right answer for the only script running - claims resolves
        everything to owned when it cannot coordinate.
    ]]
    {name = 'akacross.claims',     var = 'claimsM'},
}

-- Self-heal list: every file of the release closure that is ours to serve,
-- fetched by deps when absent (lib/akacross/test/entry_check.lua checks it is
-- complete). Third-party libraries are not ours to redistribute and stay out.
-- Not DEPENDENCIES, whose order is the require sequence.
local OWN_FILES = {
    'akacross/badges.lua', 'akacross/carbJsonConfig.lua', 'akacross/claims.lua',
    'akacross/colors.lua', 'akacross/config.lua', 'akacross/cursor.lua', 'akacross/deps.lua',
    'akacross/hash.lua', 'akacross/imgui_funcs.lua', 'akacross/interface.lua', 'akacross/log.lua',
    'akacross/overlay_client.lua', 'akacross/render.lua', 'akacross/scale.lua',
    'akacross/style.lua', 'akacross/window.lua', 'akacross/omp_browser.lua',
    'akacross/app.lua', 'akacross/font_atlas.lua', 'akacross/notifications.lua',
    'akacross/hotkeys.lua', 'akacross/keybinds.lua',
    'akacross/update_ui.lua', 'akacross/updater.lua',
    'akacross/rp.lua',
    'akacross/commands.lua',
    'akacross/perf.lua', 'akacross/perf_host.lua',   -- /perf, every mod at once
    'akacross/draw.lua',
    'badge/servers.lua',
}

-- ---------------------------------------------------------------------------
-- Bootstrap (BOOT-2/3): the same bytes in every mod - only the identity locals
-- (MOD_ID, REPO_URL, RELEASE_REF), DEPENDENCIES and OWN_FILES above it differ.
-- lib/akacross/test/entry_check.lua fails any entry whose copy has drifted.
-- ---------------------------------------------------------------------------

-- Pinned to THIS release's tag, never a branch. A repair restores the bytes the
-- installed version shipped; fetching a missing file from main would install
-- newer code nobody asked for, which is an update - and updates are offered,
-- never pushed.
local LIB_URL = REPO_URL .. '/-/raw/' .. RELEASE_REF .. '/lib/'

-- Stage zero: fetch deps.lua itself when it is the file that is missing or too
-- old to run deps.prepare. Natives only - it repairs the thing it would import.
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then
        return false
    end
    local path = getWorkingDirectory() .. '\\lib\\akacross\\deps.lua'
    local probe = io.open(path, 'rb')
    local text = probe and probe:read('*a') or ''
    if probe then probe:close() end
    if text:find('function deps.prepare', 1, true) then return false end
    if #text > 0 then
        -- an old copy is replaced at most once per version: a tag still
        -- serving it must not be refetched every launch
        local markerDir = getWorkingDirectory() .. '\\config\\' .. MOD_ID
        local mf = io.open(markerDir .. '\\.depsboot', 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(markerDir)
        mf = io.open(markerDir .. '\\.depsboot', 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end

    print('[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing') .. ' - fetching it, then repairing the rest')
    createDirectory(getWorkingDirectory() .. '\\lib')
    createDirectory(getWorkingDirectory() .. '\\lib\\akacross')
    local staging = path .. '.new'
    os.remove(staging)
    downloadUrlToFile(LIB_URL .. 'akacross/deps.lua', staging, function(_, status)
        if status == 6 then
            lua_thread.create(function()
                wait(750)   -- status 6 fires before the handle closes
                if not loadfile(staging) then os.remove(staging) return end
                os.remove(path)
                if not os.rename(staging, path) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(path, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end
    end)
    return true
end

if bootstrapDeps() then
    function main() wait(-1) end
    return
end

-- Everything after stage zero is deps.prepare: sync against this release's
-- manifest (fetched once when absent), self-heal missing files, then load
-- DEPENDENCIES in order. `repairing` means a download is under way and the
-- script reloads when it lands, so this instance parks.
local okDeps, deps = pcall(require, 'akacross.deps')
if not (okDeps and type(deps) == 'table' and deps.prepare) then
    print('[' .. shortName:upper() .. '] cannot start - lib/akacross/deps.lua is unavailable')
    return
end
local modules, depReport, repairing = deps.prepare{
    label        = shortName:upper(),
    mod          = MOD_ID,
    version      = scriptVersion,
    manifestUrls = {   -- this version's manifest only; deps rejects any other version
        LIB_URL .. MOD_ID .. '/manifest.lua',
    },
    files        = OWN_FILES,
    baseUrl      = LIB_URL,
    markerDir    = getWorkingDirectory() .. '\\config\\' .. MOD_ID,
    reinstallUrl = REPO_URL .. '/-/releases',
    reload       = function() thisScriptRef:reload() end,
    dependencies = DEPENDENCIES,
}
if repairing then
    function main() wait(-1) end
    return
end
-- deps.load has already printed what is missing and installed a main() that
-- repeats it in chat; a module cannot abort the chunk that required it.
if not depReport.ok then return end

local ffi        = modules.ffi
local imgui      = modules.imgui
local keys       = modules.keys
local colorsM    = modules.colorsM
local renderM    = modules.renderM
local drawM      = modules.drawM
local configM    = modules.configM
local scaleM     = modules.scaleM
local styleM     = modules.styleM
local windowM    = modules.windowM
local cursorM    = modules.cursorM
local ifaceM     = modules.ifaceM
local imgui_funcs = modules.imgui_funcs
local notification = modules.notification
local fontAtlasM = modules.fontAtlasM
local appM       = modules.appM
local updaterM   = modules.updaterM
local updateUiM  = modules.updateUiM
local hotkeysM   = modules.hotkeysM

-- errors and warnings to moonloader.log, info and above to logs\akacross.log
local logM = modules.logM
local cmdM = modules.cmdM
local log = logM.setup{name = scriptName}
local badgesM    = modules.badgesM
local claimsM    = modules.claimsM
local serversM   = modules.serversM
local rpM        = modules.rpM

local new = imgui.new

--[[
    THE BADGE CLAIM.

    hud and autobind draw this same badge from the same player colour, and
    before this nobody asked - loading two of them drew two badges. They
    arbitrate through akacross.claims now.

    This mod claims at the DEFAULT priority while enabled and hud claims at 10
    while its badge row is enabled, so the higher-priority active renderer
    draws. Disabling either renderer releases its claim; its settings remain
    available, and unloading the winner hands the badge straight back.
]]
local BADGE_CLAIM = 'badge.render'

-- The claim set (akacross.claims), at the default priority; badge.render is
-- claimed while the badge is enabled (syncBadgeClaim).
local claimSet = claimsM.join{script = scriptName, log = log}

local function chatMessage(message, color)
    if not isSampAvailable() then return end
    sampAddChatMessage(("{%06x}[%s]{FFFFFF} %s"):format(color or clr_LIGHTGREY, scriptName, message), -1)
end

--- Lua string out of a `new.char[n]` config field.
local function cstr(buf)
    return ffi.string(buf)
end

-- ---------------------------------------------------------------------------
-- Colour -> badge
-- ---------------------------------------------------------------------------
--[[
    HEX, not signed ints, and keyed on 0xRRGGBB with no alpha byte.

    sampGetPlayerColor returns 0xAARRGGBB and the alpha byte is the server's
    business, not ours - colorsM.stripAlpha is what turns it into a key, which
    is exactly what autobind's HUD does with the same lookup
    (lib/autobind/hud.lua:92).

    Entries that autobind also knows are written as the clr_* name rather than
    a literal, so those cannot drift apart from autobind's factionData and
    extraBadges without one of them failing to name a colour that exists. The
    Horizon list is exactly autobind's set.
]]

--[[
    The lists moved to akacross.badges (0.1.0). They were written out here as
    `pgrp_color_list` and `hzrp_color_list`, and hud and autobind each carried
    their own copy of the same fact - which had already drifted: hud's was
    Horizon-only and missing PB, MW and Prisoner.

    PGRP's list went with PGRP. Unity Roleplay's is empty until its colours
    are captured: Unity runs NGG's script, so Horizon's colours are not assumed
    to mean anything there.
]]

--[[
    ONE TABLE PER SERVER, and none of them until we know which server we are on.

    Servers disagree about what a colour means. 0x2B60DE was LSPD on PGRP and
    is nothing at all on Horizon; Horizon's LSFMD is 0xFF8282 where PGRP's was
    0xFF778E. So a wrong guess does not fail visibly - it draws a confident,
    wrong badge - which makes "no badge until identified" the only safe default.
    BADGE_LIST therefore starts empty and stays empty while disconnected.

    Which server it is comes from akacross.rp (rpM.tick() in main attaches the
    profile; `rpId` names it here), so badge recognises a server exactly when
    every other mod does. A server that renames itself out of rp's match is
    what the manual pin in /bsettings is for.
]]
rpM.setup{script = scriptName, claims = false, log = log.scope('rp').line}

-- The tables, the pick and the colour map are badge.servers' (host-tested).
local SERVERS = serversM.SERVERS

local EMPTY_LIST = {}

-- Reassigned by applyServer, never rebuilt in place: every reader below closes
-- over these two locals as upvalues, so pointing them at another table is what
-- makes a server switch visible everywhere at once.
local BADGE_LIST = EMPTY_LIST
local BADGE_BY_COLOR = {}
local currentServer = nil

--- Swap in a server's table (or nil for none). The per-entry swatch and hex
--- string are cached on the entry the first time it is used and kept: the
--- tables are module-level and a reconnect must not re-allocate an ImVec4 per
--- badge.
local function applyServer(server)
    currentServer = server
    BADGE_LIST = server and server.list or EMPTY_LIST
    BADGE_BY_COLOR = serversM.byColor(server)
    for _, entry in ipairs(BADGE_LIST) do
        if not entry.vec then
            local c = colorsM.convertColor(entry.color, true, false)
            entry.vec = imgui.ImVec4(c.r, c.g, c.b, 1.0)
            entry.hex = ("#%06X"):format(entry.color)
        end
    end
end

--- The server we are on, or nil. Gamestate first: rp.serverName()
--- keeps answering the last session's name after a disconnect, so asking it
--- without the gate would leave the badge live on a server we have left.
local function detectServer()
    return serversM.pick{
        connected = sampGetGamestate() == 3,
        pin = Badge.Server[0],
        detected = rpM.detected(),
        profileId = rpM.profileId(),
    }
end

--- Poll for a change of server (or of the manual pin) and swap the table.
--- Cheap enough to call on a timer rather than hooking connect/disconnect:
--- a gamestate read and a table walk, once a second.
local SERVER_POLL = 1.0
local lastServerPoll = 0
local announcedUnknown = false

-- Raised by the settings panel when the pin changes; consumed by the main
-- loop, which is where the SA-MP calls belong.
local serverDirty = false

local function updateServer(force)
    local now = os.clock()
    if not force and (now - lastServerPoll) < SERVER_POLL then return end
    lastServerPoll = now

    local server = detectServer()
    if server ~= currentServer then
        applyServer(server)
        if server and #BADGE_LIST == 0 then
            -- recognised, but nothing captured for it yet (Unity)
            chatMessage(("%s detected - no badge colours for it yet."):format(server.label), clr_YELLOW)
        elseif server then
            chatMessage(("%s detected - %d badge colours loaded.")
                :format(server.label, #BADGE_LIST), clr_REALGREEN)
        end
    end

    -- Connected but unrecognised: said once, because the symptom (no badge,
    -- ever) is otherwise indistinguishable from a broken script. Decided on
    -- every poll, not only on a change - an unrecognised server is nil before
    -- and after, so a change-only check never said it.
    local name = rpM.serverName()
    local say
    say, announcedUnknown = serversM.announceUnknown(sampGetGamestate() == 3, server,
        name ~= nil and name ~= '', announcedUnknown)
    if say then
        chatMessage(("unrecognised server '%s' - no badge colours. Pin one in /bsettings.")
            :format(name), clr_YELLOW)
    end
end

local storedColors = {}

--- The badge for the local player, or nil when the colour matches nothing.
--- Second return is the plain 0xRRGGBB, which the panel shows even when
--- unmatched - "your colour is #A1B2C3 and nothing claims it" is the only
--- useful thing to say when a server changes a faction colour on us.
local function resolveBadge()
    -- Guarded because the panel can be drawn from the render thread at any
    -- gamestate, and sampGetPlayerColor on a pool that does not exist yet is
    -- a fault rather than a nil.
    if not isSampAvailable() then return nil, nil end
    local ok, playerId = sampGetPlayerIdByCharHandle(PLAYER_PED)
    if not ok then return nil, nil end
    local rgb = colorsM.stripAlpha(sampGetPlayerColor(playerId))
	if storedColors[playerId] ~= rgb then
		storedColors[playerId] = rgb
		log.debug("player colour changed to #%06X", rgb)
	end
    return BADGE_BY_COLOR[rgb], rgb
end

-- ---------------------------------------------------------------------------
-- Config
-- ---------------------------------------------------------------------------
local screenX, screenY = getScreenResolution()
screenRes = imgui.ImVec2(screenX, screenY) -- global: akacross.scale reads it

-- Align is 0/1/2 (left/centre/right). The old config used 1/2/3; the migration
-- below shifts it. Zero-based because it indexes ALIGN_FACTOR and feeds
-- RadioButtonIntPtr, both of which want the raw value.
Badge = {
    Enable    = new.bool(true),
    AutoSave  = new.bool(false),
    Position  = new.float[2](66.0, 280.0),
    Font      = new.char[32]("Arial"),
    FontSize  = new.int(12),
    Bold      = new.bool(true),
    Italics   = new.bool(false),
    Border    = new.bool(true),
    Shadow    = new.bool(true),
    Align     = new.int(1),
    -- 0 = auto-detect, 1..#SERVERS = pinned to that server's colour table.
    -- Persisted because a server that does not match the patterns would
    -- otherwise need re-pinning on every launch.
    Server    = new.int(0),
}

-- ffi.new zero-fills a char[32] only as far as the next 8-byte boundary, so a
-- short seed string leaves stack garbage past the terminator - and cjc
-- serialises the whole array, garbage included, which is how autobind's config
-- files end up with 25 random bytes per font field. Harmless to read
-- (ffi.string stops at the NUL) but it makes badge.json differ run to run.
ffi.fill(Badge.Font, ffi.sizeof(Badge.Font))
ffi.copy(Badge.Font, "Arial")

Windows = {
    positions = {
        Settings = imgui.ImVec2(screenRes.x / 2, screenRes.y / 2),
    },
    states = {
        -- Never persisted open: a settings window that reopens itself every
        -- launch is a nuisance, and it is one command away.
        Settings = new.bool(false),
    },
}

Settings = {
    uiScale = new.float[1](1.0),
}

-- The ranges are what the menu can set; a hand-edited file is clamped back.
-- Changes are written as they settle while the player's Autosave is on
-- (Badge.AutoSave, see main); the Save button writes either way.
-- The binds: the Menu key only, which the bind set adds (unbound). The set is
-- made before the load, so it holds the shipped chords (akacross.hotkeys).
local Keybinds = {}
local bindSet = hotkeysM.set{binds = Keybinds, menu = Windows.states.Settings, log = log}

-- The release (akacross.updater): the offer-only update flow every mod shares -
-- the check, the offer, /bsettings update, the update window, the "updated from X"
-- notice. Its state is config/badge/update.json; the UI half is akacross.update_ui.
-- The in-game changelog (META-4), newest first: /bsettings version and the
-- "updated to" notice read it. Player-facing lines only.
local CHANGELOG = {
    ["0.4.7"] = {
        "Hides under open.mp's in-game server browser (F9) again with open.mp launcher 1.7, whose updated client it did not recognise.",
    },
    ["0.4.6"] = {
        "Hidden while open.mp's in-game server browser (F9) is open, so nothing draws over it; it comes back when the browser closes.",
    },
    ["0.4.5"] = {
        "Paraiso (PGRP) is gone. Unity Roleplay (URP) takes its place in /bsettings, and is recognised but has no badge colours yet. A pin to PGRP goes back to Auto.",
        "On a server it does not recognise, it now says so once in chat (that notice could never fire). The badge stacks with hud's and autobind's drawing in one order.",
        "A missing or damaged file is repaired from this version's own copy, never a newer one.",
        "The colours follow the server every akacross mod detects; a pin in /bsettings still wins.",
        "Escape closes /bsettings, and the window wears the shared title bar.",
        "/bsettings log chooses what reaches chat.",
        "A Menu key you can bind to open this window (unbound by default).",
        "Updates are offered, never installed on their own: Interface tab > Updates shows what an update would download, and /bsettings update installs it. Checking at startup is off by default.",
        "Menus and on-screen panels redraw only when something changes or you use them, which leaves more frames for the game; /perf shows what every akacross mod costs per frame.",
        "A key you have just bound no longer fires on the same press that bound it.",
        "Closing the game no longer releases graphics objects into a device that is shutting down (a crash on exit).",
        "The badge moves by dragging it while you edit the layout (Move badge, Interface tab > Edit layout or Edit all mods, or /layout); scrolling over it sets its size. With no badge to show, a sample badge marks where it goes.",
        "The badge also shows while the settings window is open, even switched off or with no badge of your own (a sample), so you can place it.",
        "/bsettings version shows this list.",
    },
}

local release = updaterM.release{
    changeLog = CHANGELOG,
    label = 'Badge', mod = MOD_ID, repo = REPO_URL, version = scriptVersion,
    scriptPath = thisScriptRef.path, command = '/bsettings', log = log,
    say = function(t) chatMessage(t) end,
    toast = function(text, kind) notification.Notification(scriptName, text, kind or 'info', 8.0) end,
    reload = function() thisScriptRef:reload() end,
}

local cfg = configM.open('badge')
    :register('badge', Badge, {schema = {
        version = 2,
        ranges = {FontSize = {4, 48}, Align = {0, 2}, Server = {0, #SERVERS}},
        migrations = {
            -- Layout 2: the second pin is Unity, not Paraiso. A pin saved as 2
            -- meant PGRP, so it goes back to auto rather than becoming URP.
            [1] = function(t) if t.Server[0] == 2 then t.Server[0] = 0 end end,
        },
    }})
    :register('settings', Settings, {schema = {version = 1, ranges = {uiScale = {0.5, 2.0}}}})
    :register('windows', Windows, {schema = {version = 1}})
    :register('keybinds', Keybinds, {clear = hotkeysM.clearSaved, schema = {version = 1}})
cfg:autosave{quiet = 2000}

--[[
    config/badge.ini -> config/badge/badge.json.

    The old file is JSON with an .ini extension, written by encodeJson.

    RUNS AFTER cfg:load(), NOT BEFORE. cjc snapshots the in-memory table at
    load time and that snapshot is what "Reset to defaults" restores. Migrating
    first would therefore bake the user's 0.3 settings in as this script's
    defaults, and Reset would hand them back their old font instead of Arial.
    So: load (which writes a defaults file and takes a clean snapshot), then
    overwrite the values, then save.

    The font name is migrated VERBATIM, including the "Aerial" the old default
    shipped with. It is not a font, GDI silently substitutes one, and that
    substitution is what the user has been looking at - "fixing" it to Arial
    here would change their badge without asking.
]]
local function migrateFromIni()
    local oldFile = getWorkingDirectory() .. '\\config\\badge.ini'
    local f = io.open(oldFile, 'r') or io.open((oldFile:gsub('\\', '/')), 'r')
    if not f then return false end
    local body = f:read('*a')
    f:close()
    if not body or #body == 0 then return false end

    local ok, old = pcall(decodeJson, body)
    if not ok or type(old) ~= 'table' then
        log.warn("could not read config/badge.ini, keeping the defaults")
        return false
    end

    -- Counted, so the report and the return value describe what actually
    -- happened. An unconditional "migrated" is a lie whenever the old file
    -- turns out to hold nothing this version recognises - and it costs the
    -- caller a config write to say it.
    local applied = 0

    if type(old.toggle) == 'table' then
        Badge.Enable[0]   = old.toggle[1] and true or false
        Badge.AutoSave[0] = old.toggle[2] and true or false
        applied = applied + 1
    end
    if type(old.pos) == 'table' and tonumber(old.pos[1]) and tonumber(old.pos[2]) then
        Badge.Position[0], Badge.Position[1] = tonumber(old.pos[1]), tonumber(old.pos[2])
        applied = applied + 1
    end
    if type(old.font) == 'string' and #old.font > 0 then
        -- Written in place: replacing the cdata would leave cjc's snapshot and
        -- the live table pointing at different objects.
        ffi.fill(Badge.Font, ffi.sizeof(Badge.Font))
        ffi.copy(Badge.Font, old.font:sub(1, 31))
        applied = applied + 1
    end
    if tonumber(old.fontsize) then
        Badge.FontSize[0] = math.max(4, math.min(48, math.floor(tonumber(old.fontsize))))
        applied = applied + 1
    end
    if type(old.fontflag) == 'table' then
        Badge.Bold[0]    = old.fontflag[1] and true or false
        Badge.Italics[0] = old.fontflag[2] and true or false
        Badge.Border[0]  = old.fontflag[3] and true or false
        Badge.Shadow[0]  = old.fontflag[4] and true or false
        applied = applied + 1
    end
    if tonumber(old.alignfont) then
        -- 1/2/3 (left/centre/right) -> 0/1/2
        Badge.Align[0] = math.max(0, math.min(2, math.floor(tonumber(old.alignfont)) - 1))
        applied = applied + 1
    end

    if applied == 0 then
        log.warn("config/badge.ini held nothing this version recognises; using the defaults")
        return false
    end

    log.info("migrated %d setting group(s) from config/badge.ini", applied)
    return true
end

-- Whether this install has ever run 0.4: if badge.json is absent, whatever is
-- in badge.ini has not been adopted yet. Checked BEFORE load(), which creates
-- the file, and acted on after - see migrateFromIni's note on the snapshot.
local badgeJson = getWorkingDirectory() .. '\\config\\badge\\badge.json'
local probe = io.open(badgeJson, 'r') or io.open((badgeJson:gsub('\\', '/')), 'r')
local firstRun = not probe
if probe then probe:close() end

release:register(cfg)   -- config/badge/update.json
cfg:load()
if firstRun and migrateFromIni() then
    cfg:save('badge')
end
-- a file in which every bind is empty gets the shipped chords back
bindSet:repair(cfg, 'keybinds')
Windows.states.Settings[0] = false

local function syncBadgeClaim() claimSet:want(BADGE_CLAIM, Badge.Enable[0]) end

syncBadgeClaim()

--[[
    A position saved at one resolution can land off-screen at another - the old
    script had no clamp at all, so a badge placed on a 2560-wide desktop simply
    vanished at 1920 with no way to get it back except editing the file. Keep a
    margin so the badge cannot hide half under an edge either.
]]
local function clampPosition()
    local margin = 4
    local x = math.max(margin, math.min(screenRes.x - margin, Badge.Position[0]))
    local y = math.max(margin, math.min(screenRes.y - margin, Badge.Position[1]))
    Badge.Position[0], Badge.Position[1] = x, y
end
clampPosition()

-- ---------------------------------------------------------------------------
-- The badge font (MoonLoader's D3D font, not ImGui's)
-- ---------------------------------------------------------------------------
local ALIGN_NAMES  = {[0] = 'Left', [1] = 'Centre', [2] = 'Right'}

local fontId
-- Set by the panel, consumed on the main thread so font swaps stay out of the
-- render callback while a frame is in flight.
local fontDirty = false

local function createBadgeFont()
    local flags = renderM.flags{
        BOLD = Badge.Bold,
        ITALICS = Badge.Italics,
        BORDER = Badge.Border,
        SHADOW = Badge.Shadow,
    }
    fontId = drawM.swapFont(fontId, cstr(Badge.Font), Badge.FontSize[0], flags)
end

--[[
    What the pass draws, decided on the main thread every frame (CO-7): the
    position (the cursor in move mode), the label and its colour. nil = nothing
    this frame. The pass only reads it, so no SA-MP call runs inside the
    overlay host's frame.
]]
local pending = nil   -- {x, y, label, color}

-- The sample badge: the first entry of the first server's table (LSPD, in its
-- colour), a real label at a real width rather than a word nobody wears.
local SAMPLE_BADGE = SERVERS[1] and SERVERS[1].list and SERVERS[1].list[1]

local function drawBadge(x, y, placeholder)
    if not fontId then pending = nil return end
    local label, rgb = resolveBadge()
    -- placing it (the settings window or the layout edit) with no badge to
    -- show: the sample, so there is something to put where it belongs
    if not label and placeholder then
        if SAMPLE_BADGE and SAMPLE_BADGE.label and tonumber(SAMPLE_BADGE.color) then
            label, rgb = SAMPLE_BADGE.label, SAMPLE_BADGE.color
        else
            label, rgb = 'BADGE', 0xFFFFFF
        end
    end
    if not label then pending = nil return end
    -- Drawn in the player colour itself, forced opaque: the server's alpha
    -- byte is not a transparency the badge should inherit.
    pending = {x = x, y = y, label = label, color = colorsM.changeAlpha(rgb, 255)}
end

local EDIT_LINE, EDIT_FILL = 0xFFF2B82E, 0x18F2B82E   -- the layout edit's amber (ARGB)
local function badgePass()
    local p = pending
    if not (p and fontId) then return end
    local factor = renderM.ALIGN_BY_INDEX0[Badge.Align[0]] or 0.5
    local w, h = drawM.measure(fontId, p.label), drawM.height(fontId)
    local x = p.x - w * factor
    badgeBox = badgeBox or {}
    badgeBox.x, badgeBox.y, badgeBox.w, badgeBox.h = x, p.y, w, h
    if p.edit then
        local pad, t = 4, 2
        drawM.box(x - pad, p.y - pad, w + pad * 2, h + pad * 2, EDIT_FILL)
        drawM.box(x - pad, p.y - pad, w + pad * 2, t, EDIT_LINE)
        drawM.box(x - pad, p.y + h + pad - t, w + pad * 2, t, EDIT_LINE)
        drawM.box(x - pad, p.y - pad, t, h + pad * 2, EDIT_LINE)
        drawM.box(x + w + pad - t, p.y - pad, t, h + pad * 2, EDIT_LINE)
    end
    drawM.text(fontId, p.label, x, p.y, p.color)
end
drawM.central('badge:text', 150)
drawM.attach(badgePass, function() return pending ~= nil and not terminating end)

local presentFailed = false
function onD3DPresent()
    if terminating or not pending then return end
    local ok, err = pcall(drawM.present)
    if not ok and not presentFailed then
        presentFailed = true   -- once: this runs every frame
        log.error("badge pass failed: %s", tostring(err))
    end
end

--[[
    Same three guards the 0.3 script used: the badge belongs to the HUD, so it
    hides with the HUD.

    `ignoreToggle` is for the move preview. Placing a badge you cannot see is
    clicking blind, and it is a reachable state - Enable is a checkbox two rows
    above the Move button.
]]
local function badgeVisible(ignoreToggle)
    if not ignoreToggle and not Badge.Enable[0] then return false end
    -- Not ours to draw when another script owns it. `ignoreToggle` is move
    -- mode, which must keep previewing so the badge can still be placed for
    -- when it comes back.
    if not ignoreToggle and not claimSet:owns(BADGE_CLAIM) then return false end
    return not isPauseMenuActive()
        and not sampIsScoreboardOpen()
        and sampGetChatDisplayMode() > 0
end

-- ---------------------------------------------------------------------------
-- Layout edit
-- ---------------------------------------------------------------------------
--[[
    The badge moves and resizes with every other on-screen element, while the
    layout is edited (akacross.window: Interface tab > Edit layout / Edit all
    mods, or /layout) and never otherwise. It is not a registry window - the
    overlay host draws its text - so it follows the edit itself: drag the text
    to move it, the wheel over it sets the font size, and the pass outlines it.
    The edit's own consumer (window attachCursor) keeps the pointer up.
]]
windowM.addEditable()
-- Written by the render callback, read by the main thread: a click that ImGui
-- has already consumed (a button in the panel) must not also grab the badge.
local uiWantsMouse = false
local editDrag = nil   -- {dx, dy}: the grab point inside the text, while dragging
local badgeBox = nil   -- the text's box as last drawn (the pass measures it)

-- ---------------------------------------------------------------------------
-- Theme and the panel's face
-- ---------------------------------------------------------------------------
-- The shared purple pair: badge has no accent of its own (akacross.style's).
local ACCENT     = {0.62, 0.36, 0.86}
local ACCENT_DIM = {0.44, 0.26, 0.62}
-- One face, for the panel only, baked at the scale factor by akacross.app
-- (SamsungSans, then trebucbd) rather than stretched.
local UI_FONT_PX = 15.0

-- akacross.app, made with the window below; the Interface tab's Apply and the
-- reset reach it through this forward declaration.
local app

-- ---------------------------------------------------------------------------
-- Settings panel
-- ---------------------------------------------------------------------------
--[[
    TABBED, and sized to the tallest tab rather than to all of them stacked.

    As one column this panel was 780px - most of a 1080p screen for a mod with
    ten settings, and the colour table pushed the Interface controls off the
    bottom on anything smaller. The tallest tab is the colour table (twelve
    rows, plus the server picker above them), so the height is set by that
    instead of by the sum: 360 against 780, and nothing scrolls at 1.0x.

    Each tab still gets its own scrolling child, so a tab that does outgrow the
    window at a large UI scale scrolls by itself and the footer stays put.

    Same shape as driving's settings window: tabs for the content, one measured
    child per tab, and the footer buttons outside every child so they cannot be
    scrolled away from.
]]
local SETTINGS_DESIGN = {w = 525, h = 360}

-- Scaled sizes are built once and rebuilt on a scale change, never per frame:
-- scaleM.v2 allocates an ImVec2, and a widget that allocates every frame is
-- garbage the collector has to walk while the game is drawing.
local sz = {}
scaleM.onRebuild(function()
    sz.swatch      = scaleM.v2(18, 18)
    sz.swatchSmall = scaleM.v2(16, 16)
    sz.moveButton  = scaleM.v2(130, 0)
    sz.labelGutter = scaleM.f(150)
    sz.colorColumn = scaleM.f(215)
end)()

-- One reusable vector for the live colour preview, for the same reason as sz.
local currentSwatch = imgui.ImVec4(0, 0, 0, 1)

-- The tab label is the heading now, so the sections that used to name
-- themselves do not repeat it. Only a sub-section inside a tab still gets one.
local function renderBadgeTab()
    styleM.toggle("Enable", "badgeEnable", Badge.Enable, 1)
    imgui_funcs.CustomTooltip("Draw the badge over the game.\nIt hides with the HUD, the scoreboard and the pause menu.")
    styleM.toggle("Autosave", "badgeAutosave", Badge.AutoSave, 2)
    imgui_funcs.CustomTooltip("Write the settings out on unload as well as when you press Save.")

    local label, rgb = resolveBadge()
    imgui.Spacing()
    if rgb then
        local c = colorsM.convertColor(rgb, true, false)
        currentSwatch.x, currentSwatch.y, currentSwatch.z = c.r, c.g, c.b
        imgui.ColorButton("##badgeCurrentColor", currentSwatch, 0, sz.swatch)
        imgui.SameLine()
        if label then
            imgui.Text(("Your colour #%06X reads as %s"):format(rgb, label))
        else
            imgui.TextDisabled(("Your colour #%06X matches no badge"):format(rgb))
        end
    else
        imgui.TextDisabled("Not connected - no player colour to read.")
    end

    imgui.Spacing()
    if imgui.Button((windowM.editing() and "Done moving" or "Move badge") .. "##badgeEdit", sz.moveButton) then
        windowM.setEditing('local', not windowM.editing())
    end
    imgui_funcs.CustomTooltip("Edit the layout: drag the badge to move it, scroll over it to resize.\nThe Interface tab can edit every mod's layout at once.")

    -- Position lives with the Move button rather than in a tab of its own: it
    -- is the same decision typed instead of clicked, and a tab holding one
    -- slider is a tab nobody opens.
    styleM.section("Position")
    styleM.labelled("Screen X / Y")
    if imgui.DragFloat2("##badgePos", Badge.Position, 1.0, 0.0,
                        math.max(screenRes.x, screenRes.y), "%.0f") then
        clampPosition()
    end
    styleM.endLabelled()
    imgui_funcs.CustomTooltip(("Pixels from the top-left, at %dx%d.\nMove badge (drag it) is usually quicker.")
        :format(screenRes.x, screenRes.y))
end

--- A font-flag checkbox. Any change re-bakes the D3D font, so they all raise
--- the same flag rather than each remembering to.
local function flagCheckbox(label, cdata, first)
    if not first then imgui.SameLine() end
    if imgui.Checkbox(label, cdata) then fontDirty = true end
end

local function renderFontTab()
    styleM.labelled("Typeface")
    if imgui.InputText("##badgeFont", Badge.Font, ffi.sizeof(Badge.Font),
                       imgui.InputTextFlags.EnterReturnsTrue) then
        fontDirty = true
    end
    styleM.endLabelled()
    imgui_funcs.CustomTooltip("Any font installed on the system, by name. Press Enter to apply.\nAn unknown name is substituted by Windows rather than refused.")

    styleM.labelled("Size")
    if imgui.SliderInt("##badgeFontSize", Badge.FontSize, 4, 48) then
        fontDirty = true
    end
    styleM.endLabelled()

    styleM.labelled("Alignment")
    -- Which side of the saved position the text grows from. Centre is the
    -- default because that is what the 0.3 script shipped.
    for value = 0, 2 do
        if value > 0 then imgui.SameLine() end
        imgui.RadioButtonIntPtr(("%s##badgeAlign%d"):format(ALIGN_NAMES[value], value),
            Badge.Align, value)
    end
    styleM.endLabelled()

    imgui.Spacing()
    imgui.Text("Style")
    imgui.SameLine(sz.labelGutter)
    -- Unrolled rather than looped over a table of {label, cdata} pairs: that
    -- table would be rebuilt every frame, and it would cache cdata references
    -- that a config reset is free to replace.
    flagCheckbox("Bold##badgeBold", Badge.Bold, true)
    flagCheckbox("Italics##badgeItalics", Badge.Italics)
    flagCheckbox("Border##badgeBorder", Badge.Border)
    flagCheckbox("Shadow##badgeShadow", Badge.Shadow)
    imgui_funcs.CustomTooltip("Border and shadow are what keep the badge readable over a bright skybox.")
end

--- One swatch + hex + badge name. The current player colour is drawn bright
--- and the rest dim, so "which of these am I" needs no reading.
local function colorRow(entry, currentRgb)
    imgui.ColorButton("##swatch" .. entry.label, entry.vec, 0, sz.swatchSmall)
    imgui.SameLine()
    if currentRgb == entry.color then
        imgui.Text(("%s  %s  <-"):format(entry.hex, entry.label))
    else
        imgui.TextDisabled(("%s  %s"):format(entry.hex, entry.label))
    end
end

local function renderColorsTab()
    -- Which table is live, first: with one list per server, "these are the
    -- colours" is only half an answer without "on this server".
    styleM.labelled("Server")
    local pinChanged = imgui.RadioButtonIntPtr("Auto##badgeServer0", Badge.Server, 0)
    for i, server in ipairs(SERVERS) do
        imgui.SameLine()
        if imgui.RadioButtonIntPtr(("%s##badgeServer%d"):format(server.short, i), Badge.Server, i) then
            pinChanged = true
        end
    end
    styleM.endLabelled()
    imgui_funcs.CustomTooltip("Auto matches the server hostname. Pin one if a server renames itself and stops matching.")
    -- Flag, not a direct call: re-detecting announces in chat, and
    -- sampAddChatMessage belongs on the script thread, not in a D3D frame.
    -- The main loop picks this up on its next iteration, so the pin still
    -- takes effect immediately rather than waiting out the poll timer.
    if pinChanged then serverDirty = true end

    if currentServer then
        imgui.Text(("%s - %d badge colours"):format(currentServer.label, #BADGE_LIST))
    elseif sampGetGamestate() == 3 then
        imgui.TextDisabled("Unrecognised server. No badge will be drawn.")
    else
        imgui.TextDisabled("Not connected. The colour table loads on connect.")
    end
    imgui.Spacing()

    -- Listed straight into the tab body, NOT into a child of its own: a
    -- fixed-height scrolling child inside the already-scrolling body gives two
    -- nested scrollbars, and the inner one swallows the wheel whenever the
    -- pointer happens to be over it.
    --
    -- Two columns because twelve single rows is what set the height of the
    -- whole window before it was tabbed. It is a reference table nobody edits,
    -- so it should read at a glance rather than run down the page.
    local _, currentRgb = resolveBadge()
    for i = 1, #BADGE_LIST, 2 do
        colorRow(BADGE_LIST[i], currentRgb)
        local second = BADGE_LIST[i + 1]
        if second then
            imgui.SameLine(sz.colorColumn)
            colorRow(second, currentRgb)
        end
    end
end

-- Built once: the opts table and its two closures are constant, and rebuilding
-- them every frame is allocation for nothing.
local INTERFACE_OPTS = {
    uiScale = Settings.uiScale,
    onApply = function() app:requestScale() end,
    factors = {{label = "Panel", value = function() return scaleM.get() end}},
    notes = {"The badge itself keeps the font size you set above and does not follow this."},
    -- the Menu key's editor row, under the scale
    extras = function() bindSet:render() end,
}

local function renderInterfaceTab()
    -- Re-pointed each frame rather than captured once: a config reset is free
    -- to hand back a different cdata object for the same field.
    INTERFACE_OPTS.uiScale = Settings.uiScale
    ifaceM.render(INTERFACE_OPTS)
    updateUiM.section(release)
end

-- Reused across frames for the same reason as sz.
local tabBody = imgui.ImVec2(0, 0)

--- Height for a tab body: measured, never guessed. GetContentRegionAvail is
--- already past the title bar and the tab bar inside a tab item, so the only
--- thing to reserve is the footer row plus the padding under it.
local function tabBodySize()
    local avail = imgui.GetContentRegionAvail()
    local st = imgui.GetStyle()
    local footer = imgui.GetFrameHeightWithSpacing() + st.ItemSpacing.y + st.WindowPadding.y
    tabBody.x = 0
    tabBody.y = math.max(avail.y - footer, scaleM.i(80))
    return tabBody
end

-- Tab id, label and body in one place: adding a tab is a row here, not another
-- copy of the Begin/child/End dance.
local TABS = {
    {id = 'badge', label = 'Badge',     draw = renderBadgeTab},
    {id = 'font',  label = 'Font',      draw = renderFontTab},
    {id = 'color', label = 'Colours',   draw = renderColorsTab},
    {id = 'iface', label = 'Interface', draw = renderInterfaceTab},
}

-- The UI half every mod shares (akacross.app): the boot and re-bake order, the
-- registry with the shared title bar, the frame and its cursor/layer wiring.
app = appM.new{
    imgui = imgui, scale = scaleM, style = styleM, window = windowM, cursor = cursorM,
    notification = notification, fontAtlas = fontAtlasM,
    name = scriptName, label = 'Badge', log = log,
    alive = function() return not terminating end,
    accent = ACCENT, accentDim = ACCENT_DIM, uiScale = Settings.uiScale,
    screenRes = screenRes,
    fonts = {faces = {{name = 'menu', size = UI_FONT_PX}}},
}
local windows = app.windows

windows:add('Badge Settings', {
    open = Windows.states.Settings,
    pos = Windows.positions.Settings,
    pivot = imgui.ImVec2(0.5, 0.5),
    size = imgui.ImVec2(SETTINGS_DESIGN.w, SETTINGS_DESIGN.h),
    flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse
        + imgui.WindowFlags.NoSavedSettings + imgui.WindowFlags.NoTitleBar,
    borderSize = new.float(1),
    dragging = new.bool(true),
    -- Bounds the drag zone to the title bar, so dragging a slider cannot drag
    -- the window instead.
    titlebarHeight = new.int(30),
    overlay = new.bool(false),
    allowCursor = new.bool(true),
    sizer = function(size)
        size.x = scaleM.i(SETTINGS_DESIGN.w)
        size.y = scaleM.i(SETTINGS_DESIGN.h)
        scaleM.clampToScreen(size, 0.92)
    end,
    draw = function()
        updateUiM.banner(release)
        if imgui.BeginTabBar("##badgeTabs") then
            for _, tab in ipairs(TABS) do
                if imgui.BeginTabItem(tab.label) then
                    -- One child per tab so a tab taller than the window
                    -- scrolls on its own, without the footer moving.
                    if imgui.BeginChild("##body_" .. tab.id, tabBodySize(), false) then
                        tab.draw()
                    end
                    imgui.EndChild()
                    imgui.EndTabItem()
                end
            end
            imgui.EndTabBar()
        end

        -- Outside every child, so it cannot be scrolled away from.
        imgui.Separator()
        if imgui.Button("Save") then
            cfg:save()
            chatMessage("Settings saved.", clr_REALGREEN)
        end
        imgui.SameLine()
        if imgui.Button("Reset to defaults") then
            cfg:reset()
            bindSet:reset()   -- cjc cannot reset binds; the set restores its own
            clampPosition()
            fontDirty = true
            -- The pending UI scale still holds the pre-reset number and would
            -- otherwise offer to Apply it straight back over the default.
            ifaceM.resync(Settings.uiScale)
            app:requestScale()
            chatMessage("Settings reset to defaults.", clr_YELLOW)
        end
        imgui.SameLine()
        if imgui.Button("Close") then Windows.states.Settings[0] = false end
    end,
})

updateUiM.attach(release, app)
app:start{
    -- read by the main thread: a click ImGui already took must not drop the badge
    afterModals = function() uiWantsMouse = imgui.GetIO().WantCaptureMouse end,
}

-- Escape closes the focused window (akacross.window arbitrates it across every
-- script) instead of opening the pause menu behind it.
function onWindowMessage(msg, wparam, lparam)
    -- An armed rebind takes the key first (Escape included: it cancels the
    -- rebind rather than closing the menu).
    if bindSet:message(msg, wparam) then return end
    windowM.escapeKey(msg, wparam, lparam)
end

-- ---------------------------------------------------------------------------
-- Main
-- ---------------------------------------------------------------------------
function main()
    if not isSampLoaded() then return end
    -- the SA-MP API is SAMPFUNCS' (and it needs CLEO for its opcodes)
    if not isSampfuncsLoaded() then log.error('SAMPFUNCS (with CLEO) is required - not starting') return end
    while not isSampAvailable() do wait(100) end
    release:start()   -- the post-update notice, then the startup check when turned on

    createBadgeFont()

    cmdM.register("bsettings", function(params)
        params = params or ""
        -- `/bsettings log [level|area]`: what badge shows in chat (akacross.log)
        local logArgs = params:match('^%s*[Ll][Oo][Gg]%f[%A]%s*(.-)%s*$')
        if logArgs then log.reply(logArgs, '/bsettings log') return end
        if release:command(params) then return end   -- /bsettings update
        Windows.states.Settings[0] = not Windows.states.Settings[0]
    end)
    log.info("ready - /bsettings, /bsettings log")
    -- a config file the schema had to reset was backed up first; say where
    for _, note in ipairs(cfg:notes()) do sampAddChatMessage('[Badge] ' .. note, 0xE8E86B) end

    while true do
        wait(0)
        bindSet:poll()
        if Badge.AutoSave[0] then cfg:poll(getGameTimer()) end

        syncBadgeClaim()

        if fontDirty then
            fontDirty = false
            createBadgeFont()
        end

        -- Ownership is cached per claim; the set re-reads it every 2 s, so a
        -- hud or Autobind loaded or unloaded mid-session hands the badge over.
        claimSet:tick()

        -- Owns BADGE_LIST: empty while disconnected, filled on connect with
        -- whichever server's table matched, emptied again on disconnect.
        rpM.tick()
        if serverDirty then
            serverDirty = false
            updateServer(true)
        else
            updateServer()
        end

        -- The layout edit: shown even while switched off (placing a badge you
        -- cannot see is clicking blind), dragged by its text, sized by the wheel.
        if windowM.editing() then
            if badgeVisible(true) then
                local x, y = getCursorPos()
                local b = badgeBox
                local pad = 4
                local over = b and x >= b.x - pad and x <= b.x + b.w + pad and y >= b.y - pad and y <= b.y + b.h + pad
                if editDrag then
                    if isKeyDown(keys.VK_LBUTTON) then
                        Badge.Position[0], Badge.Position[1] = x - editDrag.dx, y - editDrag.dy
                        clampPosition()
                    else
                        editDrag = nil
                    end
                elseif over and isKeyJustPressed(keys.VK_LBUTTON) and not uiWantsMouse then
                    editDrag = {dx = x - Badge.Position[0], dy = y - Badge.Position[1]}
                end
                if over and not uiWantsMouse then
                    local wheel = getMousewheelDelta()
                    if wheel ~= 0 then
                        Badge.FontSize[0] = math.max(4, math.min(48, Badge.FontSize[0] + (wheel > 0 and 1 or -1)))
                        fontDirty = true
                    end
                end
                drawBadge(Badge.Position[0], Badge.Position[1], true)
                if pending then pending.edit = true end
            else
                pending = nil
            end
        else
            editDrag = nil
        end
        if windowM.editing() then
            -- drawn above
        elseif Windows.states.Settings[0] and badgeVisible(true) then
            -- the settings window open: shown even while switched off, with
            -- the sample when there is no badge, so it can be placed
            drawBadge(Badge.Position[0], Badge.Position[1], true)
        elseif badgeVisible() then
            drawBadge(Badge.Position[0], Badge.Position[1])
        else
            pending = nil
        end
    end
end

-- ---------------------------------------------------------------------------
-- Teardown
-- ---------------------------------------------------------------------------
-- Another script came up (hud, autobind): re-read the claims now.
function onScriptLoad() claimSet:loaded() end

function onScriptTerminate(scr, quitGame)
    if scr ~= thisScriptRef then return end
    -- Close the exit gate first: everything below can yield or fault, and
    -- the renderer must not still be drawing while it does.
    terminating = true
    pcall(cmdM.release, quitGame)   -- our chat commands; none while the game quits
    -- what is pending, while Autosave is on; file I/O, safe on quit too
    if Badge.AutoSave[0] then pcall(function() cfg:flush() end) end
    pcall(drawM.detach)
    if fontId then pcall(drawM.releaseFont, fontId) end
    pcall(cursorM.shutdown)
    -- Drop our registry entry rather than leaving a dead claimant for the next
    -- script to resolve against.
    claimSet:shutdown()
end
