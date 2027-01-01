# Civ Coach

Lets [Claude](https://claude.ai/download) look at your running Civilization V game, so you can ask for advice without taking screenshots:

> What should my capital build next, and why?
>
> Can I afford to declare war on Greece?

Claude can only **read** the game. It never makes a move, and it sees only what you can see yourself.

## What you need

- Windows
- Civilization V with the **Brave New World** expansion, on Steam
- The [Claude desktop app](https://claude.ai/download), started at least once
- [Python](https://www.python.org/downloads/) 3.9 or newer. Get it from python.org: the Microsoft Store version does not work here.

## Install on a new PC

1. On this GitHub page, click **Code**, then **Download ZIP**, and extract the zip. Or, if you use Git:

   ```powershell
   git clone https://github.com/bartcmmk/CivCoach.git
   ```

2. Close Civ 5.
3. Double-click **Install Civ Coach.bat**. It finds Civ 5 by itself, or asks you for the folder if it can't. Windows may warn you about a file from an unknown source, because it isn't signed.
4. **Quit the Claude app completely**: right-click its icon next to the clock and choose **Quit**. Closing the window is not enough. Then open it again.

The installer also links Claude to Civ Coach, so most people can go straight to [Check that it works](#check-that-it-works). You can delete the downloaded folder afterwards.

## Link Claude to it

The installer does this for you. It prints `Claude app: connected` and, if you have it, `Claude Code: connected`. Follow the steps below only if it says otherwise, or if you want to do it by hand.

You need two paths. This prints the path of Python:

```powershell
py -3 -c "import sys; print(sys.executable)"
```

And this prints the path of the Civ Coach server, which the installer put there:

```powershell
"$env:LOCALAPPDATA\CivCoach\civ_coach_mcp.py"
```

### Claude desktop app

1. In Claude, open **Settings > Developer > Edit Config**. This shows the file `claude_desktop_config.json`. Open it in Notepad.
2. Add `civ-coach` under `mcpServers`, with your own two paths. Write every `\` as `\\`:

   ```json
   {
     "mcpServers": {
       "civ-coach": {
         "command": "C:\\Users\\YOU\\AppData\\Local\\Programs\\Python\\Python312\\python.exe",
         "args": ["C:\\Users\\YOU\\AppData\\Local\\CivCoach\\civ_coach_mcp.py"]
       }
     }
   }
   ```

   If the file already has other settings, keep them and add only the `civ-coach` part, with a comma between entries.
3. Save the file, quit Claude completely and open it again.

### Claude Code

```powershell
claude mcp add --scope user civ-coach -- "C:\path\to\python.exe" "$env:LOCALAPPDATA\CivCoach\civ_coach_mcp.py"
```

`claude mcp get civ-coach` should then say **Connected**.

## Check that it works

1. Start Civ 5 as usual and start or load a game. You do **not** need the Mods menu.
2. Wait about 10 seconds on your turn. In multiplayer, wait until the AI players are done as well.
3. Open a **new** Claude chat and ask: *Which Civ game am I playing, and what turn is it?*

If Claude answers with your civ and turn, everything is linked.

## Good to know

- **Multiplayer:** host the game yourself. Only you need Civ Coach; the other players shouldn't have to install anything. This has not been tested with real players yet, so try a short game first. It is packaged like the Enhanced User Interface add-on, whose author says it [works whether or not the others have it](https://forums.civfanatics.com/resources/24303). It does give you an advantage, so tell your friends.
- **Several games:** Claude always sees the game you played last on that PC. Load another save and it switches by itself within a few seconds of your turn. Use a new chat for each game, so old advice does not carry over.
- **Privacy:** when you ask Claude about your game, the game data it looks up is sent to Claude as part of the chat, just like a message you type.

## If something is wrong

| Problem | What to do |
| --- | --- |
| Claude doesn't know about your game | Quit Claude completely and open it again, then try a new chat. Still nothing? Ask it to "use the civ-coach tools". |
| "No game data yet" | Start or load a game and wait a few seconds on your turn. If that doesn't help, close Civ 5 and run the installer again. |
| Claude describes an old game or turn | Check the turn number it gives. The data changes only while it is your turn, and starts a few seconds after Civ 5 has finished calculating. Possible trade routes are read once per turn. |
| It stopped working after reinstalling or updating Civ 5 | Close Civ 5 and run **Install Civ Coach.bat** again. |
| Civ 5 won't start, or friends can't join | Close Civ 5 and run **Remove Civ Coach.bat**. |
| The installer stops because of another add-on | Another add-on replaces the same interface file (`InGame.lua`), as some versions of Enhanced User Interface do. The two can't be used together. |

To see exactly what Claude would see:

```powershell
py -3 "$env:LOCALAPPDATA\CivCoach\civ_coach_mcp.py" game_overview
```

## Update or remove

- **Update:** download this repository again, close Civ 5, run **Install Civ Coach.bat** and restart Claude.
- **Remove:** close Civ 5, run **Remove Civ Coach.bat** and restart Claude. Your saved games are not touched.

## How it works

```
Civ 5 add-on  --writes-->  small data file  <--reads--  Civ Coach server  <--asks--  Claude
```

| Part | Where the installer puts it |
| --- | --- |
| Add-on, runs inside Civ 5 | `Assets\DLC\CivCoach` in Civ 5's folder. No file that came with the game is changed. |
| Server, started by Claude ([MCP](https://modelcontextprotocol.io)) | `%LOCALAPPDATA%\CivCoach` |
| Link to Claude | A `civ-coach` entry in Claude's settings. The Claude app's settings file is backed up first. |
| Your game data | `Documents\My Games\Sid Meier's Civilization 5\ModUserData\c1f0c0ac-5e0b-4b7e-9d1a-7a3f52d9e6b1-1.db` |

The add-on calls only functions that read the game, and the server opens every file read-only. Unexplored land, units in the fog and civs you haven't met are left out.

## For developers

| File | What it is |
| --- | --- |
| `mod/CivCoach.lua` | The add-on: writes the visible game state to the data file |
| `server/civ_coach_mcp.py` | The MCP server, standard library only |
| `install.py` | The installer behind the two `.bat` files |
| `tests/` | Run the add-on in the game's own Lua engine against a simulated game, and the server and installer against a simulated PC |

The tests need Civ 5 installed and started at least once, and a 32-bit Python for the first one (set `PY32` to its `python.exe`):

```powershell
python tests/test_mod.py test.db
python tests/test_server.py test.db
python tests/test_install.py test.db
```

Civ Coach is a fan project and is not affiliated with Firaxis Games, 2K or Anthropic.
