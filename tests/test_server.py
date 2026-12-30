"""Talks to the real server process over stdin/stdout, the way Claude does.

    python tests/test_server.py <data file made by test_mod.py>
"""
import hashlib, json, os, pathlib, shutil, sqlite3, subprocess, sys, tempfile, threading, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
work = pathlib.Path(tempfile.mkdtemp()) / "data.db"
shutil.copy(sys.argv[1], work)


class Client:
    def __init__(self, data):
        self.p = subprocess.Popen([sys.executable, str(ROOT / "server/civ_coach_mcp.py")], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, encoding="utf-8", env={**os.environ, "CIV_COACH_DATA": str(data)})
        self.n = 0

    def send(self, obj):
        self.p.stdin.write((obj if isinstance(obj, str) else json.dumps(obj)) + "\n")
        self.p.stdin.flush()

    def ask(self, method, **params):
        self.n += 1
        self.send({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params})
        r = json.loads(self.p.stdout.readline())
        assert r["id"] == self.n, r
        return r

    def tool(self, tool_name, **args):
        r = self.ask("tools/call", name=tool_name, arguments=args)["result"]
        return r["content"][0]["text"], r["isError"]


before = hashlib.sha256(work.read_bytes()).hexdigest()
c = Client(work)
init = c.ask("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "t", "version": "0"})["result"]
assert init["protocolVersion"] == "2025-06-18" and "never act" in init["instructions"]
c.send({"jsonrpc": "2.0", "method": "notifications/initialized"})           # must not be answered
tools = c.ask("tools/list")["result"]["tools"]
assert all(t["annotations"]["readOnlyHint"] for t in tools)
assert "error" in c.ask("resources/list")
c.send("this is not json")
assert json.loads(c.p.stdout.readline())["error"]["code"] == -32700

good = {"cities": {"name": "Rome"}, "map_area": {"near": "Worker", "radius": 2}, "rules_lookup": {"name": "Great Library"}}
for t in tools:
    text, failed = c.tool(t["name"], **good.get(t["name"], {}))
    assert not failed and len(text) > 100, (t["name"], text)
for name, args in (("cities", {"name": "Atlantis"}), ("map_area", {"near": "Atlantis"}), ("rules_lookup", {}), ("end_turn", {})):
    text, failed = c.tool(name, **args)
    assert failed and "internal error" not in text, (name, text)
assert hashlib.sha256(work.read_bytes()).hexdigest() == before, "the server changed the data file"

# reads while the game keeps writing: always a complete, consistent answer
stop, writes = threading.Event(), [0]


def game():
    db = sqlite3.connect(work, isolation_level=None, timeout=5)
    seq = 10_000
    base = "".join(v.split("|", 1)[1] for _, v in sorted(
        ((int(k.split(".")[1]), v) for k, v in db.execute("select Name, Value from SimpleValues where Name like 'map.%'"))))
    while not stop.is_set():
        seq += 1
        parts = [base[i:i + 1000] for i in range(0, len(base), 1000)]      # ~29 chunks, like a large late-game map
        for i, part in enumerate(parts, 1):
            db.execute("replace into SimpleValues values(?,?)", (f"map.{i}", f"{seq}|{part}"))
            writes[0] += 1
            time.sleep(0.016)                       # one write per frame
        db.execute("replace into SimpleValues values('map',?)", (f"{seq}|{len(parts)}",))
        time.sleep(0.4)
    db.close()


th = threading.Thread(target=game)
th.start()
slowest = 0
for _ in range(40):
    time.sleep(0.07)
    t0 = time.time()
    text, failed = c.tool("map_area", near="Rome", radius=1)
    slowest = max(slowest, time.time() - t0)
    assert not failed and "7 of up to 7" in text and "could not be read" not in text, text
stop.set()
th.join()

# another game half loaded: its new "empire" is there, everything else still belongs to the old game
db = sqlite3.connect(work)
old = db.execute("select Value from SimpleValues where Name='empire.1'").fetchone()[0]
tag, body = old.split("|", 1)
db.execute("update SimpleValues set Value=? where Name='empire.1'",
           (f"{tag}|" + json.dumps({**json.loads(body), "game": "another game"}),))
db.commit()
text, failed = c.tool("cities", name="Rome")
assert failed and "switched to another game" in text, text
db.execute("update SimpleValues set Value=? where Name='empire.1'", (old,))
db.commit()
db.close()
text, failed = c.tool("progress_history")
assert not failed and "88 |" in text, text

c.p.stdin.close()
assert c.p.wait(5) == 0
missing = Client(work.with_name("nothing.db"))
text, failed = missing.tool("game_overview")
assert failed and "No game data yet" in text
missing.p.stdin.close()
print(f"server: OK ({len(tools)} tools; 40 reads during {writes[0]} writes, slowest {slowest:.2f}s)")
