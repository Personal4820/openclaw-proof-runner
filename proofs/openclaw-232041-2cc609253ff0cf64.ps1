# Native Windows long-path SQLite backup proof, openclaw/openclaw#232041. Public fixtures only.
# Runs the CLI from source with only the production line reverted, then at the PR head.
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_WORKFLOW -ne 'proof') { exit 2 }
$Head = 'da8e720e556ad19cd7ef8e16b617e0e73fc57cd7'
if ((git rev-parse HEAD).Trim() -ne $Head) { exit 3 }
$ErrorActionPreference = 'Continue'
pnpm install --frozen-lockfile --ignore-scripts *> $null
$rc = $LASTEXITCODE
Write-Output "frozen install exit $rc"
if ($rc -ne 0) { exit 5 }
node scripts/prepare-protocol-validators.mjs *> $null
$rc = $LASTEXITCODE
Write-Output "prepare validators exit $rc"
if ($rc -ne 0) { exit 6 }
$driver = Join-Path $env:RUNNER_TEMP 'drive-232041.mjs'
@'
// Native Windows proof for openclaw/openclaw#232041. Public fixtures only. cwd = upstream checkout.
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { pathToFileURL } from "node:url";

const win = process.platform === "win32";
const SRC = "src/config/sessions/session-cold-storage-backup.ts";
const FIXED = `fs.mkdtemp(
      path.toNamespacedPath(path.join(stagingRoot, ".trajectory-backup-")),
    );`;
const PLAIN = `fs.mkdtemp(path.join(stagingRoot, ".trajectory-backup-"));`;
const SESSION = "proof-log-only-session";
const LPE = "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\FileSystem";
const summary = [];
const say = (line) => { summary.push(line); console.log(line); };
const t0 = Date.now();
const note = (line) => console.log(`  .. ${Math.round((Date.now() - t0) / 1000)}s ${line}`);

const run = (cmd, args, env, timeout = 240_000) =>
  spawnSync(cmd, args, { env, encoding: "utf8", timeout, maxBuffer: 1 << 26, windowsHide: true });
const pwsh = (script) => {
  const r = run("pwsh", ["-NoProfile", "-NonInteractive", "-Command", script], process.env);
  if (r.status !== 0) throw new Error("pwsh failed: " + r.stderr.slice(0, 200));
  return r.stdout.trim();
};
const readLpe = () => (win ? pwsh(`(Get-ItemProperty '${LPE}').LongPathsEnabled`) : "n/a");
const setLpe = (v) => win && pwsh(`Set-ItemProperty '${LPE}' -Name LongPathsEnabled -Value ${v} -Type DWord`);

const base = win ? process.env.LOCALAPPDATA : os.tmpdir();
const root = path.join(base, "oc232041");
if (fs.existsSync(root)) throw new Error("fixture root exists");
fs.mkdirSync(root, { mode: 0o700 });
const redact = (s) => String(s ?? "").replaceAll("\\\\?\\", "<NS>").replaceAll(root, "<root>")
  .replaceAll(os.homedir(), "<home>").replace(/long-[long-]*d(?=[\\/])/g, "<pad>");

const envFor = (side) => {
  const keep = ["PATH", "Path", "SystemRoot", "ComSpec", "PATHEXT", "SystemDrive", "WINDIR", "windir",
    "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE", "ProgramFiles", "ProgramData", "PSModulePath", "USERNAME", "USERDOMAIN"];
  const env = Object.fromEntries(keep.filter((k) => process.env[k]).map((k) => [k, process.env[k]]));
  const home = path.join(root, side);
  for (const d of ["", "state", "local", "roaming", "tmp"]) fs.mkdirSync(path.join(home, d), { recursive: true, mode: 0o700 });
  return Object.assign(env, {
    HOME: home, USERPROFILE: home, TEMP: path.join(home, "tmp"), TMP: path.join(home, "tmp"), TMPDIR: path.join(home, "tmp"),
    LOCALAPPDATA: path.join(home, "local"), APPDATA: path.join(home, "roaming"),
    OPENCLAW_STATE_DIR: path.join(home, "state"), OPENCLAW_CONFIG_PATH: path.join(home, "state", "openclaw.json"),
    OPENCLAW_NO_RESPAWN: "1", OPENCLAW_TEST_DISABLE_UPDATE_CHECK: "1", NO_COLOR: "1",
  });
};
const NODE = ["--import", "./scripts/tsx.mjs"];

function setSide(side) {
  const now = fs.readFileSync(SRC, "utf8").replaceAll("\r\n", "\n");
  const want = side === "head" ? now.replace(PLAIN, FIXED) : now.replace(FIXED, PLAIN);
  if (!want.includes(side === "head" ? FIXED : PLAIN)) throw new Error("production line not found");
  if (want !== now) fs.writeFileSync(SRC, want);
  const changed = run("git", ["diff", "--numstat"], process.env).stdout.trim().replace(/\s+/g, " ");
  say(`[${side}] git diff vs PR head: ${changed || "none"}`);
  if ((side === "head") !== (changed === "")) throw new Error("unexpected tree");
}

function seed(side, env) {
  const db = path.join(env.OPENCLAW_STATE_DIR, "agents", "main", "agent", "openclaw-agent.sqlite");
  fs.writeFileSync(env.OPENCLAW_CONFIG_PATH, JSON.stringify({ update: { checkOnStart: false }, plugins: { enabled: false } }));
  const js = `
import { withOpenClawAgentDatabaseAsync } from "./src/state/openclaw-agent-db.ts";
import { createPrivateSqliteDirectory } from "./src/infra/sqlite-private-directory.ts";
import { trajectoryLogPath } from "./src/trajectory/runtime-log.ts";
import fs from "node:fs"; import path from "node:path";
const db = ${JSON.stringify(db)};
await createPrivateSqliteDirectory(${JSON.stringify(path.join(root, side, "p"))});
await withOpenClawAgentDatabaseAsync({ agentId: "main", path: db }, (d) => {
  d.db.prepare("INSERT INTO session_nodes (session_key, current_session_id, updated_at, entry_json, archived_at) VALUES (?, ?, 1, ?, NULL)").run("agent:main:proof", "${SESSION}", "{}");
  d.db.prepare("INSERT INTO session_windows (session_id, session_key, created_at, updated_at) VALUES (?, ?, 1, 1)").run("${SESSION}", "agent:main:proof");
});
const log = trajectoryLogPath(db, "${SESSION}");
fs.mkdirSync(path.dirname(log), { recursive: true });
fs.writeFileSync(log, JSON.stringify({ sessionId: "${SESSION}" }) + "\\n" + JSON.stringify({ seq: 0, runId: "run-1", at: 1, observed: 1, bytes: 1 }) + "\\t" + JSON.stringify({ type: "session.ended", sessionId: "${SESSION}", payload: "public-fixture" }) + "\\n");
`;
  const file = path.join(root, side, "seed.mts");
  fs.writeFileSync(file, js.replaceAll('"./src/', `"${pathToFileURL(process.cwd()).href}/src/`));
  const r = run(process.execPath, [...NODE, file], env);
  if (r.status !== 0) throw new Error("seed failed " + redact(r.stderr).slice(-1500));
  say(`[${side}] seeded agent database; rows for the event in the database: ${rows(db)}, log files: ${fs.readdirSync(db + ".trajectories").length}`);
}
function rows(file) {
  const d = new DatabaseSync(file, { readOnly: true });
  try {
    return d.prepare("SELECT event_json FROM trajectory_runtime_events WHERE session_id = ?").all(SESSION)
      .filter((r) => JSON.parse(String(r.event_json)).type === "session.ended").length;
  } finally { d.close(); }
}
// repository + "/.tmp-<uuid 36>" + "/.trajectory-backup-XXXXXX"
const OVERHEAD = 1 + 5 + 36 + 1 + ".trajectory-backup-".length + 6;
function repoFor(side, total) {
  const parent = path.join(root, side, "p");
  let repo = parent;
  while (repo.length < total - OVERHEAD) {
    const left = total - OVERHEAD - repo.length - 1;
    const n = left > 60 ? 40 : left;
    repo = path.join(repo, ("long-".repeat(12)).slice(0, n - 1) + "d");
  }
  if (repo.length + OVERHEAD !== total) throw new Error(`length ${repo.length + OVERHEAD} != ${total}`);
  return repo;
}
const cli = (env, args, extra = []) => run(process.execPath, [...extra, ...NODE, "src/entry.ts", ...args], env);
const errLine = (r) => {
  let m;
  try { m = JSON.parse(r.stdout).error.message; } catch {}
  m ??= (r.stderr + "\n" + r.stdout).split(/\r?\n/).find((l) => /mkdtemp|ENOENT|ENAMETOOLONG|Error/.test(l));
  return redact(m).trim().slice(0, 230);
};

let ok = true, broken = "";
const expect = (label, good) => { if (!good) { ok = false; say(`UNEXPECTED: ${label}`); } };

function sideRun(side, cases) {
  const env = envFor(side);
  setSide(side);
  seed(side, env);
  for (const total of cases) {
    const repo = repoFor(side, total);
    const c = cli(env, ["backup", "sqlite", "create", "--agent", "main", "--repository", repo, "--json"]);
    let snap;
    try { snap = JSON.parse(c.stdout).snapshotPath; } catch {}
    const shouldPass = !win || side === "head" || total < 248;
    if (c.status !== 0 || !snap) {
      say(`[${side}] staging path ${total}: create exit ${c.status}: ${errLine(c)}`);
      expect(`${side} ${total} create`, !shouldPass);
      continue;
    }
    const v = cli(env, ["backup", "sqlite", "verify", snap, "--json"]);
    const target = path.join(root, side, "p", `restored-${total}.sqlite`);
    const r = cli(env, ["backup", "sqlite", "restore", snap, "--target", target, "--json"]);
    const n = r.status === 0 ? rows(target) : -1;
    say(`[${side}] staging path ${total}: create exit ${c.status}, verify exit ${v.status}, restore exit ${r.status}, log-only event in restored database: ${n === 1 ? "yes" : "NO"}`);
    if (v.status !== 0) say("  verify: " + errLine(v));
    if (r.status !== 0) say("  restore: " + errLine(r));
    expect(`${side} ${total}`, shouldPass && v.status === 0 && r.status === 0 && n === 1);
  }
  // Same command once more with a read-only observer on fs.promises.mkdtemp, to print the generated length.
  const hook = path.join(root, side, "observe.mjs");
  fs.writeFileSync(hook, `import fs from "node:fs/promises"; import { writeSync } from "node:fs";
const real = fs.mkdtemp;
fs.mkdtemp = async function (p, ...a) {
  const mine = String(p).includes(".trajectory-backup-"); const ns = String(p).startsWith("\\\\\\\\?\\\\");
  try { const d = await real.call(this, p, ...a); if (mine) writeSync(2, "OBSERVED ok length=" + (d.length - (ns ? 4 : 0)) + " namespaced=" + ns + "\\n"); return d; }
  catch (e) { if (mine) writeSync(2, "OBSERVED " + e.code + " length=" + (String(p).length + 6 - (ns ? 4 : 0)) + " namespaced=" + ns + "\\n"); throw e; }
};`);
  const o = cli(env, ["backup", "sqlite", "create", "--agent", "main", "--repository", repoFor(side, cases.at(-1)), "--json"], ["--import", pathToFileURL(hook).href]);
  say(`[${side}] observed mkdtemp: ${(o.stderr.match(/OBSERVED .*/) ?? ["none"])[0].slice(9)}; create exit ${o.status}`);
}

function probe(label) {
  const js = `
const fs=require("fs"),path=require("path");const root=${JSON.stringify(path.join(root, "probe"))};
const out=[];for(const n of [247,248,259,260]){let dir=root;const want=n-10;while(dir.length<want-1){const left=want-dir.length-1;dir=path.join(dir,"p".repeat(left>60?40:left));}
fs.mkdirSync(dir,{recursive:true});const one=(f)=>{try{const d=f();fs.rmdirSync(d);return "ok"}catch(e){return e.code}};
const pre=path.join(dir,"x".repeat(3));const len=pre.length+6;
out.push(len+": plain "+one(()=>fs.mkdtempSync(pre))+", namespaced "+one(()=>fs.mkdtempSync(path.toNamespacedPath(pre))));}
console.log(out.join(" | "));`;
  const r = run(process.execPath, ["-e", js], process.env);
  say(`[probe, ${label}] mkdtemp by length: ${r.status === 0 ? r.stdout.trim() : redact(r.stderr).slice(0, 200)}`);
}

function vitest(side, label) {
  const r = run(process.execPath, ["scripts/test-projects.mts", "src/snapshot/local-repository.windows.test.ts"],
    { ...process.env, NO_COLOR: "1" }, 420_000);
  const text = (r.stdout + r.stderr).replace(/\x1b\[[0-9;]*m/g, "");
  const tests = (text.match(/^\s*Tests\s+.*$/m) ?? ["no Tests line"])[0].trim();
  const why = r.status === 0 ? "" : "; " + redact((text.match(/^.*(?:ENOENT|ENAMETOOLONG).*mkdtemp.*$/m) ?? text.match(/^.*Error: .*$/m) ?? [""])[0]).trim().slice(0, 170);
  say(`[${side}, ${label}] local-repository.windows.test.ts: exit ${r.status}; ${tests}${why}`);
  return r.status;
}

const shipped = readLpe();
try {
  say(`PR head ${run("git", ["rev-parse", "HEAD"], process.env).stdout.trim()}`);
  say(`${os.version()} ${os.release()}, Node ${process.version}`);
  say(`LongPathsEnabled as shipped on the image: ${shipped}`);
  probe(`LongPathsEnabled=${shipped}`);
  let shippedVitest;
  if (win && shipped !== "0") {
    setLpe(0);
    say(`LongPathsEnabled for the runs below: ${readLpe()} (set by this script)`);
    probe("LongPathsEnabled=0");
  }
  const cases = win ? [200, 254, 262] : [200, 262];
  note("base side"); sideRun("base", cases);
  note("base test"); const bt = vitest("base", "LongPathsEnabled=" + readLpe());
  expect("base test", !win || bt !== 0);
  if (win && shipped !== "0") {
    setLpe(shipped || 0); note("base test with shipped policy");
    vitest("base", "LongPathsEnabled=" + readLpe()); setLpe(0);
  }
  note("head side"); sideRun("head", cases);
  note("head test"); expect("head test", vitest("head", "LongPathsEnabled=" + readLpe()) === 0);
} catch (e) {
  ok = false; broken = redact(e.message).replace(/\s+/g, " ").slice(-200); say("DRIVER ERROR: " + redact(e.stack).slice(0, 1200));
} finally {
  if (win && shipped !== "0") setLpe(shipped || 0);
}
console.log("===== SUMMARY =====");
for (const line of summary) console.log(line);
console.log(`total ${Math.round((Date.now() - t0) / 1000)}s; result ${ok ? "AS EXPECTED" : "NOT AS EXPECTED"}`);
if (broken) console.log(`driver failed: ${broken}`);
// Exit 0 = every case ran and was recorded; the verdict is the result line above, not the exit code.
process.exit(broken ? 1 : 0);
'@ | Set-Content -LiteralPath $driver -Encoding utf8NoBOM
node $driver
exit $LASTEXITCODE
