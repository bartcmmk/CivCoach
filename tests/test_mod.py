"""Runs the mod in the game's own Lua engine against a simulated world, then checks
the output, the data file format, and that only getters are ever used.

    python tests/test_mod.py [file to save the resulting data file to]
"""
import json, os, pathlib, re, sqlite3, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import install  # noqa: E402

GAME = install.game_dir() or sys.exit("Civ 5 was not found; set CIV5_DIR to its folder.")
CACHE = install.civ_dir() / "cache"
PY32 = os.environ.get("PY32", r"C:\Program Files (x86)\Python39-32\python.exe")
TABLES = {
    "Buildings": "Description", "Units": "Description", "Technologies": "Description,GridX",
    "Policies": "Description,PolicyBranchType", "PolicyBranchTypes": "Description", "Resources": "Description,ResourceUsage",
    "Improvements": "Description", "Terrains": "Description", "Features": "Description", "Eras": "Description",
    "Projects": "Description", "Processes": "Description", "Builds": "Description", "UnitPromotions": "Description",
    "Specialists": "Description,GreatPeopleUnitClass", "Religions": "Description", "HandicapInfos": "Description",
    "GameSpeeds": "Description", "Worlds": "Description", "Routes": "Description", "Beliefs": "ShortDescription",
    "Civilizations": "ShortDescription", "Leaders": "Description", "Victories": "Description", "UnitClasses": "Description"}


def lua(v):
    if v is None:
        return "nil"
    if isinstance(v, (int, float)):
        return str(v)
    return '"' + str(v).replace("\\", "\\\\").replace('"', '\\"').replace("\r", "").replace("\n", "\\n") + '"'


def write_rules(path):
    """The real rules and English names, as Lua tables."""
    d = sqlite3.connect(f"file:{(CACHE / 'Civ5DebugDatabase.db').as_posix()}?mode=ro", uri=True)
    t = sqlite3.connect(f"file:{(CACHE / 'Localization-Merged.db').as_posix()}?mode=ro", uri=True)
    keys, out = set(), ["RULES = {}; TEXT = {};"]
    for name, cols in TABLES.items():
        c = ["ID", "Type"] + cols.split(",")
        rows = d.execute(f"select {','.join(c)} from {name} order by ID").fetchall()
        for r in rows:
            keys.update(x for x in r if isinstance(x, str) and x.startswith("TXT_KEY"))
        out.append(f"RULES.{name} = {{" + ",\n".join("{" + ",".join(f"{k}={lua(v)}" for k, v in zip(c, r)) + "}" for r in rows) + "};")
    for k in sorted(keys):
        r = t.execute("select Text from LocalizedText where Language='en_US' and Tag=?", (k,)).fetchone()
        if r:
            out.append(f"TEXT[{lua(k)}] = {lua(r[0])};")
    path.write_text("\n".join(out), encoding="utf-8")


def run(tmp, out, previous=None, mod=None, mock=None):
    args = [PY32, str(ROOT / "tests/lua_host.py"), str(GAME / "lua51_Win32.dll"), str(mock or ROOT / "tests/mock_game.lua"),
            str(tmp / "rules.lua"), str(mod or ROOT / "mod/CivCoach.lua"), str(out), str(tmp / "calls.txt")]
    r = subprocess.run(args + ([str(previous)] if previous else []), capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
    raw = out.read_bytes().decode("utf-8")
    store = {}
    for m in re.finditer(r'^\["([^"]*)"\] = "((?:[^"\\]|\\[\s\S])*)",$', raw, re.M):
        store[m[1]] = re.sub(r"\\([\s\S])", lambda x: x[1], m[2])
    return store, [int(n) for n in re.search(r"WRITES = \{(.*)\}", raw)[1].split(",")]


def section(store, name):
    seq, n = store[name].split("|")
    parts = [store[f"{name}.{i}"].split("|", 1) for i in range(1, int(n) + 1)]
    assert all(p[0] == seq for p in parts), name
    return json.loads("".join(p[1] for p in parts))


def check_source():
    names = set()
    for f in ("Assets/DLC/Expansion2/CvGameCore_Expansion2.dll", "CivilizationV_DX11.exe"):
        names |= {m.group().decode() for m in re.finditer(rb"[A-Za-z][A-Za-z0-9_]{2,60}(?=\0)", (GAME / f).read_bytes())}
    code = re.sub(r"--[^\n]*", "", (ROOT / "mod/CivCoach.lua").read_text(encoding="utf-8"))
    used = set(re.findall(r'\b[qs]\((?:[^()"]|\([^()]*\))*?,\s*"([A-Za-z]\w+)"', code))
    used |= set(re.findall(r'"((?:Get|Is|Has|Can|Calculate)[A-Z]\w+)"', code))
    getter = re.compile(r"^(Get|Is|Has|Can|Calculate)|TurnsLeft$|^(MovesLeft|MaxMoves|Range|ExperienceNeeded|"
                        r"GrowthThreshold|FoodDifferenceTimes100|UpgradePrice|Plot|Units|Cities)$")
    missing = sorted(u for u in used if u not in names)
    not_getters = sorted(u for u in used if not getter.search(u))
    # the one thing ever asked of Network is whether the player has ended the turn
    assert code.count("Network") - code.count("IsNetworkMultiPlayer") == code.count('s(Network, "HasSentNetTurnComplete")') == 1
    code = code.replace('s(Network, "HasSentNetTurnComplete")', "")
    # nothing may go around q()/s(): no orders, no fired events, no direct method calls on game objects
    direct = set(re.findall(r":\s*([A-Za-z]\w*)\s*\(", code)) - {"SetUpdate"}
    fired = re.findall(r"\bNetwork\b|SelectionListGameNetMessage|\bGameEvents\b|\bLuaEvents\b|\bEvents\.\w+\(|\bloadstring\b", code)
    print(f"{len(used)} different game calls; not in game: {missing}; not getters: {not_getters}; direct: {sorted(direct)}; orders: {fired}")
    assert not missing and not not_getters and not direct and not fired


def lua_value(tmp, code):
    """What a piece of Lua leaves in OUT, run by the game's own Lua engine."""
    script, result = tmp / "snippet.lua", tmp / "snippet.txt"
    script.write_text(code + f"\nlocal f = io.open([==[{result}]==], 'wb'); f:write(tostring(OUT)); f:close();\n", encoding="utf-8")
    r = subprocess.run([PY32, str(ROOT / "tests/lua_host.py"), str(GAME / "lua51_Win32.dll"), str(script)], capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
    return result.read_text()


def check_addon(tmp):
    """The game-folder add-on: the game's own file plus the loader, and never two exporters at once."""
    target = install.build_addon(GAME, tmp / "DLC")
    original = (GAME / install.INGAME).read_bytes()
    built = (target / "UI/InGame.lua").read_bytes()
    assert built.startswith(original) and built[len(original):].decode() == install.HOOK
    assert lua_value(tmp, f"OUT = loadfile([==[{target / 'UI/InGame.lua'}]==]) ~= nil") == "true"
    fake = """
        local active = {%s};
        Modding = { GetActivatedModEntryPoints = function(kind) assert(kind == "InGameUIAddin");
            local i = 0; return function() i = i + 1; return active[i] and { ModID = active[i] }; end; end };
        g_uiAddins = {}; ContextPtr = { LoadNewContext = function(_, name) return name; end };
        """
    tail = "\nOUT = table.concat(g_uiAddins, ',');"
    assert lua_value(tmp, fake % "" + install.HOOK + tail) == "CivCoach"
    assert lua_value(tmp, fake % "'some-other-mod'" + install.HOOK + tail) == "CivCoach"
    assert lua_value(tmp, fake % f"'{install.MOD_ID.upper()}'" + install.HOOK + tail) == ""
    assert sorted(f.name for f in target.rglob("*") if f.is_file()) == ["CivCoach.Civ5Pkg", "CivCoach.lua", "CivCoach.xml", "InGame.lua"]


def check_rest(tmp, multiplayer):
    """Nothing is read while the game calculates, and possible routes are read once a turn."""
    scenario = """
        local GATE = {};
        for _, k in ipairs({ "Game:GetActivePlayer", "Game:GetGameTurn", "Game:IsProcessingMessages", "Game:IsNetworkMultiPlayer",
            "Player:IsTurnActive", "Player:HasReceivedNetTurnComplete", "Player:IsAlive", "Player:IsHuman" }) do GATE[k] = true; end
        local function reads() local n = 0; for k in pairs(calls) do if not GATE[k] then n = n + 1; end; end; return n; end
        local function forget() for k in pairs(calls) do calls[k] = nil; end; end
        local function poke(frames) for _ = 1, frames do handlers.SerialEventGameDataDirty(); update(0.02); end end
        for _, what in ipairs({ "ai", "minor", "messages", "sent", "received", "notmyturn" }) do
            poke(1200);                                       -- at rest: it reads
            assert(reads() > 50, "reads nothing at rest before " .. what);
            BUSY[what] = true; poke(1); forget(); poke(1000); -- 20 seconds of calculating, always something to refresh
            assert(reads() == 0, "read during " .. what);
            BUSY[what] = nil; forget(); poke(140);            -- not yet quiet for 3 seconds
            assert(reads() == 0, "read too soon after " .. what);
        end
        -- a new turn: the active flag is already on while the cities are still being worked out
        poke(1200); ROUTES = 0; TURN = TURN + 1; forget(); poke(140);
        assert(reads() == 0 and ROUTES == 0, "read at the start of a turn");
        poke(3000); assert(ROUTES == 1, "possible routes read " .. ROUTES .. " times in a turn");
        -- interrupted in the middle of a refresh, at every possible step
        for stop = 1, 60 do
            poke(200 + stop); BUSY.ai = true; forget(); poke(30);
            assert(reads() == 0, "went on reading after step " .. stop);
            BUSY.ai = nil;
        end
        -- one long frozen frame is not three seconds of rest
        BUSY.ai = true; poke(5); BUSY.ai = nil; forget(); update(30); update(0.02);
        assert(reads() == 0, "a frozen frame counted as rest");
        -- an AI player that never finishes: the rest is read after a while, possible routes are not
        poke(1200); TURN = TURN + 1; ROUTES = 0; BUSY.ai = true; poke(2000); forget(); poke(200); assert(reads() == 0);
        poke(3000); assert(reads() > 50 and ROUTES == 0, "stuck AI");
        BUSY.ai = nil; poke(1500); assert(ROUTES == 1);
        """
    def swap(text, a, b):
        assert text.count(a) == 1, a
        return text.replace(a, b)
    world = swap(multiplayer, "local outFile, callsFile", "BUSY, ROUTES = {}, 0;\nlocal outFile, callsFile")
    world = swap(world, "IsTurnActive = true,", "IsTurnActive = function() return not BUSY.notmyturn; end, "
                 "HasReceivedNetTurnComplete = function() return BUSY.received == true; end,")
    world = swap(world, "GetTradeRoutesAvailable = function() return {}; end", "GetTradeRoutesAvailable = function() ROUTES = ROUTES + 1; return {}; end")
    world = swap(world, '"LEADER_WU_ZETIAN")', '"LEADER_WU_ZETIAN", { IsTurnActive = function() return BUSY.ai == true; end })')
    world = swap(world, "IsMinorCiv = true,", "IsMinorCiv = true, IsTurnActive = function() return BUSY.minor == true; end,")
    world = swap(world, "IsNetworkMultiPlayer = true,", "IsNetworkMultiPlayer = true, IsProcessingMessages = function() return BUSY.messages == true; end,")
    world = swap(world, 'if n == "HasSentNetTurnComplete" then return function() return false; end; end',
                 'if n == "HasSentNetTurnComplete" then return function() return BUSY.sent == true; end; end')
    world = swap(world, "if #violations > 0 then error(", scenario + "\nif #violations > 0 then error(")
    (tmp / "rest.lua").write_text(world, encoding="utf-8")
    run(tmp, tmp / "out6.lua", mock=tmp / "rest.lua")


def main(keep_db=None):
    check_source()
    tmp = pathlib.Path(tempfile.mkdtemp())
    write_rules(tmp / "rules.lua")
    store, writes = run(tmp, tmp / "out.lua")
    data = {k: section(store, k) for k in store if "." not in k}
    hist = next(k for k in data if k.startswith("history_"))
    print("sections:", {k: len(json.dumps(v)) for k, v in data.items()}, "| writes first/unchanged:", writes)
    assert data["meta"]["problems"] == [], data["meta"]["problems"]
    assert writes[1] <= 3, "unchanged data was rewritten"
    e = data["empire"]
    assert (e["civ"], e["difficulty"], e["turn"], e["happiness"]["net"]) == ("Rome", "Emperor", 88, -2), e
    assert e["resources"][0]["name"] == "Wine", e["resources"]
    c = data["cities"]
    assert c[1]["name"] == 'Antium\'s "Port" 100%' and c[0]["food_surplus"] == 3.25, c
    assert {"name": "Granary", "kind": "building", "turns": 6, "gold": 340} in c[0]["can_build"], c[0]["can_build"]

    # fog of war: unmet civs, unexplored tiles and out-of-sight units must not leak
    assert "Egypt" not in json.dumps(data) and "Iron" not in json.dumps(data["map"])
    assert [u["name"] for u in data["units"]["visible_others"]] == ["Warrior"]
    tiles = data["map"]["tiles"]
    assert len(tiles) == 750 and all(int(t.split(",")[0]) < 30 for t in tiles), len(tiles)

    # history survives a restart, and rows after the loaded turn are dropped
    assert [r[0] for r in data[hist]["rows"]] == [87, 88]
    again, _ = run(tmp, tmp / "out2.lua", tmp / "out.lua")
    assert [r[0] for r in section(again, hist)["rows"]] == [87, 88]
    assert int(again["empire"].split("|")[0]) > int(store["empire"].split("|")[0]), "sequence restarted"

    # another game gets its own history and leaves the first one alone; going back finds it again
    source = (ROOT / "mod/CivCoach.lua").read_text(encoding="utf-8")
    changed = source.replace('tostring(s(Game, "GetGameSpeedType"))', '"other"')
    assert changed != source
    (tmp / "other.lua").write_text(changed, encoding="utf-8")
    other, _ = run(tmp, tmp / "out3.lua", tmp / "out.lua", tmp / "other.lua")
    names = [k for k in other if k.startswith("history_") and "." not in k]
    assert len(names) == 2 and section(other, hist) == data[hist], names
    assert section(other, "empire")["game"] == section(other, "meta")["game"] != data["meta"]["game"]
    back, _ = run(tmp, tmp / "out4.lua", tmp / "out3.lua")
    assert [r[0] for r in section(back, hist)["rows"]] == [87, 88] and section(back, "meta")["game"] == data["meta"]["game"]

    # a multiplayer game with a human rival and AI rivals
    mock = (ROOT / "tests/mock_game.lua").read_text(encoding="utf-8")
    human = mock.replace('"LEADER_ALEXANDER", {', '"LEADER_ALEXANDER", { IsHuman = true,').replace(
        'Game = object("Game", {', 'Game = object("Game", { IsNetworkMultiPlayer = true,')
    (tmp / "multiplayer.lua").write_text(human, encoding="utf-8")
    mp, _ = run(tmp, tmp / "out5.lua", mock=tmp / "multiplayer.lua")
    who = {r["civ"]: r for r in section(mp, "rivals")}
    assert section(mp, "empire")["multiplayer"] is True and "multiplayer" not in e and section(mp, "meta")["problems"] == []
    assert who["Greece"]["attitude_shown"] == "human" and who["China"]["attitude_shown"].startswith("MAJOR_CIV_APPROACH"), who
    check_rest(tmp, human)
    check_addon(tmp)

    if keep_db:
        p = pathlib.Path(keep_db)
        p.unlink(missing_ok=True)
        db = sqlite3.connect(p)
        db.execute("CREATE TABLE SimpleValues(Name TEXT Primary Key, Value VARIANT)")
        db.executemany("insert into SimpleValues values(?,?)", store.items())
        db.commit()
        db.close()
    print("mod: OK")


if __name__ == "__main__":
    main(*sys.argv[1:])
