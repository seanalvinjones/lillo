"""Manage only the Lillo entry on explicit request from the native UI."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HOME = Path.home()
PYTHON = "/usr/bin/python3"
SERVER = str(Path(__file__).resolve().with_name("lillo.py"))
ARGS = ["-I", SERVER]
DISCONNECTED = "Not connected"
CONFIGURED = "Configured"
CONFLICT = "Existing custom configuration"
DESKTOP = HOME / "Library/Application Support/Claude/claude_desktop_config.json"
# The Antigravity app and its agy command share this file.
ANTIGRAVITY = HOME / ".gemini/config/mcp_config.json"


def executable(client):
    roots = [HOME / ".local/bin", Path("/opt/homebrew/bin"), Path("/usr/local/bin")]
    if client == "codex":
        for root in (Path("/Applications"), HOME / "Applications"):
            for name in ("ChatGPT", "Codex"):
                res = root / (name + ".app") / "Contents/Resources"
                roots += [res / "codex-cli/CodexCLI.app/Contents/MacOS", res]
    return next((str(base / client) for base in roots if (base / client).is_file() and os.access(base / client, os.X_OK)), None)


def run(command):
    return subprocess.run(command, cwd=HOME, capture_output=True, text=True,
                          timeout=12, stdin=subprocess.DEVNULL)


def classify(entry):
    if entry is None:
        return DISCONNECTED
    if (entry.get("command") == PYTHON and entry.get("args") == ARGS
            and not entry.get("env") and entry.get("type", "stdio") == "stdio"):
        return CONFIGURED
    return CONFLICT


def read_config(path):
    if path.is_symlink():
        raise ValueError()
    data = path.read_bytes() if path.exists() else None
    obj = json.loads(data) if data and data.strip() else {}
    if not isinstance(obj, dict) or not isinstance(obj.get("mcpServers", {}), dict):
        raise ValueError()
    return data, obj


def status(client, cli):
    path = {"desktop": DESKTOP, "code": HOME / ".claude.json", "antigravity": ANTIGRAVITY}.get(client)
    if path:
        return classify(read_config(path)[1].get("mcpServers", {}).get("lillo"))
    result = run([cli, "mcp", "get", "lillo", "--json"])
    if result.returncode:
        if "No MCP server named 'lillo' found" in result.stderr:
            return DISCONNECTED
        raise ValueError()
    entry = json.loads(result.stdout)
    return classify(entry["transport"]) if entry.get("enabled") else CONFLICT


def installed(client):
    name = "Claude.app" if client == "desktop" else "Antigravity.app"
    return (any((root / name).is_dir() for root in (HOME / "Applications", Path("/Applications")))
            or client == "antigravity" and executable("agy") is not None)


def edit_config(path, connect):
    raw, obj = read_config(path)
    servers = obj.setdefault("mcpServers", {})
    if connect:
        if "lillo" in servers:
            raise ValueError()
        servers["lillo"] = {"command": PYTHON, "args": ARGS}
    elif classify(servers.get("lillo")) == CONFIGURED:
        del servers["lillo"]
    else:
        raise ValueError()
    path.parent.mkdir(parents=True, exist_ok=True)
    f = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with f:
            f.write(json.dumps(obj, indent=2, ensure_ascii=False).encode())
        if raw is not None:
            os.chmod(f.name, path.stat().st_mode & 0o777)
        if read_config(path)[0] != raw:
            raise ValueError()
        os.replace(f.name, path)
    finally:
        Path(f.name).unlink(missing_ok=True)


def manage(client, action):
    if client not in ("code", "desktop", "codex", "antigravity") or action not in ("status", "connect", "disconnect"):
        raise ValueError()
    cli = None
    path = {"desktop": DESKTOP, "antigravity": ANTIGRAVITY}.get(client)
    if path:
        if not installed(client):
            return "Not installed"
    else:
        cli = executable("claude" if client == "code" else "codex")
        if not cli:
            return "CLI not installed"
    state = status(client, cli)
    if action == "status" or state == CONFLICT:
        return state
    connect = action == "connect"
    if connect == (state == CONFIGURED):
        return state
    if connect and not Path(SERVER).is_file():
        raise ValueError()
    if path:
        edit_config(path, connect)
    else:
        command = [cli, "mcp", "add" if connect else "remove"]
        if client == "code":
            command += ["--scope", "user"]
        command += ["lillo"]
        if connect:
            command += ["--", PYTHON] + ARGS
        if run(command).returncode:
            raise ValueError()
    return status(client, cli)


if __name__ == "__main__":
    try:
        print(manage(*sys.argv[1:]))
    except Exception:
        print("Check client configuration")
