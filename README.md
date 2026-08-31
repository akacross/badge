# badge

Draws your faction badge over the game, picked from your SA-MP player colour.
A MoonLoader script.

If the server has you on ARES blue, it draws `ARES`. Change faction, change
colour, and the badge follows on its own - there is nothing to set.

![The badge settings window](media/menu.png)

## Install

Drop the archive's contents into your `moonloader` folder, keeping the tree:

```
moonloader/
  badge.lua
  lib/akacross/...    shared runtime
  lib/...             mimgui, vkeys, carbJsonConfig
  resource/fonts/...
```

No downloaded assets - everything it needs is in the archive. Needs MoonLoader
026, or 027+ with an external `memory.lua`.

## Commands

| Command | Does |
|---|---|
| `/bsettings` | Opens the settings window |

## Colours

**One table per server.** The servers disagree about what a colour means -
`#2B60DE` is LSPD on Paraiso and nothing at all on Horizon, and Paraiso's LSFMD
is `#FF778E` where Horizon's is `#FF8282`. A wrong guess does not fail visibly,
it draws a confident wrong badge, so nothing is loaded until the server is
identified, and nothing is drawn while disconnected.

| Server | Badges |
|---|---|
| Horizon Roleplay | LSPD, FBI, ARES, GOV, SASD, LSFMD, SANEWS, DD, PB, MW, Prisoner |
| Paraiso Gaming Roleplay | LSPD, FBI, LSFMD, SANEWS, NG, TOW |

Detection is by hostname on connect, and it announces what it found in chat. If
a server renames itself out of the match, pin its table by hand in the
**Colours** tab - the pin persists.

The Colours tab lists every colour the live table knows, as hex, with your own
marked. A colour that matches nothing draws no badge, and the tab says so
rather than leaving you guessing.

## Settings

`/bsettings` opens the window: **Badge**, **Font**, **Colours** and
**Interface** tabs.

| Tab | Holds |
|---|---|
| Badge | On/off, autosave, the live colour readout, **Move badge**, and the screen position |
| Font | Typeface, size, alignment, and bold / italics / border / shadow |
| Colours | Which server's table is live, and what is in it |
| Interface | UI scale for the settings window |

**Move badge** then click anywhere in the game to drop it there. The badge
previews under the cursor as you go, in the real font, which is the only way to
judge alignment - and it previews even when the badge is toggled off, so you are
never placing something you cannot see.

The badge is drawn with MoonLoader's D3D font rather than through the menu's
ImGui, which is what makes an arbitrary Windows typeface with a border and a
shadow possible. It hides with the HUD, the scoreboard and the pause menu.

## Config

`config/badge/*.json`, written on demand and on unload when Autosave is on.

Upgrading from 0.3 migrates `config/badge.ini` once, on first run. The old file
is left where it is, so going back to 0.3 finds its settings intact. Your font
name is carried over exactly as it was, including the original `Aerial` - it is
not a font, Windows substitutes one, and that substitution is what you have
been looking at.

## Overlap with autobind

[autobind](https://gitlab.com/akacross/autobind) has its own faction badge as a
HUD element, fed by the same colour table. Both will draw if both are enabled.
There is no arbitration between them - turn one of the two off.

## Licence

GPL-3.0. See [LICENSE](LICENSE).
