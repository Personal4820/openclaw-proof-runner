# openclaw/imsgcrawl#77: recreated Messages handle. Archive made by the released v0.3.4 binary,
# merge rejected by v0.3.4, then merged by the PR head (built here). Synthetic data only.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
function Step($t) { Write-Output ""; Write-Output "==== $t" }
$work = Join-Path $env:RUNNER_TEMP 'imsg77'
New-Item -ItemType Directory -Force -Path $work | Out-Null
Get-ChildItem Env: | Where-Object { $_.Name -like 'GITHUB_*' -or $_.Name -like 'RUNNER_*' -or $_.Name -like 'ACTIONS_*' } | ForEach-Object { Remove-Item -LiteralPath ('Env:' + $_.Name) }

Step 'environment'
uname -srm
(Get-Content /etc/os-release | Where-Object { $_ -like 'PRETTY_NAME=*' })
Write-Output "PR head: $(git rev-parse HEAD)"

Step 'Go 1.27.5 from go.dev (sha256 checked against go.dev/dl JSON)'
$tgz = 'go1.27.5.linux-amd64.tar.gz'
$meta = Invoke-RestMethod 'https://go.dev/dl/?mode=json&include=all'
$want = ($meta | ForEach-Object { $_.files } | Where-Object { $_.filename -eq $tgz } | Select-Object -First 1).sha256
if (-not $want) { throw "no checksum for $tgz" }
Invoke-WebRequest "https://go.dev/dl/$tgz" -OutFile (Join-Path $work $tgz)
$got = (Get-FileHash (Join-Path $work $tgz) -Algorithm SHA256).Hash.ToLower()
if ($got -ne $want) { throw "go tarball checksum mismatch" }
tar -C $work -xzf (Join-Path $work $tgz)
$env:PATH = (Join-Path $work 'go/bin') + [IO.Path]::PathSeparator + $env:PATH
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = '-trimpath'
go version

Step 'released v0.3.4 linux_amd64 binary (sha256 checked against the release SHA256SUMS)'
$rel = 'https://github.com/openclaw/imsgcrawl/releases/download/v0.3.4'
$asset = 'imsgcrawl_0.3.4_linux_amd64.tar.gz'
Invoke-WebRequest "$rel/$asset" -OutFile (Join-Path $work $asset)
Invoke-WebRequest "$rel/SHA256SUMS" -OutFile (Join-Path $work 'SHA256SUMS')
$line = Get-Content (Join-Path $work 'SHA256SUMS') | Where-Object { $_ -match [regex]::Escape($asset) + '$' }
$want = ($line -split '\s+')[0].ToLower()
$got = (Get-FileHash (Join-Path $work $asset) -Algorithm SHA256).Hash.ToLower()
Write-Output "$asset sha256 $got (SHA256SUMS: $want)"
if ($got -ne $want) { throw "release checksum mismatch" }
$relDir = Join-Path $work 'rel'
New-Item -ItemType Directory -Force -Path $relDir | Out-Null
tar -C $relDir -xzf (Join-Path $work $asset)
$old = Join-Path $work 'imsgcrawl-v0.3.4-release'
$found = Get-ChildItem -Path $relDir -Recurse -File -Filter 'imsgcrawl' | Select-Object -First 1
Copy-Item $found.FullName $old
chmod +x $old

Step 'build PR head'
$sha = git rev-parse HEAD
$new = Join-Path $work 'imsgcrawl-pr77-head'
go build -ldflags "-X github.com/openclaw/imsgcrawl/internal/cli.version=0.3.4-pr77-$($sha.Substring(0,10))" -o $new ./cmd/imsgcrawl

Step 'PR unit tests (internal/archive, verbose for the handle tests)'
go test -count=1 -run 'TestMergeFollowsRecreatedHandle|TestMergeRejectsRecreatedHandleWithDuplicateArchiveRows|TestMergeRejectsSourceIdentityRemapping|TestRestoreAllowsSourceIdentityRemapping' -v ./internal/archive/ 2>&1 | Select-String -Pattern '^\s*(=== RUN|--- |PASS|FAIL|ok)' | ForEach-Object { $_.Line }
go test -count=1 ./... 2>&1

Step 'CLI proof: v0.3.4 archive, recreated handle, v0.3.4 vs PR head'
$proof = Join-Path $work 'proof_77.py'
Set-Content -LiteralPath $proof -Value @'
#!/usr/bin/env python3
"""openclaw/imsgcrawl#77: recreated handle, archive made by v0.3.4, synced by v0.3.4 then the PR head.

usage: proof_77.py OLD_BINARY NEW_BINARY
All data is synthetic (555-01xx numbers, example.test). Temp paths print as $TMP.
"""
from contextlib import closing
import hashlib, json, os, shutil, sqlite3, subprocess, sys, tempfile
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
# The direct chat and its first message are gone from the source (archive-only from now on);
# msg-direct-2 is reported deleted (tombstone); the group keeps going on the new handle.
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


def say(*a):
    s = " ".join(str(x) for x in a)
    print(s.replace(str(TMP), "$TMP"), flush=True)


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def run(binary, source, archive, *args, check=True):
    argv = [str(binary), "--db", str(source), "--archive", str(archive), "--json", *args]
    r = subprocess.run(argv, text=True, capture_output=True, timeout=60, env={**os.environ, "TZ": "UTC"})
    label = Path(binary).name
    say(f"$ {label} --db source.db --archive {Path(archive).name} --json {' '.join(args)}  -> exit {r.returncode}")
    out = (r.stdout.strip() or r.stderr.strip())
    if r.returncode != 0 or args[:1] == ("sync",):
        say("  " + out.replace("\n", "\n  "))
    if check and r.returncode != 0:
        raise SystemExit("unexpected failure")
    return r


def q(archive, sql, *p):
    with closing(sqlite3.connect(f"file:{archive}?mode=ro", uri=True)) as db:
        return db.execute(sql, p).fetchall()


def events(archive):
    return {r[0]: r for r in q(archive, "select event_key, message_guid, source_rowid, event_type, revision_at, "
                                         "payload_json, revision_data, observed_at, deleted_at, deletion_reason "
                                         "from message_events order by event_key")}


def dump(archive, title):
    say(f"-- {title}")
    say("  handles (source_rowid, service/handle, deleted_at):")
    for r in q(archive, "select source_rowid, service||'/'||handle, deleted_at from handles order by source_rowid"):
        say("   ", r)
    say("  chats (guid, deleted_at, deletion_reason):")
    for r in q(archive, "select guid, deleted_at is not null, deletion_reason from chats order by guid"):
        say("   ", r)
    say("  chat_participants (chat guid, handle_rowid -> service/handle):")
    for r in q(archive, """select c.guid, p.handle_rowid, coalesce(h.service||'/'||h.handle, 'MISSING')
                           from chat_participants p join chats c on c.source_rowid = p.chat_rowid
                           left join handles h on h.source_rowid = p.handle_rowid order by 1, 2"""):
        say("   ", r)
    say("  messages (guid, handle_rowid -> sender, is_from_me, tombstoned, reason):")
    for r in q(archive, """select m.guid, m.handle_rowid,
                           case when m.handle_rowid = 0 then '(me)' else coalesce(h.service||'/'||h.handle,'MISSING') end,
                           m.is_from_me, m.deleted_at is not null, m.deletion_reason
                           from messages m left join handles h on h.source_rowid = m.handle_rowid order by m.guid"""):
        say("   ", r)
    say("  message_events:", q(archive, "select count(*) from message_events")[0][0])


def main():
    global TMP
    old, new = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    TMP = Path(tempfile.mkdtemp(prefix="imsg77-"))
    os.chmod(TMP, 0o700)
    source, archive = TMP / "source.db", TMP / "archive-v034.db"
    with closing(sqlite3.connect(source)) as db, db:
        db.executescript(SCHEMA)
    for b in (old, new):
        r = subprocess.run([str(b), "--version"], text=True, capture_output=True)
        say(f"{b.name} --version: {(r.stdout or r.stderr).strip()}")

    say("\n== 1. archive created by v0.3.4 (two syncs)")
    run(old, source, archive, "sync")
    run(old, source, archive, "sync")
    dump(archive, "archive after v0.3.4")
    ev0 = events(archive)

    say("\n== 2. Messages recreates +15550100/iMessage at unused rowid 7 (old rowid 1 gone from the snapshot)")
    with closing(sqlite3.connect(source)) as db, db:
        db.executescript(RECREATE)
    say("  source handle table:", q(source, "select rowid, service||'/'||id from handle order by rowid"))
    say("  source refs to rowid 1:", q(source, "select (select count(*) from chat_handle_join where handle_id=1),"
                                               " (select count(*) from message where handle_id=1)")[0])
    src_before = sha(source)

    say("\n== 3. v0.3.4 merge on the v0.3.4 archive (expect the old rejection, archive untouched)")
    a_old = TMP / "archive-v034-try.db"
    shutil.copy(archive, a_old)
    h = sha(a_old)
    r = run(old, source, a_old, "sync", check=False)
    assert r.returncode != 0 and "sync --restore" in (r.stdout + r.stderr), "v0.3.4 did not reject"
    say("  archive sha256 unchanged after rejection:", sha(a_old) == h)

    say("\n== 4. PR head merge on a copy of the same v0.3.4 archive, then repeat sync")
    a_new = TMP / "archive-head.db"
    shutil.copy(archive, a_new)
    r1 = json.loads(run(new, source, a_new, "sync").stdout)
    ev_mid = events(a_new)
    rows_mid = q(a_new, "select guid, handle_rowid, deleted_at, deletion_reason from messages order by guid")
    r2 = json.loads(run(new, source, a_new, "sync").stdout)
    assert r1.get("mode") == "merge" and r2.get("mode") == "merge"
    dump(a_new, "archive after head sync x2")

    say("\n== 5. checks")
    checks = []
    def check(name, ok):
        checks.append(ok)
        say(f"  [{'PASS' if ok else 'FAIL'}] {name}")
    hs = q(a_new, "select source_rowid from handles where service='iMessage' and handle='+15550100'")
    check("one archived handle for iMessage/+15550100, now at rowid 7", hs == [(7,)])
    check("no rows left on old handle rowid 1", q(a_new, "select (select count(*) from handles where source_rowid=1)+"
          "(select count(*) from chat_participants where handle_rowid=1)+(select count(*) from messages where handle_rowid=1)")[0][0] == 0)
    check("archive-only chat chat-direct retained, not tombstoned",
          q(a_new, "select deleted_at from chats where guid='chat-direct'") == [(None,)])
    check("archive-only message msg-direct-1 retained, sender now rowid 7",
          q(a_new, "select handle_rowid, deleted_at from messages where guid='msg-direct-1'") == [(7, None)])
    check("msg-direct-2 tombstoned with a reason",
          q(a_new, "select deleted_at is not null, deletion_reason is not null from messages where guid='msg-direct-2'") == [(1, 1)])
    parts = q(a_new, """select c.guid, h.service||'/'||h.handle from chat_participants p join chats c on c.source_rowid=p.chat_rowid
                        join handles h on h.source_rowid=p.handle_rowid order by 1,2""")
    check("participants: direct -> +15550100; group -> +15550100 and +15550133 (no duplicates, none dangling)",
          parts == [("chat-direct", "iMessage/+15550100"), ("chat-group", "iMessage/+15550100"),
                    ("chat-group", "iMessage/+15550133")]
          and q(a_new, "select count(*) from chat_participants p left join handles h on h.source_rowid=p.handle_rowid where h.source_rowid is null")[0][0] == 0)
    senders = dict((g, s) for g, s in q(a_new, """select m.guid, coalesce(h.handle, case when m.handle_rowid=0 then '(me)' end)
                                                   from messages m left join handles h on h.source_rowid=m.handle_rowid"""))
    check("senders: direct-1/group-1/group-3 -> +15550100, group-2 -> +15550133, direct-2 -> me",
          senders == {"msg-direct-1": "+15550100", "msg-group-1": "+15550100", "msg-group-3": "+15550100",
                      "msg-group-2": "+15550133", "msg-direct-2": "(me)"})
    ev1 = events(a_new)
    same = all(k in ev1 and ev1[k] == v for k, v in ev0.items())
    check(f"all {len(ev0)} pre-existing message_events rows unchanged (key, payload_json and every column)", same)
    old_payload_rowids = sorted({json.loads(v[5]).get("handle_rowid") for v in ev0.values()})
    say(f"    pre-existing payload handle_rowid values still: {old_payload_rowids}")
    added = sorted((v[1], v[3], json.loads(v[5]).get("handle_rowid", json.loads(v[5]).get("reason"))) for k, v in ev1.items() if k not in ev0)
    say(f"    new events ({len(added)}): {added}")
    check("repeat head sync succeeds and changes no message_events or message rows",
          ev1 == ev_mid and rows_mid == q(a_new, "select guid, handle_rowid, deleted_at, deletion_reason from messages order by guid"))
    check("source database bytes unchanged by syncs", sha(source) == src_before)

    say("\n== 6. CLI read views on the merged archive")
    for args in (("chats",), ("messages", "--chat", "1"), ("messages", "--chat", "2"), ("search", "synthetic")):
        r = run(new, source, a_new, *args)
        say("  " + r.stdout.strip().replace("\n", "\n  ")[:3000])

    say("\n== 7. guard still rejects when the snapshot still uses the old rowid (head, archive untouched)")
    src2 = TMP / "source-ambiguous.db"
    shutil.copy(source, src2)
    with closing(sqlite3.connect(src2)) as db, db:
        db.execute("insert into message(rowid,guid,handle_id,date,service,is_from_me,text) values "
                   "(6,'msg-stray',1,800000005000000000,'iMessage',0,'synthetic stray')")
        db.execute("insert into chat_message_join values (2,6)")
    a_amb = TMP / "archive-ambiguous.db"
    shutil.copy(archive, a_amb)
    h = sha(a_amb)
    r = run(new, src2, a_amb, "sync", check=False)
    check("head rejects (old rowid 1 still referenced by a snapshot message) and archive sha256 unchanged",
          r.returncode != 0 and "sync --restore" in (r.stdout + r.stderr) and sha(a_amb) == h)

    say(f"\nRESULT: {sum(checks)}/{len(checks)} checks passed")
    shutil.rmtree(TMP)
    sys.exit(0 if all(checks) else 1)


if __name__ == "__main__":
    main()
'@
python3 -I $proof $old $new

Step 'repo synthetic CLI smoke on the PR head binary'
python3 -I scripts/smoke-cli.py $new
Write-Output 'ALL STEPS DONE'
