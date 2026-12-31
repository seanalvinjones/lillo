from pathlib import Path
import tempfile, json, sys, subprocess, uuid, hashlib, os

with tempfile.TemporaryDirectory() as home:
    root = Path(home)/'Library/Application Support/ca.theliminals.lillo.portfolio'
    def save(path, obj):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(obj))
    mid, did = [str(uuid.uuid4()).upper() for i in range(2)]
    save(root/'native-meetings'/mid/'meeting.json',dict(id=mid,title='Demo',created=1,status='complete',segments=[dict(start=2,text='old',source='imported')]))
    save(root/'native-recordings'/did/'record.json',dict(id=did,created=0,text='old',completed=True))
    key = 'native:'+mid
    file = root/'native-library-edits'/(hashlib.sha256(key.encode()).hexdigest()+'.json')
    save(file,dict(meetingID=key,transcript='hello world',generatedNotes='## Decisions'))
    h = root/'native-preferences/history-edits.json'
    save(h,{'native:'+did:{'transcript':'updated'}})
    proc = subprocess.Popen([sys.executable,'-I',str(Path(__file__).with_name('lillo.py'))],env=dict(os.environ, HOME=home),stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    def send(method,**params):
        print(json.dumps(dict(jsonrpc='2.0',id=1,method=method,params=params)),file=proc.stdin,flush=True)
        return json.loads(proc.stdout.readline())['result']
    def run(name='lillo_read',**kw):
        r=send('tools/call',name=name,arguments=kw)
        return None if r.get('isError') else json.loads(r['content'][0]['text'])
    assert send('initialize',protocolVersion='2025-06-18')['serverInfo']['name']=='lillo'
    assert len(send('tools/list')['tools'])==2
    assert len(run('lillo_search')['items'])==2
    assert run('lillo_search',query='hello')['items'][0]['id']==mid
    assert run(kind='meeting',id=mid,offset=6,limit=5)['text']=='world'
    assert run(kind='meeting',id=mid,field='summary')['text']=='## Decisions'
    assert run(kind='dictation',id=did)['text']=='updated'
    assert run(kind='meeting',id='../../secrets') is None
    assert run('delete') is None
    save(h,{'native:'+did:{'removed':True}})
    save(file,dict(meetingID=key,removed=True))
    assert not run('lillo_search')['items']
    assert run(kind='dictation',id=did) is None
    # Connection notes: who connected, never what they read.
    agents = root/'native-mcp/agents'
    def note(name): return agents/(hashlib.sha256(name.casefold().encode()).hexdigest()+'.json')
    assert json.loads(note('Unknown assistant').read_text())['name']=='Unknown assistant'
    send('initialize',clientInfo=dict(name='  My\nLocal\x07 Agent '+'x'*200,version='1'))
    saved = [json.loads(p.read_text()) for p in agents.glob('*.json')]
    long = next(a for a in saved if a['name'].startswith('My Local Agent'))
    assert len(long['name'])<=64 and set(long)=={'name','connected'}
    send('initialize',clientInfo=dict(name='../../escape')); assert note('../../escape').exists()
    for bad in ([], 'text', dict(name=5), None): assert send('initialize',clientInfo=bad)['serverInfo']['name']=='lillo'
    send('initialize',clientInfo=dict(name='local-agent'))
    assert run('lillo_search') is not None
    off = note('local-agent').with_suffix('.off'); off.touch()
    assert run('lillo_search') is None and run(kind='meeting',id=mid) is None
    send('initialize',clientInfo=dict(name='LOCAL-AGENT')); assert run('lillo_search') is None
    off.unlink(); assert run('lillo_search') is not None
    for n in range(70): send('initialize',clientInfo=dict(name='agent %d'%n))
    assert len(list(agents.glob('*.json')))==50 and not list(agents.glob('.note-*'))
    # A folder that cannot be written must not break the assistant.
    agents.chmod(0o500); assert send('initialize',clientInfo=dict(name='local-agent'))['serverInfo']['name']=='lillo'
    assert run('lillo_search') is not None; agents.chmod(0o700)
    proc.stdin.close()
    assert proc.wait(timeout=3)==0
    print('MCP fixture checks passed')
