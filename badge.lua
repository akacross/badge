-- SPDX-License-Identifier: GPL-3.0-or-later
script_name("badge")
script_description("Faction badge overlay driven by your SA-MP player colour.")
script_version("0.4.14")
script_authors("akacross")
script_url("https://github.com/akacross/badge")

-- Profiler first (akacross.perf): it has to see every wait() and event handler
-- this script registers. Inert until /perf turns it on for every mod at once.
do local ok, perf = pcall(require, 'akacross.perf'); if ok then perf.setup{env = getfenv(1)} end end

--[[
    badge - draws your faction badge over the game, picked by your player
    colour (akacross.badges, one table per server).

    The badge is MoonLoader's D3D font (a chosen Windows font and size with
    border and shadow flags), drawn through akacross.draw as the overlay
    host's `badge:text` stream (CO-7, priority 150: above hud:main, below
    autobind's elements); mimgui draws only the settings window.

    hud, this mod and autobind's FactionBadge all draw this badge, and claim
    `badge.render` (akacross.claims): hud (10) > badge (0) > autobind (-10).
    autobind's negative priority is load-bearing: a tie breaks on script name,
    and "autobind" would win on the letter A.
]]

local thisScriptRef = thisScript()
local scriptName    = thisScriptRef.name
local scriptVersion = thisScriptRef.version
local shortName     = "badge"
local MOD_ID        = 'badge'
local REPO_URL      = 'https://updates.akacross.com/akacross/badge'
local RELEASE_REF   = 'v' .. scriptVersion

-- Exit gate: set in onScriptTerminate so the draw callback stops before the D3D
-- teardown (docs/CRASH_ANALYSIS.md step 0).
local terminating = false

-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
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
    {name = 'akacross.ui',         var = 'uiM'},        -- the font picker
    {name = 'akacross.notifications', var = 'notification'},
    {name = 'akacross.font_atlas', var = 'fontAtlasM'},
    {name = 'akacross.app',        var = 'appM'},
    {name = 'akacross.updater',       var = 'updaterM'},   -- the release flow (UI-free)
    {name = 'akacross.update_ui',     var = 'updateUiM'},   -- its banner, section and window
    {name = 'akacross.hotkeys',    var = 'hotkeysM'},   -- the bind set (editor: akacross.keybinds)
    {name = 'akacross.rp',         var = 'rpM'},        -- which server: the profile it detected
    -- The colour -> badge map, per server.
    {name = 'akacross.badges',     var = 'badgesM'},
    {name = 'badge.servers',     var = 'serversM'},   -- which server's table, what a colour means
    -- Cross-script ownership. Optional: without it this mod draws.
    {name = 'akacross.claims',     var = 'claimsM'},
}

-- ---------------------------------------------------------------------------
-- Bootstrap (BOOT-2/3): the same bytes in every mod - only the identity locals
-- (MOD_ID, REPO_URL, RELEASE_REF) and DEPENDENCIES above it differ. All it can
-- leave to the shared runtime is deps.boot (sync this release's manifest,
-- repair, load); what stays here fetches lib/akacross/deps.lua itself when it
-- is missing or too old to boot. Natives only: it repairs what it would import.
-- lib/akacross/test/entry_check.lua fails any entry whose copy has drifted.
-- ---------------------------------------------------------------------------
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then return false end
    local wd = getWorkingDirectory()
    local path = wd .. '\\lib\\akacross\\deps.lua'
    local f = io.open(path, 'rb')
    local text = f and f:read('*a') or ''
    if f then f:close() end
    if text:find('function deps.boot', 1, true) then return false end

    -- this release's manifest, for THIS version only: it names deps.lua's URL
    -- (the shared runtime's tag the release was built with)
    local function manifestAt(file)
        local h = io.open(file, 'rb')
        local chunk = h and loadstring(h:read('*a') or '')
        if h then h:close() end
        if not chunk then return nil end
        local ok, m = pcall(setfenv(chunk, {}))
        return ok and type(m) == 'table' and m.version == scriptVersion and type(m.files) == 'table' and m or nil
    end
    -- download, prove it, install, reload
    local function fetch(url, target, proven)
        local staging = target .. '.new'
        createDirectory(target:match('^(.*)\\'))
        os.remove(staging)
        downloadUrlToFile(url, staging, function(_, status)
            if status ~= 6 then return end
            lua_thread.create(function()
                wait(750)   -- status 6 fires before the handle closes
                if not proven(staging) then os.remove(staging) return end
                os.remove(target)
                if not os.rename(staging, target) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(target, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end)
    end

    local say = '[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing')
    local manifestPath = wd .. '\\lib\\' .. MOD_ID .. '\\manifest.lua'
    local m = manifestAt(manifestPath)
    if not m then
        print(say .. " - fetching this release's manifest to find it")
        fetch(REPO_URL .. '/-/raw/' .. RELEASE_REF .. '/lib/' .. MOD_ID .. '/manifest.lua', manifestPath, manifestAt)
        return true
    end
    local spec = m.files['akacross/deps.lua']
    local url = type(spec) == 'table' and type(spec.url) == 'string' and spec.url:find('^https://') and spec.url
    if not url then return false end
    if #text > 0 then
        -- an old copy is replaced at most once per version: a tag still
        -- serving it must not be refetched every launch
        local marker = wd .. '\\config\\' .. MOD_ID .. '\\.depsboot'
        local mf = io.open(marker, 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(wd .. '\\config\\' .. MOD_ID)
        mf = io.open(marker, 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end
    print(say .. ' - fetching it, then repairing the rest')
    fetch(url, path, function(file) return loadfile(file) ~= nil end)
    return true
end
-- 64-bit (ReSAMP's MoonLoader): the releases it would fetch are 32-bit, and deps.lua is
-- installed in lib64. bootstrapDeps itself stays the shared copy (entry_check).
if not (jit and jit.arch == 'x64') and bootstrapDeps() then
    function main() wait(-1) end
    return
end

-- deps.boot: sync against this release's manifest (fetched once when absent),
-- repair what is missing, then load DEPENDENCIES in order. `repairing` means a
-- download is under way and the script reloads when it lands, so this
-- instance parks; a failed load has printed what is missing and installed a
-- main() that repeats it in chat - a module cannot end the chunk that called it.
local okDeps, deps = pcall(require, 'akacross.deps')
if not (okDeps and type(deps) == 'table' and deps.boot) then
    print('[' .. shortName:upper() .. '] cannot start - lib/akacross/deps.lua is unavailable')
    return
end
local modules, depReport, repairing = deps.boot{
    mod = MOD_ID, repo = REPO_URL, ref = RELEASE_REF, version = scriptVersion,
    label = shortName:upper(), script = thisScriptRef, dependencies = DEPENDENCIES,
}
if repairing then
    function main() wait(-1) end
    return
end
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
local uiM        = modules.uiM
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

-- The badge claim: this mod claims at the default priority while enabled, hud
-- at 10 while its row is enabled; the higher active one draws, and disabling or
-- unloading the winner hands the badge back.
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
-- Keyed on 0xRRGGBB without alpha (sampGetPlayerColor's alpha is the server's):
-- colorsM.stripAlpha makes the key.


-- One table per server, and none until the server is known: servers disagree on
-- what a colour means, and a wrong badge looks confident. Which server comes
-- from akacross.rp (rpM.tick() in main); a server outside rp's match is what
-- the manual pin in /bsettings is for.
rpM.setup{script = scriptName, claims = false, log = log.scope('rp').line}

-- The tables, the pick and the colour map are badge.servers' (host-tested).
local SERVERS = serversM.SERVERS

local EMPTY_LIST = {}

-- Reassigned by applyServer, never rebuilt in place: every reader closes over
-- these locals, so pointing them at another table switches everywhere at once.
local BADGE_LIST = EMPTY_LIST
local BADGE_BY_COLOR = {}
local currentServer = nil

--- Swap in a server's table (or nil). Each entry's swatch and hex string are
--- cached on the entry once (no ImVec4 per badge per reconnect).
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

--- The server we are on, or nil. Gamestate first: rp.serverName() keeps the last
--- session's name after a disconnect.
local function detectServer()
    return serversM.pick{
        connected = sampGetGamestate() == 3,
        pin = Badge.Server[0],
        detected = rpM.detected(),
        profileId = rpM.profileId(),
    }
end

--- Poll for a change of server (or of the pin) once a second and swap the table.
local SERVER_POLL = 1.0
local lastServerPoll = 0
local announcedUnknown = false

-- Raised by the panel when the pin changes; consumed by the main loop (SA-MP
-- calls belong there).
local serverDirty = false

local function updateServer(force)
    local now = os.clock()
    if not force and (now - lastServerPoll) < SERVER_POLL then return end
    lastServerPoll = now

    local server = detectServer()
    if server ~= currentServer then
        applyServer(server)
        if server and #BADGE_LIST == 0 then
            -- recognised, but nothing captured for it yet
            chatMessage(("%s detected - no badge colours for it yet."):format(server.label), clr_YELLOW)
        elseif server then
            chatMessage(("%s detected - %d badge colours loaded.")
                :format(server.label, #BADGE_LIST), clr_REALGREEN)
        end
    end

    -- Connected but unrecognised: said once (no badge, ever, otherwise looks
    -- like a broken script). Decided every poll, not only on a change.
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

--- The badge for the local player, or nil when the colour matches nothing. The
--- second return is the plain 0xRRGGBB, which the panel shows unmatched too.
local function resolveBadge()
    -- Guarded: the panel draws at any gamestate, and sampGetPlayerColor without
    -- a pool faults.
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

-- Align is 0/1/2 (left/centre/right): it indexes ALIGN_FACTOR and feeds
-- RadioButtonIntPtr.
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
    -- 0 = auto-detect, 1..#SERVERS = pinned to that server's table; persisted.
    Server    = new.int(0),
}

-- Zero the whole buffer: ffi.new leaves bytes past the seed string, which cjc
-- serialises (badge.json would differ run to run).
ffi.fill(Badge.Font, ffi.sizeof(Badge.Font))
ffi.copy(Badge.Font, "Arial")

Windows = {
    positions = {
        Settings = imgui.ImVec2(screenRes.x / 2, screenRes.y / 2),
    },
    states = {
        -- Never restored open.
        Settings = new.bool(false),
    },
}

Settings = {
    uiScale = new.float[1](1.0),
}

-- The ranges are what the menu can set; a hand-edited file is clamped back.
-- Changes autosave while Badge.AutoSave is on; Save writes either way.
-- The binds: the Menu key only, which the bind set adds (unbound), made before
-- the load (akacross.hotkeys).
local Keybinds = {}
local bindSet = hotkeysM.set{binds = Keybinds, menu = Windows.states.Settings, log = log}

-- The release (akacross.updater): config/badge/update.json; the UI half is
-- akacross.update_ui.

local release = updaterM.release{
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
            -- Layout 2: the second pin is Unity, not PGRP; a pin of 2 goes back to
            -- auto.
            [1] = function(t) if t.Server[0] == 2 then t.Server[0] = 0 end end,
        },
    }})
    :register('settings', Settings, {schema = {version = 1, ranges = {uiScale = {0.5, 2.0}}}})
    :register('windows', Windows, {schema = {version = 1}})
    :register('keybinds', Keybinds, {clear = hotkeysM.clearSaved, schema = {version = 1}})
cfg:autosave{quiet = 2000}

--[[
    config/badge.ini (JSON, despite the name) -> config/badge/badge.json,
    after cfg:load(): cjc snapshots the table for reset at load, and migrated
    values applied first would become the defaults. The font name is kept
    verbatim, including the old default "Aerial" (GDI substitutes it, and
    that is the badge the player has been seeing).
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

    -- Counted: "migrated" only when something was.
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
        -- In place: a new cdata would split cjc's snapshot from the live table.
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

-- Never run 0.4 here if badge.json is absent: checked before load() (which
-- creates it), acted on after.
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

-- A position saved at another resolution can be off-screen: clamped, with a
-- margin so the badge cannot hide half under an edge.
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
-- Set by the panel, consumed on the main thread (font swaps stay out of the
-- render callback).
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

-- What the pass draws, decided on the main thread every frame (CO-7): position
-- (the cursor in move mode), label and colour; nil = nothing. No SA-MP call
-- runs inside the overlay host's frame.
local pending = nil   -- {x, y, label, color}

-- The sample badge: the first server's first entry, a real label at a real width.
local SAMPLE_BADGE = SERVERS[1] and SERVERS[1].list and SERVERS[1].list[1]

local function drawBadge(x, y, placeholder)
    if not fontId then pending = nil return end
    local label, rgb = resolveBadge()
    -- Placing (settings window or layout edit) with no badge: the sample.
    if not label and placeholder then
        if SAMPLE_BADGE and SAMPLE_BADGE.label and tonumber(SAMPLE_BADGE.color) then
            label, rgb = SAMPLE_BADGE.label, SAMPLE_BADGE.color
        else
            label, rgb = 'BADGE', 0xFFFFFF
        end
    end
    if not label then pending = nil return end
    -- The player colour, forced opaque (the server's alpha is not a
    -- transparency to inherit). One table, rewritten when the picture changes:
    -- a new one every frame was the main loop's allocation with the badge on.
    local color = colorsM.changeAlpha(rgb, 255)
    local p = pending
    if p and p.x == x and p.y == y and p.label == label and p.color == color then
        p.edit = nil
        return
    end
    if not p then p = {}; pending = p end
    p.x, p.y, p.label, p.color, p.edit = x, y, label, color, nil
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
-- The label sits still. Recording it on every game frame built an ImGui frame
-- at the frame rate (the last /perf: 899/s, and the text was kept). While the
-- layout is edited the position and the size follow the pointer, so that is
-- every frame; otherwise 15 Hz is enough for a colour change to show.
local function badgeHz()
    if windowM.editing() then return nil end
    return 15
end
drawM.attach(badgePass, function() return pending ~= nil and not terminating end, {refresh = badgeHz})

local presentFailed = false
function onD3DPresent()
    if terminating or not pending then return end
    local ok, err = pcall(drawM.present)
    if not ok and not presentFailed then
        presentFailed = true   -- once: this runs every frame
        log.error("badge pass failed: %s", tostring(err))
    end
end

-- The badge hides with the HUD. `ignoreToggle` is the move preview: Enable may be
-- off while it is placed.
local function badgeVisible(ignoreToggle)
    if not ignoreToggle and not Badge.Enable[0] then return false end
    -- Not drawn when another script owns it - except while placing.
    if not ignoreToggle and not claimSet:owns(BADGE_CLAIM) then return false end
    return not isPauseMenuActive()
        and not sampIsScoreboardOpen()
        and sampGetChatDisplayMode() > 0
end

-- ---------------------------------------------------------------------------
-- Layout edit
-- ---------------------------------------------------------------------------
-- The badge moves and resizes only while the layout is edited. The overlay host
-- draws its text, so it follows the edit itself: drag the text, the wheel sets
-- the font size, the pass outlines it; the edit's consumer keeps the pointer up.
windowM.addEditable()
-- Written by the render callback, read by the main thread: a click ImGui consumed
-- must not also grab the badge.
local uiWantsMouse = false
local editDrag = nil   -- {dx, dy}: the grab point inside the text, while dragging
local badgeBox = nil   -- the text's box as last drawn (the pass measures it)

-- ---------------------------------------------------------------------------
-- Theme and the panel's face
-- ---------------------------------------------------------------------------
-- The shared purple pair: badge has no accent of its own (akacross.style's).
local ACCENT     = {0.62, 0.36, 0.86}
local ACCENT_DIM = {0.44, 0.26, 0.62}
-- One face for the panel, baked at the scale factor by akacross.app (SamsungSans,
-- then trebucbd).
local UI_FONT_PX = 15.0

-- akacross.app, made with the window below (forward-declared for the Interface
-- tab's Apply and the reset).
local app

-- ---------------------------------------------------------------------------
-- Settings panel
-- ---------------------------------------------------------------------------
-- Tabbed, sized to the tallest tab (the colour table): nothing scrolls at 1.0x.
-- Each tab has its own scrolling child; the footer is outside every child.
local SETTINGS_DESIGN = {w = 525, h = 360}

-- Scaled sizes built once and rebuilt on a scale change (scaleM.v2 allocates).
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

-- The tab label is the heading; only sub-sections name themselves.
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

    -- Position lives with the Move button (the same decision, typed).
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

--- A font-flag checkbox; any change re-bakes the D3D font (one flag).
local function flagCheckbox(label, cdata, first)
    if not first then imgui.SameLine() end
    if imgui.Checkbox(label, cdata) then fontDirty = true end
end

local function renderFontTab()
    styleM.labelled("Typeface")
    local picked = uiM.fontCombo("##badgeFont", cstr(Badge.Font))
    styleM.endLabelled()
    imgui_funcs.CustomTooltip("The installed fonts; type to filter.\nEnter uses the typed name even if it is not listed.")
    if picked then
        -- In place: cjc holds this cdata.
        ffi.fill(Badge.Font, ffi.sizeof(Badge.Font))
        ffi.copy(Badge.Font, picked:sub(1, ffi.sizeof(Badge.Font) - 1))
        fontDirty = true
    end

    styleM.labelled("Size")
    if imgui.SliderInt("##badgeFontSize", Badge.FontSize, 4, 48) then
        fontDirty = true
    end
    styleM.endLabelled()

    styleM.labelled("Alignment")
    -- Which side of the position the text grows from (centre by default).
    for value = 0, 2 do
        if value > 0 then imgui.SameLine() end
        imgui.RadioButton(("%s##badgeAlign%d"):format(ALIGN_NAMES[value], value),
            Badge.Align, value)
    end
    styleM.endLabelled()

    imgui.Spacing()
    imgui.Text("Style")
    imgui.SameLine(sz.labelGutter)
    -- Unrolled: a table of {label, cdata} would be rebuilt per frame and would
    -- hold cdata a reset may replace.
    flagCheckbox("Bold##badgeBold", Badge.Bold, true)
    flagCheckbox("Italics##badgeItalics", Badge.Italics)
    flagCheckbox("Border##badgeBorder", Badge.Border)
    flagCheckbox("Shadow##badgeShadow", Badge.Shadow)
    imgui_funcs.CustomTooltip("Border and shadow are what keep the badge readable over a bright skybox.")
end

--- One swatch + hex + badge name; the current player colour bright, the rest dim.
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
    -- Which table is live, first.
    styleM.labelled("Server")
    local pinChanged = imgui.RadioButton("Auto##badgeServer0", Badge.Server, 0)
    for i, server in ipairs(SERVERS) do
        imgui.SameLine()
        if imgui.RadioButton(("%s##badgeServer%d"):format(server.short, i), Badge.Server, i) then
            pinChanged = true
        end
    end
    styleM.endLabelled()
    imgui_funcs.CustomTooltip("Auto matches the server hostname. Pin one if a server renames itself and stops matching.")
    -- A flag, not a call: re-detecting announces in chat, which belongs on the
    -- script thread; the main loop picks it up at once.
    if pinChanged then serverDirty = true end

    if currentServer then
        imgui.Text(("%s - %d badge colours"):format(currentServer.label, #BADGE_LIST))
    elseif sampGetGamestate() == 3 then
        imgui.TextDisabled("Unrecognised server. No badge will be drawn.")
    else
        imgui.TextDisabled("Not connected. The colour table loads on connect.")
    end
    imgui.Spacing()

    -- Straight into the tab body (a scrolling child here would nest scrollbars),
    -- in two columns.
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

-- Built once.
local INTERFACE_OPTS = {
    uiScale = Settings.uiScale,
    onApply = function() app:requestScale() end,
    factors = {{label = "Panel", value = function() return scaleM.get() end}},
    notes = {"The badge itself keeps the font size you set above and does not follow this."},
    -- the Menu key's editor row, under the scale
    extras = function() bindSet:render() end,
}

local function renderInterfaceTab()
    -- Re-pointed each frame: a config reset can swap the cdata.
    INTERFACE_OPTS.uiScale = Settings.uiScale
    ifaceM.render(INTERFACE_OPTS)
end

-- Reused across frames for the same reason as sz.
local tabBody = imgui.ImVec2(0, 0)

--- Height for a tab body: measured (inside a tab item GetContentRegionAvail is
--- past the title and tab bars; reserve the footer and the padding).
local function tabBodySize()
    local avail = imgui.GetContentRegionAvail()
    local st = imgui.GetStyle()
    local footer = imgui.GetFrameHeightWithSpacing() + st.ItemSpacing.y + st.WindowPadding.y
    tabBody.x = 0
    tabBody.y = math.max(avail.y - footer, scaleM.i(80))
    return tabBody
end

-- Tab id, label and body in one place.
local TABS = {
    {id = 'badge', label = 'Badge',     draw = renderBadgeTab},
    {id = 'font',  label = 'Font',      draw = renderFontTab},
    {id = 'color', label = 'Colours',   draw = renderColorsTab},
    {id = 'iface', label = 'Interface', draw = renderInterfaceTab},
    {id = 'upd',   label = 'Updates',   draw = function() updateUiM.tab(release) end},
}

-- The shared UI half (akacross.app).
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

-- Save / Reset to defaults / Close (akacross.style).
local settingsFooter = styleM.footer{
    save = function()
        cfg:save()
        chatMessage("Settings saved.", clr_REALGREEN)
    end,
    reset = function()
        cfg:reset()
        bindSet:reset()   -- cjc cannot reset binds; the set restores its own
        clampPosition()
        fontDirty = true
        -- Or the pending UI scale would offer the pre-reset value back.
        ifaceM.resync(Settings.uiScale)
        app:requestScale()
        chatMessage("Settings reset to defaults.", clr_YELLOW)
    end,
    close = function() Windows.states.Settings[0] = false end,
}

windows:add('Badge Settings', {
    open = Windows.states.Settings,
    pos = Windows.positions.Settings,
    pivot = imgui.ImVec2(0.5, 0.5),
    size = imgui.ImVec2(SETTINGS_DESIGN.w, SETTINGS_DESIGN.h),
    flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse
        + imgui.WindowFlags.NoSavedSettings + imgui.WindowFlags.NoTitleBar,
    borderSize = new.float(1),
    dragging = new.bool(true),
    -- The drag zone is the title bar (dragging a slider must not move the window).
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
                    -- One child per tab: a tall tab scrolls alone, the footer
                    -- stays.
                    if imgui.BeginChild("##body_" .. tab.id, tabBodySize()) then
                        tab.draw()
                    end
                    imgui.EndChild()
                    imgui.EndTabItem()
                end
            end
            imgui.EndTabBar()
        end

        settingsFooter()
    end,
})

updateUiM.attach(release, app)
app:start{
    -- read by the main thread: a click ImGui already took must not drop the badge
    afterModals = function() uiWantsMouse = imgui.GetIO().WantCaptureMouse end,
}

-- Escape closes the focused window (akacross.window arbitrates across scripts).
function onWindowMessage(msg, wparam, lparam)
    -- An armed rebind takes the key first (Escape cancels it).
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

    -- Config, the claim and server detection count in seconds: 20 times a second.
    local SLOW_EVERY, slowAt = 0.05, -math.huge
    while true do
        wait(0)
        bindSet:poll()

        if fontDirty then
            fontDirty = false
            createBadgeFont()
        end

        local now = os.clock()
        if now - slowAt >= SLOW_EVERY then
            slowAt = now
            if Badge.AutoSave[0] then cfg:poll(getGameTimer()) end
            syncBadgeClaim()
            -- The claims are re-read every 2 s, so hud or autobind loading or
            -- unloading hands the badge over.
            claimSet:tick()
            -- BADGE_LIST follows the server: empty while disconnected.
            rpM.tick()
        end
        if serverDirty then
            serverDirty = false
            updateServer(true)
        else
            updateServer()
        end

        -- The layout edit: shown even while off, dragged by its text, sized by
        -- the wheel.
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
            -- The settings window open: shown even while off, with the sample
            -- when there is no badge.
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
    -- Close the exit gate first.
    terminating = true
    pcall(cmdM.release, quitGame)   -- our chat commands; none while the game quits
    -- what is pending, while Autosave is on; file I/O, safe on quit too
    if Badge.AutoSave[0] then pcall(function() cfg:flush() end) end
    pcall(drawM.detach)
    if fontId then pcall(drawM.releaseFont, fontId) end
    pcall(cursorM.shutdown)
    -- Drop our registry entry.
    claimSet:shutdown()
end
