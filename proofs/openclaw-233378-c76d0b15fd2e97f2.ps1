# openclaw/openclaw#233378 (accept): the PR's iroh-node.yml through nektos/act, publish=false. No secrets, no npm publish.
if (-not $IsLinux -or $env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_WORKFLOW -ne 'proof') { exit 2 }
if ((git rev-parse HEAD).Trim() -ne 'da0afc6622131596fd265509e6c67d12c3527d53') { exit 3 }
$driver = Join-Path $env:RUNNER_TEMP 'driver-233378.sh'
[IO.File]::WriteAllText($driver, @'
#!/usr/bin/env bash
# openclaw/openclaw#233378: runs the PR's own .github/workflows/iroh-node.yml with nektos/act in self-hosted mode,
# publish=false, on this throwaway GitHub-hosted ubuntu-24.04 machine. CASE=reject deletes the webpki-roots exception.
set -uo pipefail
CASE=$1; SRC=$PWD; T=$RUNNER_TEMP/oc233378; mkdir -p "$T/bin" "$T/art" "$PROOF_OUT"
WF=.github/workflows/iroh-node.yml; DENY=crates/openclaw-iroh-node/deny.toml
SUM=$T/summary.txt; : > "$SUM"; BAD=0
say() { printf '%s\n' "$*" | tee -a "$SUM"; }
check() { local what=$1; shift; if "$@" >/dev/null 2>&1; then say "ok    $what"; else say "WRONG $what"; BAD=1; fi; }
finish() { echo; echo "===== SUMMARY ($CASE) ====="; cat "$SUM"; [ $BAD = 0 ] && echo "VERDICT $CASE: as expected" || echo "VERDICT $CASE: NOT as expected"; exit 0; }

say "head $(git rev-parse HEAD), $(. /etc/os-release; echo "$PRETTY_NAME"), $(nproc) CPUs, workflow blob $(git hash-object $WF | cut -c1-11)"
curl -fsSL https://github.com/nektos/act/releases/download/v0.2.99/act_Linux_x86_64.tar.gz -o "$T/act.tgz"
echo "244abf6b011257ae959be907d618a8243863991020190c9107e151b545e32cdd  $T/act.tgz" | sha256sum --check || { say "WRONG act checksum"; BAD=1; finish; }
tar -xzf "$T/act.tgz" -C "$T/bin" act; say "$("$T/bin/act" --version), self-hosted mode, publish=false"

# act 0.2.99's artifact server predates upload-artifact v7 / download-artifact v8 (nektos/act#6114). This shim only
# drops the unknown mime_type field, restores the stripped base64 padding and labels downloads as zip.
cat > "$T/shim.mjs" <<'JS'
import http from "node:http";
http.createServer((req, res) => {
  const chunks = [];
  req.on("data", (c) => chunks.push(c)).on("end", () => {
    let body = Buffer.concat(chunks);
    const headers = { ...req.headers };
    if (req.url.includes("/twirp/") && (headers["content-type"] ?? "").includes("json")) {
      const o = JSON.parse(body.toString()); delete o.mimeType; delete o.mime_type;
      body = Buffer.from(JSON.stringify(o));
    }
    delete headers["transfer-encoding"]; headers["content-length"] = String(body.length);
    const url = req.url.replace(/([?&]sig=)([^&]*)/, (_, k, v) => {
      const s = decodeURIComponent(v).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
      return k + encodeURIComponent(s.padEnd(Math.ceil(s.length / 4) * 4, "="));
    });
    const up = http.request({ host: "127.0.0.1", port: 34567, method: req.method, path: url, headers }, (r) => {
      const h = { ...r.headers };
      if (url.includes("/DownloadArtifact")) h["content-type"] = "application/zip";
      res.writeHead(r.statusCode, h); r.pipe(res);
    });
    up.on("error", (e) => { res.writeHead(502); res.end(String(e.code)); });
    up.end(body);
  });
}).listen(34568, "127.0.0.1");
JS
node "$T/shim.mjs" & SHIM=$!; trap 'kill $SHIM 2>/dev/null' EXIT; sleep 1

# act --verbose prints multi-line debug dumps; keep only its normal prefixed lines.
vis() { grep -E '^(\[|Error|time=)' "$1" | grep -v 'DEBUG\|level=debug'; }
run_act() { # <dir> <log> <minutes> <act args...>
  local dir=$1 log=$2 min=$3; shift 3
  (cd "$dir" && env -i HOME="$HOME" PATH="$PATH" USER="${USER:-runner}" LANG=C.UTF-8 ACTIONS_RUNTIME_URL=http://127.0.0.1:34568/ \
    timeout "${min}m" "$T/bin/act" workflow_dispatch -P ubuntu-24.04=-self-hosted --no-cache-server \
    --artifact-server-path "$T/art" --verbose "$@") > "$log" 2>&1
  local rc=$?; vis "$log"; return $rc
}

# Round trip through the same pinned artifact actions first, so a tool gap cannot look like a workflow result.
RT=$T/rt; mkdir -p "$RT/.github/workflows"
UP=$(grep -m1 -o 'actions/upload-artifact@[0-9a-f]*' $WF); DOWN=$(grep -m1 -o 'actions/download-artifact@[0-9a-f]*' $WF)
cat > "$RT/.github/workflows/rt.yml" <<Y
on: workflow_dispatch
jobs:
  up:
    runs-on: ubuntu-24.04
    steps:
      - run: mkdir -p d e && echo hello > d/a.node && echo hello > e/b.node
      - uses: $UP
        with: { name: rt-one, path: d/*.node, retention-days: 7, if-no-files-found: error }
      - uses: $UP
        with: { name: rt-two, path: e/*.node, retention-days: 7, if-no-files-found: error }
  down:
    needs: up
    runs-on: ubuntu-24.04
    steps:
      - uses: $DOWN
        with: { pattern: rt-*, path: got }
      - run: find got -type f && grep hello got/rt-one/a.node && grep hello got/rt-two/b.node
Y
(cd "$RT" && git init -q -b main . && git remote add origin https://github.com/openclaw/openclaw.git && git add -A && git -c user.name=x -c user.email=x@users.noreply.github.com commit -qm rt)
echo "::group::artifact round trip"; run_act "$RT" "$PROOF_OUT/act-roundtrip.log" 4; rc=$?; echo "::endgroup::"
say "artifact round trip through act: rc=$rc"
[ $rc = 0 ] || { BAD=1; grep -i 'error\|unauthor\|fail' "$PROOF_OUT/act-roundtrip.log" | tail -12 | cut -c1-300 | tee -a "$SUM"; finish; }
rm -rf "$T/art"; mkdir -p "$T/art/1"

git checkout -q -b proof
if [ "$CASE" = reject ]; then
  sed -i '/crate = "webpki-roots"/d' $DENY
  say "only change: $(git diff --numstat | tr '\t' ' ') ($(git diff -U0 | grep '^-  ' | tr -s ' ')), blob $(git hash-object $DENY | cut -c1-11)"
else
  say "tree unchanged: $(git status --porcelain | wc -l) modified files; deny.toml blob $(git hash-object $DENY | cut -c1-11)"
  # napi artifacts refuses a missing target, so the five this machine cannot build get labelled text files.
  python3 - "$T/art/1" <<'PY'
import sys, pathlib, zipfile
abi = {"aarch64-unknown-linux-gnu":"linux-arm64-gnu","aarch64-unknown-linux-musl":"linux-arm64-musl","aarch64-apple-darwin":"darwin-arm64","x86_64-apple-darwin":"darwin-x64","x86_64-pc-windows-msvc":"win32-x64-msvc"}
for t, a in abi.items():
    d = pathlib.Path(sys.argv[1], f"iroh-node-{t}"); d.mkdir()
    with zipfile.ZipFile(d / f"iroh-node-{t}.zip", "w") as z:
        z.writestr(f"iroh-node.{a}.node", f"stand-in for {t}, not a binding\n")
PY
  say "stand-ins (text files): $(ls "$T/art/1" | sed 's/iroh-node-//' | tr '\n' ' ')"
fi
LOG=$PROOF_OUT/act-$CASE.log; t0=$SECONDS
run_act "$SRC" "$LOG" 25 -W $WF --input publish=false --matrix target:x86_64-unknown-linux-gnu --matrix target:x86_64-unknown-linux-musl
rc=$?; say "act rc=$rc after $((SECONDS - t0)) s"
sed -i 's/\x1b\[[0-9;]*m//g' "$LOG"  # cargo-deny and act color single words
clean() { sed 's/\x1b\[[0-9;]*m//g; s/^\[iroh Node binding\///; s/ *\] */] /' | tr -s ' ' | cut -c1-230; }
vis "$LOG" | grep -E 'cargo-deny-0.22.3.*OK|error\[rejected\]|webpki-roots v|licenses (ok|FAILED)|CDLA' | clean | awk '!s[$0]++' | head -12 | tee -a "$SUM"
vis "$LOG" | grep -E 'Failure - |exitcode|exit status|Job (succeeded|failed)' | clean | awk '!s[$0]++' | head -10 | tee -a "$SUM"
say "act lines that name pack: $(grep -a -c -E '/pack *\]|job .pack' "$LOG")"
grep -a -i -E "skipping job|job 'pack'|^Error" "$LOG" | clean | awk '!s[$0]++' | head -6 | tee -a "$SUM"
steps() { vis "$LOG" | grep -F "$1" | grep -c "Run Main"; }
say "steps started: gnu=$(steps x86_64-unknown-linux-gnu) musl=$(steps x86_64-unknown-linux-musl) pack=$(steps '/pack') publish=$(steps '/publish')"
say "artifacts stored: $(ls "$T/art/1" | tr '\n' ' ')"
PKG=$T/art/1/iroh-node-npm-packages/iroh-node-npm-packages.zip
if [ "$CASE" = reject ]; then
  check "act exits non-zero" test $rc -ne 0
  check "license step rejects webpki-roots" grep -q 'licenses FAILED' "$LOG"
  check "musl build succeeded, so only the license step can hold pack back" test -e "$T/art/1/iroh-node-x86_64-unknown-linux-musl"
  check "no gnu binding uploaded" test ! -e "$T/art/1/iroh-node-x86_64-unknown-linux-gnu"
  check "pack started no step and stored no tarballs" test "$(steps '/pack')" = 0 -a ! -e "$PKG"
else
  check "act exits 0" test $rc -eq 0
  check "archive checksum OK" grep -q 'cargo-deny-0.22.3-x86_64-unknown-linux-musl.tar.gz: OK' "$LOG"
  check "licenses ok" grep -q 'licenses ok' "$LOG"
  check "publish started no step" test "$(steps '/publish')" = 0
  check "pack stored tarballs" test -s "$PKG"
  if [ -s "$PKG" ]; then
    mkdir -p "$T/pk"; unzip -q -o "$PKG" -d "$T/pk"
    for f in "$T"/pk/*.tgz; do say "$(basename "$f") $(stat -c %s "$f") B: $(tar -tvzf "$f" | awk '{sub("package/","",$6); printf "%s(%s) ", $6, $3}')"; done
  fi
fi
finish
'@)
bash $driver accept
exit $LASTEXITCODE
