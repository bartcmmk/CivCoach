"""Installs into a made-up PC in a temporary folder and removes it again.

    python tests/test_install.py <data file made by test_mod.py>
"""
import json, os, pathlib, shutil, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from install import INGAME, claude_code, game_dir  # noqa: E402

GAME = game_dir() or sys.exit("Civ 5 was not found; set CIV5_DIR to its folder.")


def copy_project(target):
    """What someone gets who downloads the repository."""
    for name in ("Install Civ Coach.bat", "Remove Civ Coach.bat", "install.py", "mod", "server"):
        source, out = ROOT / name, target / name
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(source, out) if source.is_dir() else shutil.copyfile(source, out)


def tree(folder):
    return {str(f.relative_to(folder)): f.read_bytes() for f in pathlib.Path(folder).rglob("*") if f.is_file()}


def double_click(bat):
    return f'cmd /s /c ""{bat}""'


class PC:
    def __init__(self, store_claude=False, config=None):
        self.dir = pathlib.Path(tempfile.mkdtemp()) / "PC of Zoë & Bob (test)"         # awkward on purpose
        self.game, self.user = self.dir / "Games/Civ 5", self.dir / "Docs/Civ 5"
        (self.game / INGAME).parent.mkdir(parents=True)
        shutil.copyfile(GAME / INGAME, self.game / INGAME)
        (self.user / "ModUserData").mkdir(parents=True)
        shutil.copyfile(sys.argv[1], self.user / "ModUserData/c1f0c0ac-5e0b-4b7e-9d1a-7a3f52d9e6b1-1.db")
        old = self.user / "MODS/Civ Coach (v 1)"
        (old / "server").mkdir(parents=True)
        for n in ("Civ Coach (v 1).modinfo", "CivCoach.lua", "CivCoach.xml", "README.txt", "server/civ_coach_mcp.py"):
            (old / n).write_text("old")
        (self.user / "MODS/Another Mod").mkdir()
        (self.user / "MODS/Another Mod/keep.txt").write_text("keep")
        local, roaming = self.dir / "Local", self.dir / "Roaming"
        self.claude = local / "Packages/Claude_abc/LocalCache/Roaming/Claude" if store_claude else roaming / "Claude"
        self.claude.mkdir(parents=True)
        local.mkdir(exist_ok=True)
        self.config = self.claude / "claude_desktop_config.json"
        if config is not None:
            self.config.write_text(config, encoding="utf-8")
        tools = self.dir / "bin"                                                     # a stand-in for Claude Code
        tools.mkdir()
        self.log = self.dir / "claude-calls.txt"
        (tools / "claude.bat").write_text(f'@echo %*>>"{self.log.name}"\r\n@exit /b 0\r\n')
        system = os.environ["SystemRoot"]
        self.env = {**os.environ, "APPDATA": str(roaming), "LOCALAPPDATA": str(local), "CIV5_DIR": str(self.game),
                    "CIV5_USER_DIR": str(self.user), "PATH": ";".join([str(tools), str(pathlib.Path(sys.executable).parent), system + r"\System32", system])}
        copy_project(self.dir / "USB/Civ Coach")

    def run(self, bat):
        r = subprocess.run(double_click(self.dir / "USB/Civ Coach" / bat), env=self.env, cwd=self.dir, input="\n",
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
        return r.returncode, r.stdout + r.stderr


for store in (False, True):
    pc = PC(store, json.dumps({"mcpServers": {"freecad": {"command": "x"}}, "preferences": {"naam": "Zoë"}}, ensure_ascii=False))
    before = tree(pc.game)
    original = pc.config.read_bytes()
    code, out = pc.run("Install Civ Coach.bat")
    assert code == 0 and "Done." in out, out
    config = json.loads(pc.config.read_text(encoding="utf-8"))
    entry = config["mcpServers"]["civ-coach"]
    assert config["mcpServers"]["freecad"] == {"command": "x"} and config["preferences"] == {"naam": "Zoë"}, config
    assert (pc.claude / "claude_desktop_config.backup-before-civ-coach.json").read_bytes() == original
    assert "MODS" not in json.dumps(entry) and "USB" not in json.dumps(entry) and pathlib.Path(entry["args"][0]).exists(), entry
    after = tree(pc.game)
    assert {k: after[k] for k in before} == before and len(after) == len(before) + 4, after.keys()
    assert [p.name for p in (pc.user / "MODS").iterdir()] == ["Another Mod"], "old copy still there"

    # the copied folder can go; Claude starts the server exactly as the settings say
    shutil.rmtree(pc.dir / "USB/Civ Coach")
    ask = "\n".join(json.dumps(m) for m in (
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "game_overview", "arguments": {}}})) + "\n"
    r = subprocess.run([entry["command"], *entry["args"]], env=pc.env, input=ask, capture_output=True, text=True, encoding="utf-8")
    text = json.loads(r.stdout.splitlines()[1])["result"]["content"][0]["text"]
    assert "Turn 88" in text and "Rome" in text, text + r.stderr

    # again, then remove
    copy_project(pc.dir / "USB/Civ Coach")
    first = pc.config.read_bytes()
    code, out = pc.run("Install Civ Coach.bat")
    assert code == 0 and pc.config.read_bytes() == first, out
    code, out = pc.run("Remove Civ Coach.bat")
    assert code == 0 and "was removed." in out, out
    assert tree(pc.game) == before and not (pc.game / "Assets/DLC/CivCoach").exists()
    assert json.loads(pc.config.read_text(encoding="utf-8")) == json.loads(original)
    assert not pathlib.Path(entry["args"][0]).exists()

# broken settings are left alone; a PC without Civ 5 or Python gets a clear message
pc = PC(config="{ not json")
code, out = pc.run("Install Civ Coach.bat")
assert pc.config.read_text() == "{ not json" and "not valid JSON" in out, out
pc = PC()
shutil.rmtree(pc.game)
pc.env["CIV5_DIR"] = str(pc.game)
no_python = {**pc.env, "PATH": os.environ["SystemRoot"] + r"\System32"}
r = subprocess.run(double_click(pc.dir / "USB/Civ Coach/Install Civ Coach.bat"), env=no_python, input="\n", capture_output=True, text=True)
assert r.returncode == 1 and "needs Python" in r.stdout, r.stdout + r.stderr

# not on PATH: the newest Claude Code that the Claude app keeps in %LOCALAPPDATA%\Claude-Data is used
pc = PC()
versions = pc.dir / "Local/Claude-Data/claude_abc/claude-code"
for i, v in enumerate(("2.1.353/aaa", "2.1.358/bbb")):
    (versions / v).mkdir(parents=True)
    (versions / v / "claude.exe").write_bytes(b"")
    os.utime(versions / v / "claude.exe", (1e9 + i, 1e9 + i))
saved = {k: os.environ.get(k) for k in ("PATH", "APPDATA", "LOCALAPPDATA")}
os.environ.update(PATH=pc.env["PATH"].split(";", 1)[1], APPDATA=pc.env["APPDATA"], LOCALAPPDATA=pc.env["LOCALAPPDATA"])
try:
    assert claude_code() == str(versions / "2.1.358/bbb/claude.exe"), claude_code()
finally:
    for k, v in saved.items():
        os.environ[k] = v
print("install: OK")
