script_name("badge")
script_description("Faction badge overlay driven by your SA-MP player colour.")
script_version("0.4.2")
script_authors("akacross")
script_url("https://akacross.net/")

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

    The badge itself is still drawn with renderFontDrawText, not with ImGui.
    The point of this script is a chosen Windows font at a chosen size with
    border and shadow flags; ImGui has one baked face per atlas entry and no
    outline, so drawing the badge through it would cost the feature to gain
    nothing. mimgui owns the settings window; MoonLoader's D3D font owns the
    badge.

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
local shortName     = "badge"

-- Exit gate. Set true in onScriptTerminate so the OnFrame draw callback stops
-- before the D3D teardown. docs/CRASH_ANALYSIS.md step 0 (the #7/#8/#9 family):
-- the fault fires on a plain /q quit, drawing into a device that is being
-- released, so a renderer that keeps running through teardown is the exposure.
-- carbCrosshair.lua:824 is the reference implementation.
local terminating = false

-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
-- Twelve, seven of them shared modules that a fresh install may not have yet.
-- That is well past where deps earns its place (docs/SHARED_RUNTIME.md, section
-- 6 step 2: "about three dependencies up"). The bare-require version of this
-- script fails on a fresh install with a stack trace naming whichever module
-- happened to be required first, which says nothing about what to install.
local DEPENDENCIES = {
    {name = 'ffi',                 var = 'ffi'},
    {name = 'mimgui',              var = 'imgui'},
    {name = 'vkeys',               var = 'keys'},
    {name = 'moonloader',          var = 'moonloader'},
    {name = 'akacross.colors',     var = 'colorsM'},   -- also installs the clr_* globals
    {name = 'akacross.config',     var = 'configM'},
    {name = 'akacross.scale',      var = 'scaleM'},
    {name = 'akacross.style',      var = 'styleM'},
    {name = 'akacross.window',     var = 'windowM'},
    {name = 'akacross.cursor',     var = 'cursorM'},
    {name = 'akacross.interface',  var = 'ifaceM'},
    {name = 'akacross.imgui_funcs',var = 'imgui_funcs'},
    --[[
        The colour -> badge map. This script carried both server tables; hud
        carried nine signed ints of the Horizon one and autobind a third copy.
        akacross.badges is the single copy - see its header for why they could
        not be checked against each other by reading them.
    ]]
    {name = 'akacross.badges',     var = 'badgesM'},
    --[[
        Cross-script ownership. OPTIONAL: without it this mod draws, which is
        the right answer for the only script running - claims resolves
        everything to owned when it cannot coordinate.
    ]]
    {name = 'akacross.claims',     var = 'claimsM', required = false},
}

-- akacross.deps is OPTIONAL: deleting lib/akacross/deps.lua must never stop a
-- script loading. Same fallback shape as driving/autofps.
local modules, depReport
local okDeps, deps = pcall(require, 'akacross.deps')
if okDeps and type(deps) == 'table' and deps.load then
    modules, depReport = deps.load(DEPENDENCIES, {label = shortName:upper()})
else
    modules, depReport = {}, {ok = true, missing = {}}
    for _, dep in ipairs(DEPENDENCIES) do
        local ok, result = pcall(require, dep.name)
        if ok and result then
            modules[dep.var] = result
        elseif dep.required ~= false then
            depReport.ok = false
            depReport.missing[#depReport.missing + 1] = dep.name
        end
    end
    if not depReport.ok then
        print(("[%s] cannot start - missing required module(s): %s")
            :format(shortName:upper(), table.concat(depReport.missing, ", ")))
    end
end
if not depReport.ok then return end

local ffi        = modules.ffi
local imgui      = modules.imgui
local keys       = modules.keys
local flag       = modules.moonloader.font_flag
local colorsM    = modules.colorsM
local configM    = modules.configM
local scaleM     = modules.scaleM
local styleM     = modules.styleM
local windowM    = modules.windowM
local cursorM    = modules.cursorM
local ifaceM     = modules.ifaceM
local imgui_funcs = modules.imgui_funcs
local badgesM    = modules.badgesM
local claimsM    = modules.claimsM

local new = imgui.new

--[[
    THE BADGE CLAIM.

    hud and autobind draw this same badge from the same player colour, and
    before this nobody asked - loading two of them drew two badges. They
    arbitrate through akacross.claims now.

    This mod claims at the DEFAULT priority and hud claims at 10, so where both
    are loaded hud draws and this one stands down. That is the order asked for;
    it is a number in one line here and one there to reverse. Nothing is
    superseded and nothing is disabled: the window, the fonts and the settings
    all stay, and unloading hud hands the badge straight back.
]]
local BADGE_CLAIM = 'badge.render'

if claimsM and claimsM.setup then
    claimsM.setup{script = scriptName}
    claimsM.claim(BADGE_CLAIM)
end

--- Do we own the badge? True when claims is absent - a mod that cannot
--- coordinate must still work alone.
local function ownsBadge()
    if not claimsM then return true end
    return claimsM.owns(BADGE_CLAIM)
end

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
    Horizon list is exactly autobind's set. The colours only PGRP has stay
    literals here, because autobind has no name for them.
]]

--[[
    The lists moved to akacross.badges (0.1.0). They were written out here as
    `pgrp_color_list` and `hzrp_color_list`, and hud and autobind each carried
    their own copy of the same fact - which had already drifted: hud's was
    Horizon-only and missing PB, MW and Prisoner.

    The PGRP-only colours (NOOSE 0x930A16, GOV, LSFMD, SANEWS, TOW, DD) live
    there as literals for the same reason they were literals here: autobind has
    no clr_* name for them.
]]

--[[
    ONE TABLE PER SERVER, and none of them until we know which server we are on.

    The two lists disagree about what a colour means. 0x2B60DE is LSPD on PGRP
    and nothing at all on Horizon; Horizon's LSFMD is 0xFF8282 where PGRP's is
    0xFF778E. So a wrong guess does not fail visibly - it draws a confident,
    wrong badge - which makes "no badge until identified" the only safe default.
    BADGE_LIST therefore starts empty and stays empty while disconnected.

    `patterns` are matched, lowercased, against the server's hostname and its
    address. `addresses` is the exact-match list and is the reliable one; it is
    empty because this repo has never recorded either server's IP. Add them and
    detection stops depending on a hostname the server operator can rename.
]]
local SERVERS = {
    {id = 'hzrp', short = 'HZRP', label = 'Horizon Roleplay',
     rpId = 'hrp', list = badgesM.lists.hrp,
     patterns = {'horizon', 'hzgaming', 'hzrp'},
     addresses = {}},
    -- "Paraiso Gaming Roleplay | [pgaming.net]" is what it calls itself; PGRP
    -- is only ever the abbreviation, so matching on it alone found nothing.
    {id = 'pgrp', short = 'PGRP', label = 'Paraiso Gaming Roleplay',
     rpId = 'prp', list = badgesM.lists.prp,
     patterns = {'paraiso', 'pgaming', 'pgrp'},
     addresses = {}},
}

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
    BADGE_BY_COLOR = {}
    for _, entry in ipairs(BADGE_LIST) do
        BADGE_BY_COLOR[entry.color] = entry.label
        if not entry.vec then
            local c = colorsM.convertColor(entry.color, true, false)
            entry.vec = imgui.ImVec4(c.r, c.g, c.b, 1.0)
            entry.hex = ("#%06X"):format(entry.color)
        end
    end
end

--- The server we are on, or nil. Gamestate first: sampGetCurrentServerName
--- keeps returning the last session's name after a disconnect, so asking it
--- without the gate would leave the badge live on a server we have left.
local function detectServer()
    if sampGetGamestate() ~= 3 then return nil end

    -- A manual pin wins outright - it is the escape hatch for a server that
    -- renames itself out of the patterns below.
    local pinned = SERVERS[Badge.Server[0]]
    if pinned then return pinned end

    local okName, name = pcall(sampGetCurrentServerName)
    local okAddr, ip, port = pcall(sampGetCurrentServerAddress)
    ip = okAddr and ip or ''
    local address = okAddr and ("%s:%d"):format(ip, port or 0) or ''
    local haystack = (((okName and name) or '') .. ' ' .. address):lower()

    for _, server in ipairs(SERVERS) do
        for _, addr in ipairs(server.addresses) do
            if ip == addr or address == addr then return server end
        end
        for _, pattern in ipairs(server.patterns) do
            if haystack:find(pattern, 1, true) then return server end
        end
    end
    return nil
end

--- Poll for a change of server (or of the manual pin) and swap the table.
--- Cheap enough to call on a timer rather than hooking connect/disconnect:
--- two SA-MP queries and a substring search, once a second.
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
    if server == currentServer then return end

    applyServer(server)
    if server then
        announcedUnknown = false
        chatMessage(("%s detected - %d badge colours loaded.")
            :format(server.label, #BADGE_LIST), clr_REALGREEN)
    elseif sampGetGamestate() == 3 then
        -- Connected but unrecognised: say so once, because the symptom (no
        -- badge, ever) is otherwise indistinguishable from a broken script.
        if not announcedUnknown then
            announcedUnknown = true
            local okName, name = pcall(sampGetCurrentServerName)
            chatMessage(("unrecognised server%s - no badge colours. Pin one in /bsettings.")
                :format(okName and name and #name > 0 and (" '" .. name .. "'") or ""), clr_YELLOW)
        end
    else
        announcedUnknown = false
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
		print(("Player colour changed to #%06X"):format(rgb))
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

local cfg = configM.open('badge')
    :register('badge', Badge)
    :register('settings', Settings)
    :register('windows', Windows)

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
        print(("[%s] could not read config/badge.ini, keeping the defaults"):format(shortName:upper()))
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
        print(("[%s] config/badge.ini held nothing this version recognises; using the defaults")
            :format(shortName:upper()))
        return false
    end

    print(("[%s] migrated %d setting group(s) from config/badge.ini"):format(shortName:upper(), applied))
    return true
end

-- Whether this install has ever run 0.4: if badge.json is absent, whatever is
-- in badge.ini has not been adopted yet. Checked BEFORE load(), which creates
-- the file, and acted on after - see migrateFromIni's note on the snapshot.
local badgeJson = getWorkingDirectory() .. '\\config\\badge\\badge.json'
local probe = io.open(badgeJson, 'r') or io.open((badgeJson:gsub('\\', '/')), 'r')
local firstRun = not probe
if probe then probe:close() end

cfg:load()
if firstRun and migrateFromIni() then
    cfg:save('badge')
end
Windows.states.Settings[0] = false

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
local ALIGN_FACTOR = {[0] = 0.0, [1] = 0.5, [2] = 1.0}
local ALIGN_NAMES  = {[0] = 'Left', [1] = 'Centre', [2] = 'Right'}

local fontId
-- Set by the panel, consumed by the main thread. renderCreateFont is not
-- something to call from the render callback while a frame is in flight.
local fontDirty = false

local function createBadgeFont()
    local flags = 0
    if Badge.Bold[0]    then flags = flags + flag.BOLD end
    if Badge.Italics[0] then flags = flags + flag.ITALICS end
    if Badge.Border[0]  then flags = flags + flag.BORDER end
    if Badge.Shadow[0]  then flags = flags + flag.SHADOW end

    local previous = fontId
    fontId = renderCreateFont(cstr(Badge.Font), Badge.FontSize[0], flags)
    -- Released only after the new one exists: every font change reallocates,
    -- and the old script leaked one D3D font per keystroke in the font box.
    if previous then pcall(renderReleaseFont, previous) end
end

local function drawBadge(x, y)
    if not fontId then return end
    local label, rgb = resolveBadge()
    if not label then return end
    -- Drawn in the player colour itself, forced opaque: the server's alpha
    -- byte is not a transparency the badge should inherit.
    local color = colorsM.changeAlpha(rgb, 255)
    local width = renderGetFontDrawTextLength(fontId, label)
    renderFontDrawText(fontId, label, x - width * (ALIGN_FACTOR[Badge.Align[0]] or 0.5), y, color)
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
    if not ignoreToggle and not ownsBadge() then return false end
    return not isPauseMenuActive()
        and not sampIsScoreboardOpen()
        and sampGetChatDisplayMode() > 0
end

-- ---------------------------------------------------------------------------
-- Move mode
-- ---------------------------------------------------------------------------
local moveMode = false
-- Written by the render callback, read by the main thread: a click that ImGui
-- has already consumed (the Move button itself, or anything else in the panel)
-- must not also drop the badge there. Without this the first click after
-- arming Move lands on the button that armed it.
local uiWantsMouse = false

local function setMoveMode(on)
    moveMode = on and true or false
    if moveMode then
        -- The panel may be closed while placing, so the cursor is requested in
        -- its own right rather than borrowed from the window.
        cursorM.request('badge:move', {cursor = true, input = true})
        chatMessage(("Click anywhere to place the badge, or press {%06x}Cancel move{FFFFFF} in /bsettings.")
            :format(clr_YELLOW))
    else
        cursorM.releaseTag('badge:move')
    end
end

-- ---------------------------------------------------------------------------
-- ImGui font atlas
-- ---------------------------------------------------------------------------
-- One face, for the panel only. Baked at the scale factor rather than
-- stretched, same as driving/fastmap - a settings window at 1.0x on a 4K
-- display is unreadable.
local UI_FONT_PX = 15.0
local fontDefaultPath, fontBakedFactor
local fontRebuildDisabled = false

local fontPaths = {
    getWorkingDirectory() .. '\\resource\\fonts\\SamsungSans-Medium.ttf',
    getFolderPath(0x14) .. '\\trebucbd.ttf', -- CSIDL_FONTS
}

local windows -- forward: commitUIScale rebuilds its sizes

local function rebuildFontAtlas()
    if not fontDefaultPath then return end
    if fontRebuildDisabled then
        if fontBakedFactor then
            imgui.GetIO().FontGlobalScale = scaleM.get() / fontBakedFactor
        end
        return
    end
    local ok, err = pcall(function()
        imgui.InvalidateFontsTexture()
        local fonts = imgui.GetIO().Fonts
        fonts:Clear()
        fonts:AddFontFromFileTTF(fontDefaultPath, scaleM.font(UI_FONT_PX))
        imgui.CreateFontsTexture()
    end)
    if ok then
        fontBakedFactor = scaleM.get()
        imgui.GetIO().FontGlobalScale = 1.0
    else
        fontRebuildDisabled = true
        if fontBakedFactor then
            imgui.GetIO().FontGlobalScale = scaleM.get() / fontBakedFactor
        end
        print(("[%s] font atlas rebuild failed, fell back to FontGlobalScale: %s")
            :format(shortName:upper(), tostring(err)))
    end
end

-- Set by the Interface section, consumed by the before-frame hook: re-baking
-- the atlas mid-frame faults inside the DX9 backend.
local uiScaleDirty = false

local function commitUIScale()
    scaleM.recompute(Settings.uiScale[0])
    rebuildFontAtlas()
    styleM.apply()
    if windows then windows:buildSizes() end
end

imgui.OnInitialize(function()
    imgui.GetIO().IniFilename = nil

    -- Seed the scale, fold in the OS DPI, THEN record what the atlas bakes at:
    -- scaleM.font() below reads the factor after the DPI fold, so recording it
    -- earlier would apply DPI twice (once baked, once in FontGlobalScale).
    scaleM.recompute(Settings.uiScale[0])
    local okDpi, d = pcall(function() return imgui.GetDpiScale() end)
    scaleM.setDpi(okDpi and d or 1.0)
    fontBakedFactor = scaleM.get()
    imgui.GetIO().FontGlobalScale = 1.0

    for _, path in ipairs(fontPaths) do
        if doesFileExist(path) then fontDefaultPath = path break end
    end
    if fontDefaultPath then
        imgui.GetIO().Fonts:AddFontFromFileTTF(fontDefaultPath, scaleM.font(UI_FONT_PX))
    end

    styleM.apply()
end)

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
    if imgui.Button(moveMode and "Cancel move" or "Move badge", sz.moveButton) then
        setMoveMode(not moveMode)
    end
    imgui_funcs.CustomTooltip("Then click anywhere in the game to drop the badge there.")
    if moveMode then
        imgui.SameLine()
        imgui.TextDisabled("click in the game world to place it")
    end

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
    imgui_funcs.CustomTooltip(("Pixels from the top-left, at %dx%d.\nMove badge is usually quicker.")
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
    onApply = function() uiScaleDirty = true end,
    factors = {{label = "Panel", value = function() return scaleM.get() end}},
    notes = {"The badge itself keeps the font size you set above and does not follow this."},
}

local function renderInterfaceTab()
    -- Re-pointed each frame rather than captured once: a config reset is free
    -- to hand back a different cdata object for the same field.
    INTERFACE_OPTS.uiScale = Settings.uiScale
    ifaceM.render(INTERFACE_OPTS)
end

local mousePos = imgui.ImVec2(0, 0)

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

windows = windowM.new{screenRes = screenRes, mousePos = mousePos}

windows:add('Badge Settings', {
    open = Windows.states.Settings,
    pos = Windows.positions.Settings,
    pivot = imgui.ImVec2(0.5, 0.5),
    size = imgui.ImVec2(SETTINGS_DESIGN.w, SETTINGS_DESIGN.h),
    flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse
        + imgui.WindowFlags.NoSavedSettings,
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
            clampPosition()
            fontDirty = true
            -- The pending UI scale still holds the pre-reset number and would
            -- otherwise offer to Apply it straight back over the default.
            ifaceM.resync(Settings.uiScale)
            uiScaleDirty = true
            chatMessage("Settings reset to defaults.", clr_YELLOW)
        end
        imgui.SameLine()
        if imgui.Button("Close") then Windows.states.Settings[0] = false end
    end,
})

windows:buildSizes()
scaleM.onRebuild(function() windows:buildSizes() end)

-- THREE arguments: OnFrame(cond, beforeFrame, draw). The atlas rebuild has to
-- run in the before-frame hook, on the render thread, before NewFrame.
local mainFrame = imgui.OnFrame(function() return not terminating end,
function()
    if uiScaleDirty then
        uiScaleDirty = false
        commitUIScale()
    end
end,
function()
    mousePos.x, mousePos.y = getCursorPos()
    windows:render()
    uiWantsMouse = imgui.GetIO().WantCaptureMouse
end)

cursorM.setup{guards = {spawned = false}}
cursorM.attach(mainFrame)
windows:attachCursor(cursorM, scriptName)

-- ---------------------------------------------------------------------------
-- Main
-- ---------------------------------------------------------------------------
function main()
    if not isSampLoaded() then return end
    while not isSampAvailable() do wait(100) end

    createBadgeFont()

    sampRegisterChatCommand("bsettings", function()
        Windows.states.Settings[0] = not Windows.states.Settings[0]
    end)
    print(("[%s] ready - /bsettings"):format(shortName:upper()))

    while true do
        wait(0)

        if fontDirty then
            fontDirty = false
            createBadgeFont()
        end

        -- Ownership is cached per claim, so the registry is only re-read after
        -- a refresh - which is what makes a hud loaded or unloaded mid-session
        -- take effect. updateServer is already throttled; this rides with it.
        if claimsM and claimsM.refresh then claimsM.refresh() end

        -- Owns BADGE_LIST: empty while disconnected, filled on connect with
        -- whichever server's table matched, emptied again on disconnect.
        if serverDirty then
            serverDirty = false
            updateServer(true)
        else
            updateServer()
        end

        -- Move mode keeps drawing at the cursor so the placement is previewed
        -- with the real font, which is the only way to judge alignment.
        if moveMode then
            local x, y = getCursorPos()
            if isKeyJustPressed(keys.VK_LBUTTON) and not uiWantsMouse then
                Badge.Position[0], Badge.Position[1] = x, y
                clampPosition()
                setMoveMode(false)
                if Badge.AutoSave[0] then cfg:save('badge') end
            elseif badgeVisible(true) then
                drawBadge(x, y)
            end
        elseif badgeVisible() then
            drawBadge(Badge.Position[0], Badge.Position[1])
        end
    end
end

-- ---------------------------------------------------------------------------
-- Teardown
-- ---------------------------------------------------------------------------
function onScriptTerminate(scr, quitGame)
    if scr ~= thisScriptRef then return end
    -- Close the exit gate first: everything below can yield or fault, and
    -- the renderer must not still be drawing while it does.
    terminating = true
    if Badge.AutoSave[0] then pcall(function() cfg:save() end) end
    if fontId then pcall(renderReleaseFont, fontId) end
    pcall(cursorM.shutdown)
    -- Drop our registry entry rather than leaving a dead claimant for the next
    -- script to resolve against.
    if claimsM and claimsM.shutdown then pcall(claimsM.shutdown) end
end
