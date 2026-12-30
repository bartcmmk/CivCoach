"""Installs or removes Civ Coach. Normally started by "Install Civ Coach.bat".

    python install.py            install or update
    python install.py --remove   take it off this PC again

It sets up three things and finds every folder by itself:
  1. the add-on, in Civ 5's own Assets/DLC folder (no file that came with the game is changed)
  2. the server for Claude, in %LOCALAPPDATA%/CivCoach
  3. the "civ-coach" entry in the settings of the Claude app and of Claude Code
"""
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "server"))
sys.dont_write_bytecode = True
from civ_coach_mcp import civ_dir  # noqa: E402

NAME = "civ-coach"
MOD_ID = "c1f0c0ac-5e0b-4b7e-9d1a-7a3f52d9e6b1"
FILES = {"CivCoach.lua": "mod/CivCoach.lua", "CivCoach.xml": "mod/CivCoach.xml"}

ADDON = "CivCoach"
INGAME = "Assets/DLC/Expansion2/UI/InGame/InGame.lua"
# The interface-only package form that the Enhanced User Interface also uses.
PACKAGE = """<?xml version="1.0" encoding="utf-8"?>
<Civ5Package>
	<GUID>{8d0c1f52-6a7e-4c39-9b1d-2f5e7a90c4d3}</GUID>
	<Version>1</Version>
	<Priority>250</Priority>
	<PTags>
		<Tag>Version</Tag>
	</PTags>
	<Name>
		<Value language="en_US">Civ Coach</Value>
	</Name>
	<Description>
		<Value language="en_US">Civ Coach</Value>
	</Description>

	<UISkin name="Expansion2Primary" set="Expansion2" platform="Common">
		<Skin>
			<Directory>UI</Directory>
		</Skin>
	</UISkin>

</Civ5Package>
"""
HOOK = f"""
---------------------------------------------------------------------------------------
-- Added by Civ Coach. Everything above is the game's own file, unchanged.
-- Skipped when Civ Coach was already loaded through the Mods menu.
---------------------------------------------------------------------------------------
do
	local loaded = false;
	for addin in Modding.GetActivatedModEntryPoints("InGameUIAddin") do
		if string.lower(tostring(addin.ModID)) == "{MOD_ID}" then loaded = true; end
	end
	if not loaded then table.insert(g_uiAddins, ContextPtr:LoadNewContext("CivCoach")); end
end
"""

def game_dir():
    """The folder Civ 5 is installed in, or None. CIV5_DIR overrides the search."""
    places = [os.environ["CIV5_DIR"]] if os.environ.get("CIV5_DIR") else []
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Valve\Steam") as k:
            steam = pathlib.Path(winreg.QueryValueEx(k, "SteamPath")[0])
        libraries = [steam]
        index = steam / "steamapps/libraryfolders.vdf"
        if index.exists():
            libraries += [p.replace("\\\\", "\\") for p in re.findall(r'"path"\s+"([^"]+)"', index.read_text(encoding="utf-8"))]
        places += [pathlib.Path(x) / "steamapps/common/Sid Meier's Civilization V" for x in libraries]
    except (ImportError, OSError):
        pass
    return next((pathlib.Path(p) for p in places if (pathlib.Path(p) / INGAME).exists()), None)


def build_addon(game, dlc):
    """Writes the add-on to <dlc>/CivCoach and returns that folder."""
    target = pathlib.Path(dlc) / ADDON
    ui = target / "UI"
    ui.mkdir(parents=True, exist_ok=True)
    (ui / "InGame.lua").write_bytes((game / INGAME).read_bytes() + HOOK.encode())
    for name in ("CivCoach.lua", "CivCoach.xml"):
        shutil.copyfile(ROOT / FILES[name], ui / name)
    (target / "CivCoach.Civ5Pkg").write_text(PACKAGE, encoding="utf-8")
    return target


def server_dir():
    return pathlib.Path(os.environ["LOCALAPPDATA"]) / "CivCoach"


def remove_files(folder, names):
    """Deletes the named files, then the folders that are empty afterwards. Anything else stays."""
    folder = pathlib.Path(folder)
    for name in names:
        (folder / name).unlink(missing_ok=True)
    for d in sorted({(folder / n).parent for n in names} | {folder}, key=lambda d: -len(d.parts)):
        if d.is_dir() and not any(d.iterdir()):
            d.rmdir()


# ---------------------------------------------------------------- the add-on

def find_game(ask):
    game = game_dir()
    while game is None and ask and sys.stdin and sys.stdin.isatty():
        answer = input("Could not find Civ 5. In Steam, right-click Civ 5 > Manage > Browse local files,\n"
                       "then paste the path of that folder here (or press Enter to stop): ").strip().strip('"')
        if not answer:
            break
        os.environ["CIV5_DIR"] = answer
        game = game_dir()
    return game


def install_addon(game):
    dlc = game / "Assets/DLC"
    for f in dlc.rglob("*"):
        if f.name.lower() == "ingame.lua" and f.relative_to(dlc).parts[0] not in ("Expansion", "Expansion2", ADDON) \
                and "scenarios" not in str(f).lower():
            sys.exit(f"Another interface add-on also replaces InGame.lua, and the two would clash: {f}")
    return build_addon(game, dlc)


def remove_old_mod():
    """Earlier versions lived in the MODS folder; this one does not need it."""
    names = ["Civ Coach (v 1).modinfo", "CivCoach.lua", "CivCoach.xml", "README.txt", "server/civ_coach_mcp.py"]
    old = civ_dir() / "MODS/Civ Coach (v 1)"
    if (old / names[0]).exists():
        remove_files(old, names)
        print(f"Removed the old copy from the Mods menu: {old}")


# ---------------------------------------------------------------- Claude's settings

def desktop_folders():
    """The Claude app's settings folder; the Microsoft Store style install keeps its own."""
    places = [pathlib.Path(os.environ["APPDATA"]) / "Claude"]
    places += pathlib.Path(os.environ["LOCALAPPDATA"]).glob("Packages/*Claude*/LocalCache/Roaming/Claude")
    return [p for p in places if p.is_dir()]


def set_desktop(folder, entry):
    """Adds the entry (or removes it when None) and leaves every other setting alone."""
    path = folder / "claude_desktop_config.json"
    text = path.read_text(encoding="utf-8-sig") if path.exists() else ""
    try:
        config = json.loads(text) if text.strip() else {}
        servers = config.setdefault("mcpServers", {})
        before = servers.get(NAME)
    except (ValueError, AttributeError):
        print(f"NOT changed, because it is not valid JSON: {path}")
        return False
    if entry is None:
        servers.pop(NAME, None)
    else:
        servers[NAME] = entry
    if before == entry:
        return True
    backup = folder / "claude_desktop_config.backup-before-civ-coach.json"
    if path.exists() and not backup.exists():
        shutil.copyfile(path, backup)
    new = path.with_name(path.name + ".civ-coach-new")
    new.write_text(json.dumps(config, indent=2, ensure_ascii=False), encoding="utf-8")
    os.replace(new, path)
    return True


def claude_code():
    """Claude Code's program: from PATH, or the one inside the Claude app."""
    found = shutil.which("claude")
    # newer Claude apps keep it in %LOCALAPPDATA%\Claude-Data\claude_<id>\claude-code\<version>\...
    folders = desktop_folders() + list(pathlib.Path(os.environ["LOCALAPPDATA"]).glob("Claude-Data/*"))
    inside = [p for f in folders for p in f.glob("claude-code/**/claude.exe")]
    return found or (str(max(inside, key=lambda p: p.stat().st_mtime)) if inside else None)


def set_claude_code(entry):
    program = claude_code()
    if program is None:
        return False
    run = lambda *a: subprocess.run([program, "mcp", *a], capture_output=True, text=True, encoding="utf-8", errors="replace")
    run("remove", "--scope", "user", NAME)           # fails harmlessly when there is nothing to replace
    if entry is None:
        return True
    r = run("add", "--scope", "user", NAME, "--", entry["command"], *entry["args"])
    if r.returncode:
        print("Claude Code did not accept the entry: " + (r.stderr or r.stdout).strip())
    return r.returncode == 0


# ---------------------------------------------------------------- main

def check_pc():
    if "CivilizationV" in subprocess.run(["tasklist"], capture_output=True, text=True, errors="replace").stdout:
        sys.exit("Civ 5 is running. Close it first, then run this again.")
    if "WindowsApps" in sys.base_prefix + sys.executable:
        sys.exit("This Python comes from the Microsoft Store, which keeps programs away from other apps' settings.\n"
                 "Install Python from https://www.python.org/downloads/ and run this again.")


def install():
    check_pc()
    game = find_game(ask=True)
    if game is None:
        sys.exit("Nothing was installed: Civ 5 with the Brave New World expansion was not found.")
    print(f"Add-on:      {install_addon(game)}")

    home = server_dir()
    home.mkdir(parents=True, exist_ok=True)
    server = home / "civ_coach_mcp.py"
    shutil.copyfile(ROOT / "server/civ_coach_mcp.py", server)
    print(f"Server:      {server}")

    entry = {"command": sys.executable, "args": [str(server)]}
    apps = [set_desktop(f, entry) for f in desktop_folders()]
    code = set_claude_code(entry)
    print("Claude app:  " + ("connected" if any(apps) else "not set up"))
    print("Claude Code: " + ("connected" if code else "not found on this PC"))
    if not any(apps) and not code:
        sys.exit("\nClaude was not found. Install the Claude desktop app, start it once, then run this again.")
    remove_old_mod()
    print("\nDone. Quit the Claude app completely (right-click its icon next to the clock > Quit) and open it again.\n"
          "Then start Civ 5 as usual. You do not need the Mods menu.")


def remove():
    check_pc()
    game = find_game(ask=False)
    if game is not None:
        remove_files(game / "Assets/DLC" / ADDON, ["CivCoach.Civ5Pkg", "UI/InGame.lua", "UI/CivCoach.lua", "UI/CivCoach.xml"])
    for f in desktop_folders():
        set_desktop(f, None)
    set_claude_code(None)
    remove_files(server_dir(), ["civ_coach_mcp.py"])
    remove_old_mod()
    print("Civ Coach was removed" + ("." if game else ", except for the add-on: Civ 5 was not found.")
          + " Restart the Claude app to finish.")


if __name__ == "__main__":
    remove() if "--remove" in sys.argv[1:] else install()
