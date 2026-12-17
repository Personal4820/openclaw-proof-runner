# openclaw/imsgcrawl#77: recreated Messages handle. Archive made by the released v0.3.4 binary,
# merge rejected by v0.3.4, then merged by the PR head (built here). Synthetic data only.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
function Step($t) { Write-Output ''; Write-Output ('==== ' + $t) }
$work = Join-Path $env:RUNNER_TEMP 'imsg77'
New-Item -ItemType Directory -Force -Path $work | Out-Null
Get-ChildItem Env: | Where-Object { $_.Name -like 'GITHUB_*' -or $_.Name -like 'RUNNER_*' -or $_.Name -like 'ACTIONS_*' } | ForEach-Object { Remove-Item -LiteralPath ('Env:' + $_.Name) }

Step 'environment'
uname -srm
$sha = (git rev-parse HEAD).Trim()
Write-Output ('PR head: ' + $sha)

Step 'Go 1.27.5 from go.dev (sha256 checked against go.dev/dl JSON)'
$tgz = 'go1.27.5.linux-amd64.tar.gz'
$meta = Invoke-RestMethod 'https://go.dev/dl/?mode=json&include=all'
$want = ($meta | ForEach-Object { $_.files } | Where-Object { $_.filename -eq $tgz } | Select-Object -First 1).sha256
if (-not $want) { throw ('no checksum for ' + $tgz) }
Invoke-WebRequest ('https://go.dev/dl/' + $tgz) -OutFile (Join-Path $work $tgz)
$got = (Get-FileHash (Join-Path $work $tgz) -Algorithm SHA256).Hash.ToLower()
if ($got -ne $want) { throw 'go tarball checksum mismatch' }
tar -C $work -xzf (Join-Path $work $tgz)
$env:PATH = (Join-Path $work 'go/bin') + [IO.Path]::PathSeparator + $env:PATH
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = '-trimpath'
$gover = (go version).Trim()
Write-Output $gover

Step 'released v0.3.4 linux_amd64 binary (sha256 checked against the release SHA256SUMS)'
$rel = 'https://github.com/openclaw/imsgcrawl/releases/download/v0.3.4'
$asset = 'imsgcrawl_0.3.4_linux_amd64.tar.gz'
Invoke-WebRequest ($rel + '/' + $asset) -OutFile (Join-Path $work $asset)
Invoke-WebRequest ($rel + '/SHA256SUMS') -OutFile (Join-Path $work 'SHA256SUMS')
$line = Get-Content (Join-Path $work 'SHA256SUMS') | Where-Object { $_.EndsWith($asset) }
$relsum = ($line -split '\s+')[0].ToLower()
$got = (Get-FileHash (Join-Path $work $asset) -Algorithm SHA256).Hash.ToLower()
Write-Output ($asset + ' sha256 ' + $got + ' / SHA256SUMS ' + $relsum)
if ($got -ne $relsum) { throw 'release checksum mismatch' }
$relDir = Join-Path $work 'rel'
New-Item -ItemType Directory -Force -Path $relDir | Out-Null
tar -C $relDir -xzf (Join-Path $work $asset)
$old = Join-Path $work 'imsgcrawl-v0.3.4-release'
$found = Get-ChildItem -Path $relDir -Recurse -File -Filter 'imsgcrawl' | Select-Object -First 1
Copy-Item $found.FullName $old
chmod +x $old

Step 'build PR head'
$new = Join-Path $work 'imsgcrawl-pr77-head'
go build -ldflags ('-X github.com/openclaw/imsgcrawl/internal/cli.version=0.3.4-pr77-' + $sha.Substring(0, 10)) -o $new ./cmd/imsgcrawl

$PSNativeCommandUseErrorActionPreference = $false
Step 'PR handle tests (internal/archive, verbose)'
$out = go test -count=1 -run 'TestMergeFollowsRecreatedHandle|TestMergeRejectsRecreatedHandleWithDuplicateArchiveRows|TestMergeRejectsSourceIdentityRemapping|TestRestoreAllowsSourceIdentityRemapping' -v ./internal/archive/ 2>&1
$rc = $LASTEXITCODE
$out | Where-Object { $_ -match '^\s*--- (PASS|FAIL)' }
$np = @($out | Where-Object { $_ -match '^\s*--- PASS' }).Count
$nf = @($out | Where-Object { $_ -match '^\s*--- FAIL' }).Count
Write-Output ('handle tests: ' + $np + ' passed, ' + $nf + ' failed, go test exit ' + $rc)
if ($rc -ne 0) { $out; throw 'handle tests failed' }

Step 'go test ./... (whole module)'
$out = go test -count=1 ./... 2>&1
$rc = $LASTEXITCODE
$out
$nok = @($out | Where-Object { $_ -match '^ok\s' }).Count
$nbad = @($out | Where-Object { $_ -match '^(FAIL|---)' }).Count
Write-Output ('go test ./...: ' + $nok + ' packages passed, ' + $nbad + ' failed lines, exit ' + $rc)
if ($rc -ne 0) { throw 'go test failed' }

Step 'repo synthetic CLI smoke (scripts/smoke-cli.py) on the PR head binary'
python3 -I scripts/smoke-cli.py $new
$rc = $LASTEXITCODE
Write-Output ('repo smoke-cli.py on head binary: exit ' + $rc)
if ($rc -ne 0) { throw 'smoke failed' }

Step 'CLI proof: v0.3.4 archive, recreated handle, v0.3.4 vs PR head'
$env:IMSG77_INFO = 'PR head ' + $sha + ' built with ' + $gover + '; release ' + $asset + ' sha256 ' + $got.Substring(0, 16) + ' matches SHA256SUMS'
$proof = Join-Path $work 'proof_77.py'
Set-Content -LiteralPath $proof -Value @'
#!/usr/bin/env python3
"""openclaw/imsgcrawl#77: recreated handle, archive made by v0.3.4, synced by v0.3.4 then the PR head.

usage: proof_77.py OLD_BINARY NEW_BINARY
All data is synthetic (555-01xx numbers). Temp paths print as $TMP. Detail first, compact SUMMARY last.
"""
from contextlib import closing
import hashlib, json, os, platform, shutil, sqlite3, subprocess, sys, tempfile
from pathlib import Path

SCHEMA = """
create table handle (rowid integer primary key, id text not null, service text not null, uncanonicalized_id text);
create table chat (rowid integer primary key, guid text not null, display_name text, chat_identifier text,
  service_name text, room_name text, is_archived integer);
create table chat_handle_join (chat_id integer, handle_id integer);
create table message (rowid integer primary key, guid text not null, handle_id integer, date integer,
  service text, is_from_me integer, text text, attributedBody blob, date_edited integer default 0,
  date_retracted integer default 0, message_summary_info blob);
create table chat_message_join (chat_id integer, message_id integer);
create table message_attachment_join (message_id integer, attachment_id integer);
create table sync_deleted_messages (guid text);
create table sync_deleted_chats (guid text);
insert into handle values (1,'+15550100','iMessage',''), (2,'+15550111','SMS',''), (3,'+15550133','iMessage','');
insert into chat values (1,'chat-direct','','+15550100','iMessage','',0),
  (2,'chat-group','Synthetic Group','chat-group-id','iMessage','',0);
insert into chat_handle_join values (1,1), (2,1), (2,3);
insert into message(rowid,guid,handle_id,date,service,is_from_me,text) values
  (1,'msg-direct-1',1,800000000000000000,'iMessage',0,'synthetic direct hello'),
  (2,'msg-direct-2',0,800000001000000000,'iMessage',1,'synthetic direct reply'),
  (3,'msg-group-1',1,800000002000000000,'iMessage',0,'synthetic group hello'),
  (4,'msg-group-2',3,800000003000000000,'iMessage',0,'synthetic group note');
insert into chat_message_join values (1,1),(1,2),(2,3),(2,4);
"""

# Messages deletes handle 1 and recreates the same service/address at unused rowid 7.
# The direct chat and its first message leave the source (archive-only from now on);
# msg-direct-2 is reported deleted (tombstone); the group continues on the new handle.
RECREATE = """
delete from handle where rowid = 1;
insert into handle values (7,'+15550100','iMessage','');
delete from chat_handle_join where chat_id = 1;
delete from chat_message_join where chat_id = 1;
delete from chat where rowid = 1;
delete from message where rowid in (1,2);
insert into sync_deleted_messages values ('msg-direct-2');
update chat_handle_join set handle_id = 7 where handle_id = 1;
update message set handle_id = 7 where handle_id = 1;
insert into message(rowid,guid,handle_id,date,service,is_from_me,text) values
  (5,'msg-group-3',7,800000004000000000,'iMessage',0,'synthetic group after recreate');
insert into chat_message_join values (2,5);
"""

TMP = None
SUMMARY = []


def clean(s):
    return str(s).replace(str(TMP), "$TMP")


def say(*a):
    print(clean(" ".join(str(x) for x in a)), flush=True)


def summ(*a):
    SUMMARY.append(clean(" ".join(str(x) for x in a)))


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def run(binary, source, archive, *args, check=True):
    argv = [str(binary), "--db", str(source), "--archive", str(archive), "--json", *args]
    r = subprocess.run(argv, text=True, capture_output=True, timeout=60, env={**os.environ, "TZ": "UTC"})
    cmd = f"{Path(binary).name} --db {Path(source).name} --archive {Path(archive).name} --json {' '.join(args)}"
    out = (r.stdout.strip() or r.stderr.strip())
    say(f"$ {cmd}  -> exit {r.returncode}")
    say("  " + out.replace("\n", "\n  ")[:4000])
    if check and r.returncode != 0:
        raise SystemExit("unexpected failure: " + cmd)
    return r, cmd, out


def q(archive, sql, *p):
    with closing(sqlite3.connect(f"file:{archive}?mode=ro", uri=True)) as db:
        return db.execute(sql, p).fetchall()


def events(archive):
    return {r[0]: r for r in q(archive, "select event_key, message_guid, source_rowid, event_type, revision_at, "
                                         "payload_json, revision_data, observed_at, deleted_at, deletion_reason "
                                         "from message_events order by event_key")}


def tables(archive):
    hs = q(archive, "select source_rowid, service||'/'||handle from handles order by source_rowid")
    ch = q(archive, "select guid, case when deleted_at is null then 'kept' else 'tombstoned' end from chats order by guid")
    pa = q(archive, """select c.guid, p.handle_rowid, coalesce(h.handle, 'MISSING')
                       from chat_participants p join chats c on c.source_rowid = p.chat_rowid
                       left join handles h on h.source_rowid = p.handle_rowid order by 1, 2, 3""")
    ms = q(archive, """select m.guid, m.handle_rowid,
                       case when m.handle_rowid = 0 then 'me' else coalesce(h.handle,'MISSING') end,
                       case when m.deleted_at is null then 'kept' else 'tombstoned:'||coalesce(m.deletion_reason,'?') end
                       from messages m left join handles h on h.source_rowid = m.handle_rowid order by m.guid""")
    return [
        "  handles      " + "; ".join(f"{r}={h}" for r, h in hs),
        "  chats        " + "; ".join(f"{g} {s}" for g, s in ch),
        "  participants " + "; ".join(f"{g}->{r}({h})" for g, r, h in pa),
        "  messages     " + "; ".join(f"{g} sender {r}({h}) {s}" for g, r, h, s in ms),
        f"  message_events {q(archive, 'select count(*) from message_events')[0][0]}",
    ]


def main():
    global TMP
    old, new = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    TMP = Path(tempfile.mkdtemp(prefix="imsg77-"))
    os.chmod(TMP, 0o700)
    source, archive = TMP / "source.db", TMP / "archive-v034.db"
    with closing(sqlite3.connect(source)) as db, db:
        db.executescript(SCHEMA)

    osname = platform.freedesktop_os_release().get("PRETTY_NAME", "?") if hasattr(platform, "freedesktop_os_release") else "?"
    summ(f"host: {osname}, {platform.system()} {platform.release()} {platform.machine()}")
    summ("info:", os.environ.get("IMSG77_INFO", "?"))
    for b in (old, new):
        r = subprocess.run([str(b), "--version"], text=True, capture_output=True)
        summ(f"{b.name} --version -> {(r.stdout or r.stderr).strip()}")

    say("== 1. archive created by v0.3.4 (two syncs)")
    run(old, source, archive, "sync")
    run(old, source, archive, "sync")
    before_tables = tables(archive)
    for ln in before_tables:
        say(ln)
    ev0 = events(archive)

    say("== 2. Messages recreates iMessage/+15550100 at unused rowid 7; rowid 1 gone from the snapshot")
    with closing(sqlite3.connect(source)) as db, db:
        db.executescript(RECREATE)
    say("  source handles:", q(source, "select rowid, service||'/'||id from handle order by rowid"))
    src_before = sha(source)

    say("== 3. v0.3.4 merge on a copy of the v0.3.4 archive")
    a_old = TMP / "archive-v034-copy.db"
    shutil.copy(archive, a_old)
    h = sha(a_old)
    r, cmd3, out3 = run(old, source, a_old, "sync", check=False)
    old_rejects = r.returncode != 0 and "also exists at rowid 1 instead of only rowid 7" in out3
    old_unchanged = sha(a_old) == h

    say("== 4. PR head merge on another copy of the same v0.3.4 archive, then a repeat sync")
    a_new = TMP / "archive-head.db"
    shutil.copy(archive, a_new)
    r1, cmd4, out4 = run(new, source, a_new, "sync")
    ev_mid = events(a_new)
    rows_mid = q(a_new, "select * from messages order by guid")
    parts_mid = q(a_new, "select * from chat_participants order by 1, 2")
    r2, _, out5 = run(new, source, a_new, "sync")
    j1, j2 = json.loads(out4), json.loads(out5)
    after_tables = tables(a_new)
    for ln in after_tables:
        say(ln)

    say("== 5. CLI read views on the merged archive (projection)")
    _, _, out = run(new, source, a_new, "chats")
    chats_view = [(c.get("guid") or c.get("chat_id"), c.get("message_count"), c.get("participant_handles") or c.get("chat_participant_handles"))
                  for c in json.loads(out).get("items", [])]
    views = {}
    for chat in ("1", "2"):
        _, _, out = run(new, source, a_new, "messages", "--chat", chat, "--asc")
        views[chat] = [(m.get("guid"), "me" if m.get("from_me") else m.get("sender_handle")) for m in json.loads(out).get("items", [])]

    checks = []

    def check(name, ok):
        checks.append(ok)
        summ(f"  [{'PASS' if ok else 'FAIL'}] {name}")

    ev1 = events(a_new)
    added = sorted((v[1], v[3], json.loads(v[5]).get("handle_rowid")) for k, v in ev1.items() if k not in ev0)

    summ("")
    summ("v0.3.4 archive (2 syncs by the release binary):")
    SUMMARY.extend(before_tables)
    summ("source after recreate: handles 2=+15550111 3=+15550133 7=+15550100 (rowid 1 deleted); chat-direct, msg-direct-1/2 gone; msg-direct-2 in sync_deleted_messages")
    summ(f"$ {cmd3} -> exit {r.returncode}")
    summ("  " + out3.splitlines()[-1][:300] if out3 else "  (no output)")
    summ(f"$ {cmd4} -> exit {r1.returncode}, mode={j1.get('mode')}; repeat -> exit {r2.returncode}, mode={j2.get('mode')}")
    summ("archive after head sync x2:")
    SUMMARY.extend(after_tables)
    summ(f"  new events: {added}")
    summ(f"  CLI chats: {chats_view}")
    summ(f"  CLI messages chat 1: {views['1']}; chat 2: {views['2']}")
    summ("checks:")
    check("v0.3.4 rejects the merge with the handle-identity error; its archive copy is byte-identical afterwards",
          old_rejects and old_unchanged)
    check("head: both syncs exit 0 in merge mode", j1.get("mode") == "merge" and j2.get("mode") == "merge")
    check("one archived handle for iMessage/+15550100, now at rowid 7; nothing left on rowid 1",
          q(a_new, "select source_rowid from handles where service='iMessage' and handle='+15550100'") == [(7,)]
          and q(a_new, "select (select count(*) from handles where source_rowid=1)+(select count(*) from chat_participants "
                       "where handle_rowid=1)+(select count(*) from messages where handle_rowid=1)")[0][0] == 0)
    check("archive-only chat chat-direct and message msg-direct-1 kept (not tombstoned), sender now rowid 7",
          q(a_new, "select deleted_at from chats where guid='chat-direct'") == [(None,)]
          and q(a_new, "select handle_rowid, deleted_at from messages where guid='msg-direct-1'") == [(7, None)])
    check("msg-direct-2 tombstoned with a deletion reason",
          q(a_new, "select deleted_at is not null and deletion_reason is not null from messages where guid='msg-direct-2'") == [(1,)])
    parts = q(a_new, """select c.guid, h.handle from chat_participants p join chats c on c.source_rowid=p.chat_rowid
                        join handles h on h.source_rowid=p.handle_rowid order by 1,2""")
    check("participants: chat-direct {+15550100}, chat-group {+15550100, +15550133}; no duplicate or dangling rows",
          parts == [("chat-direct", "+15550100"), ("chat-group", "+15550100"), ("chat-group", "+15550133")]
          and q(a_new, "select count(*) from chat_participants")[0][0] == 3)
    senders = dict((g, s) for g, s in q(a_new, """select m.guid, case when m.handle_rowid=0 then 'me' else h.handle end
                                                   from messages m left join handles h on h.source_rowid=m.handle_rowid"""))
    check("senders: direct-1, group-1, group-3 = +15550100; group-2 = +15550133; direct-2 = me",
          senders == {"msg-direct-1": "+15550100", "msg-group-1": "+15550100", "msg-group-3": "+15550100",
                      "msg-group-2": "+15550133", "msg-direct-2": "me"}
          and views["2"] == [("msg-group-1", "+15550100"), ("msg-group-2", "+15550133"), ("msg-group-3", "+15550100")])
    old_ids = sorted({json.loads(v[5]).get("handle_rowid") for v in ev0.values()})
    check(f"all {len(ev0)} pre-existing message_events rows identical in every column (keys and payload_json; "
          f"payload handle_rowid values still {old_ids})", all(ev1.get(k) == v for k, v in ev0.items()))
    check("repeat head sync changed no message, participant or event row",
          ev1 == ev_mid and rows_mid == q(a_new, "select * from messages order by guid")
          and parts_mid == q(a_new, "select * from chat_participants order by 1, 2"))
    check("source database bytes unchanged by all syncs", sha(source) == src_before)

    say("== 6. guard still refuses when the snapshot still uses old rowid 1 (same source path, head)")
    with closing(sqlite3.connect(source)) as db, db:
        db.execute("insert into message(rowid,guid,handle_id,date,service,is_from_me,text) values "
                   "(6,'msg-stray',1,800000005000000000,'iMessage',0,'synthetic stray')")
        db.execute("insert into chat_message_join values (2,6)")
    a_amb = TMP / "archive-v034-copy2.db"
    shutil.copy(archive, a_amb)
    h = sha(a_amb)
    r, cmd6, out6 = run(new, source, a_amb, "sync", check=False)
    summ(f"$ (snapshot message still on rowid 1) {cmd6} -> exit {r.returncode}")
    summ("  " + (out6.splitlines()[-1][:300] if out6 else "(no output)"))
    check("head refuses with the same handle-identity error; archive copy byte-identical",
          r.returncode != 0 and "also exists at rowid 1 instead of only rowid 7" in out6 and sha(a_amb) == h)

    summ(f"RESULT: {sum(checks)}/{len(checks)} checks passed")
    print("\n==== SUMMARY", flush=True)
    for ln in SUMMARY:
        print(ln, flush=True)
    shutil.rmtree(TMP)
    sys.exit(0 if all(checks) else 1)


if __name__ == "__main__":
    main()
'@
python3 -I $proof $old $new
$rc = $LASTEXITCODE
Write-Output ('ALL STEPS DONE, proof script exit ' + $rc)
exit $rc
