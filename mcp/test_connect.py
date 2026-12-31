import importlib.util
from pathlib import Path
import tempfile, os, json
spec=importlib.util.spec_from_file_location("connect",Path(__file__).with_name("connect.py"))
c=importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
tools={k:c.executable(k) for k in ("claude","codex")}
with tempfile.TemporaryDirectory() as d:
    c.HOME=Path(d)
    (c.HOME/".codex").mkdir(); c.DESKTOP=c.HOME/'desktop.json'
    c.ANTIGRAVITY=c.HOME/'.gemini/config/mcp_config.json'; c.installed=lambda client: True
    c.executable=tools.get
    os.environ.update(HOME=d,CODEX_HOME=d+"/.codex",CLAUDE_CONFIG_DIR=d,CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1")
    c.DESKTOP.write_text('{"other":1,"mcpServers":{"another":{"command":"test"}}}')
    before=json.loads(c.DESKTOP.read_text())
    for client in ['desktop','codex','code']:
        if client=='code':
            # Claude uses .claude.json under CLAUDE_CONFIG_DIR in this test.
            c.HOME=Path(d)
        for action, expected in [('status',c.DISCONNECTED),('connect',c.CONFIGURED),('disconnect',c.DISCONNECTED)]:
            result=c.manage(client,action)
            print(client,action,result)
            assert result==expected
    assert before==json.loads(c.DESKTOP.read_text())
    c.DESKTOP.write_text('{"mcpServers":{"lillo":{"command":"custom"}}}')
    assert c.manage("desktop","disconnect")==c.CONFLICT

    # Antigravity: other servers, their keys and the file's permissions survive.
    for client in ['antigravity']:
        assert c.manage(client,'connect')==c.CONFIGURED and c.manage(client,'disconnect')==c.DISCONNECTED
        original={"theme":"é","mcpServers":{"other":{"command":"x","env":{"KEY":"secret"}}}}
        c.ANTIGRAVITY.write_text(json.dumps(original)); c.ANTIGRAVITY.chmod(0o600)
        assert c.manage(client,'connect')==c.CONFIGURED
        added=json.loads(c.ANTIGRAVITY.read_text())
        assert added['mcpServers'].pop('lillo')=={'command':c.PYTHON,'args':c.ARGS} and added==original
        assert c.ANTIGRAVITY.stat().st_mode & 0o777 == 0o600
        assert c.manage(client,'connect')==c.CONFIGURED
        assert c.manage(client,'disconnect')==c.DISCONNECTED and json.loads(c.ANTIGRAVITY.read_text())==original
        c.ANTIGRAVITY.write_text('')
        assert c.manage(client,'connect')==c.CONFIGURED
        c.ANTIGRAVITY.write_text('{broken')
        try: c.manage(client,'connect'); raise SystemExit('a damaged file must be refused')
        except ValueError: pass
        assert c.ANTIGRAVITY.read_text()=='{broken' and len(list(c.ANTIGRAVITY.parent.iterdir()))==1
        c.installed=lambda client: False
        assert c.manage(client,'connect')=='Not installed'
    print('Antigravity fixture checks passed')
