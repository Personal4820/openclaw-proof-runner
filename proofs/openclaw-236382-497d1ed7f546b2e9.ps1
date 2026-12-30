# Native Windows before/after proof for retained SQLite copies, openclaw/openclaw#236382. Made-up fixtures only.
# Runs the CLI from source with the three production files as in the parent commit, then at the PR head.
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_WORKFLOW -ne 'proof') { exit 2 }
$Head = '41cf9ab3ade1de987b5f5dd61ca54e77bfe02951'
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
$kit = Join-Path $env:RUNNER_TEMP 'kit-236382'
New-Item -ItemType Directory -Force $kit | Out-Null
@'
// Test-only observer, preloaded before the CLI. At process exit it lists the regular files this
// process still holds open, then holds the process until the driver has read the free disk space.
import fs from "node:fs";
import { isMainThread } from "node:worker_threads";
import { syncBuiltinESMExports } from "node:module";

const out = process.env.PROOF_OBSERVE;
if (isMainThread && out) {
  delete process.env.PROOF_OBSERVE; // child processes are not observed
  const names = new Map();
  const { openSync, closeSync, fstatSync, statSync, writeFileSync, existsSync, renameSync } = fs;
  const remember = (fd, file) => {
    try { const own = fstatSync(fd, { bigint: true }); names.set(fd, { file: String(file), id: `${own.dev}:${own.ino}` }); } catch {}
  };
  fs.openSync = (file, ...rest) => {
    const fd = openSync(file, ...rest);
    remember(fd, file);
    return fd;
  };
  const openHandle = fs.promises.open;
  fs.promises.open = async (file, ...rest) => {
    const handle = await openHandle(file, ...rest);
    remember(handle.fd, file);
    return handle;
  };
  fs.closeSync = (fd) => {
    closeSync(fd);
    names.delete(fd);
  };
  syncBuiltinESMExports();
  process.on("exit", (code) => {
    const held = [];
    for (let fd = 3; fd < 2048; fd++) {
      let own;
      try { own = fstatSync(fd, { bigint: true }); } catch { continue; }
      if (!own.isFile()) continue;
      let file = names.get(fd);
      file = file?.id === `${own.dev}:${own.ino}` ? file.file : null; // ignore a stale name for a reused number
      if (!file && process.platform === "linux") file = fs.readlinkSync(`/proc/self/fd/${fd}`).replace(/ \(deleted\)$/, "");
      let at = "gone";
      if (file) {
        try {
          const now = statSync(file, { bigint: true });
          at = now.ino === own.ino && now.dev === own.dev ? "same file" : "other file";
        } catch {}
      }
      held.push({ fd, file, at, links: Number(own.nlink), bytes: Number(own.size) });
    }
    writeFileSync(out + ".tmp", JSON.stringify({ code: process.exitCode ?? code, held }));
    renameSync(out + ".tmp", out);
    const cell = new Int32Array(new SharedArrayBuffer(4));
    for (let i = 0; i < 1200 && !existsSync(out + ".release"); i++) Atomics.wait(cell, 0, 0, 100);
  });
}

'@ -replace "`r", '' | Set-Content -NoNewline -LiteralPath (Join-Path $kit 'observe.mjs') -Encoding utf8NoBOM
@'
// Made-up fixture data only. Runs from the upstream checkout with the throwaway state environment.
import { DatabaseSync } from "node:sqlite";
import path from "node:path";
import { pathToFileURL } from "node:url";
const load = (file: string) => import(pathToFileURL(path.resolve(file)).href);
const [mode, megabytes] = process.argv.slice(2);
const state = await load("src/state/openclaw-state-db.ts");
const file: string = state.openOpenClawStateDatabase({ env: process.env }).path;
const life = await load("src/state/openclaw-state-db-async-lifecycle.ts");
await (state.closeOpenClawStateDatabaseAsync ?? life.closeOpenClawStateDatabaseAsync)();
const db = new DatabaseSync(file);
db.exec("PRAGMA foreign_keys = ON");
db.exec(`INSERT INTO meeting_transcript_sessions
  (session_id, started_at, started_at_ms, selector, export_key, session_slug, provider_id, source_json, created_at_ms, updated_at_ms)
  VALUES ('proof', '2026-01-01T00:00:00Z', 1767225600000, 'proof', 'proof', 'proof', 'proof', '{}', 1, 1)`);
const add = db.prepare(`INSERT INTO meeting_transcript_utterances
  (session_id, session_started_at, sequence, text) VALUES ('proof', '2026-01-01T00:00:00Z', ?, ?)`);
db.exec("BEGIN");
const rows = Number(megabytes) * 16;
for (let i = 0; i < rows; i++) add.run(i, `line ${i} `.padEnd(64 * 1024, "made-up text "));
db.exec("COMMIT");
if (mode === "v28") {
  const old = await load("src/state/openclaw-state-schema.test-support.ts");
  old.restorePreTemplateStateIdentifiersForTest(db);
  old.addPreCutoverClientCredentialTablesForTest(db);
  db.exec("PRAGMA user_version = 28; UPDATE schema_meta SET schema_version = 28;");
}
db.exec("PRAGMA wal_checkpoint(TRUNCATE)");
const version = db.prepare("PRAGMA user_version").get()!.user_version;
db.close();
console.log(JSON.stringify({ version, rows }));
process.exit(0);

'@ -replace "`r", '' | Set-Content -NoNewline -LiteralPath (Join-Path $kit 'seed.mts') -Encoding utf8NoBOM
@'
diff --git a/src/infra/sqlite-migration-scoped-snapshot.ts b/src/infra/sqlite-migration-scoped-snapshot.ts
index dd1ba2bd0b3..d8247eef4d5 100644
--- a/src/infra/sqlite-migration-scoped-snapshot.ts
+++ b/src/infra/sqlite-migration-scoped-snapshot.ts
@@ -10,7 +10,10 @@ import {
   resolveExistingSqliteFileUri,
   resolveImmutableSqliteFileUri,
 } from "./node-sqlite.js";
-import { revokeSqliteDatabaseAdmissionsForPath } from "./sqlite-database-admission.js";
+import {
+  retireSqliteDatabaseAdmissionForPath,
+  revokeSqliteDatabaseAdmissionsForPath,
+} from "./sqlite-database-admission.js";
 import { assertSqliteIntegrity } from "./sqlite-integrity.js";
 import { createPrivateSqliteTempDirectory } from "./sqlite-private-directory.js";
 import { foldSqliteIdentifierCase, quoteSqliteIdentifier } from "./sqlite-schema-sql.js";
@@ -361,6 +364,7 @@ export function createScopedMigrationSnapshotSync(
       assertSqliteIntegrity(archive, params.targetPath);
     } finally {
       archive.close();
+      retireSqliteDatabaseAdmissionForPath(params.targetPath);
     }
     const descriptor = fs.openSync(params.targetPath, "r+");
     try {
@@ -375,6 +379,7 @@ export function createScopedMigrationSnapshotSync(
     params.assertCurrent();
     return { path: params.targetPath, generation };
   } catch (error) {
+    retireSqliteDatabaseAdmissionForPath(params.targetPath);
     fs.unlinkSync(params.targetPath);
     throw error;
   }
@@ -424,6 +429,7 @@ export async function createScopedMigrationSnapshot(params: {
         assertSqliteIntegrity(archive, stagedPath);
       } finally {
         archive.close();
+        retireSqliteDatabaseAdmissionForPath(stagedPath);
       }
     } finally {
       source.close();
@@ -443,6 +449,7 @@ export async function createScopedMigrationSnapshot(params: {
     });
     return { path: params.targetPath, userVersion: inspection.userVersion };
   } finally {
+    retireSqliteDatabaseAdmissionForPath(stagedPath);
     fs.rmSync(directory, { recursive: true, force: true });
   }
 }
diff --git a/src/snapshot/git-backup-codec.ts b/src/snapshot/git-backup-codec.ts
index 3598e9b16fe..9d70ad98ef9 100644
--- a/src/snapshot/git-backup-codec.ts
+++ b/src/snapshot/git-backup-codec.ts
@@ -7,6 +7,7 @@ import { finished } from "node:stream/promises";
 import { readSqlitePortAllocation } from "../infra/database-engine/port-allocation-fact.js";
 import { openNodeSqliteDatabase } from "../infra/node-sqlite.js";
 import { applyPrivateModeSync } from "../infra/private-mode.js";
+import { retireSqliteDatabaseAdmissionForPath } from "../infra/sqlite-database-admission.js";
 import { repairCanonicalSqliteIndexes } from "../infra/sqlite-index-schema.js";
 import { assertSqliteIntegrity } from "../infra/sqlite-integrity.js";
 import { createPrivateSqliteTempDirectory } from "../infra/sqlite-private-directory.js";
@@ -613,10 +614,10 @@ export async function restoreGitBackupDirectory(params: {
     targetDirectory,
     ".git-backup-restore-",
   );
+  const stagedPath = path.join(stagingDirectory, SNAPSHOT_SQLITE_FILENAME);
   let database: DatabaseSync | undefined;
   try {
     applyPrivateModeSync(stagingDirectory, 0o700);
-    const stagedPath = path.join(stagingDirectory, SNAPSHOT_SQLITE_FILENAME);
     const stagedHandle = await fs.open(stagedPath, "wx", 0o600);
     await stagedHandle.close();
     database = openNodeSqliteDatabase(stagedPath);
@@ -699,6 +700,7 @@ export async function restoreGitBackupDirectory(params: {
       throw new Error(`Restored Git backup does not match its table manifest: ${stagedPath}`);
     }
     database.close();
+    retireSqliteDatabaseAdmissionForPath(stagedPath);
     applyPrivateModeSync(stagedPath, 0o600);
     const artifact = await hashSnapshotArtifact(stagingDirectory);
     await publishVerifiedSqliteFile({
@@ -714,6 +716,7 @@ export async function restoreGitBackupDirectory(params: {
           validateRestoredOwner(published, publishedPath, restoreIdentity, manifest.userVersion);
         } finally {
           published.close();
+          retireSqliteDatabaseAdmissionForPath(publishedPath);
         }
       },
       afterPublish: (guard) => {
@@ -733,6 +736,7 @@ export async function restoreGitBackupDirectory(params: {
     if (database?.isOpen) {
       database.close();
     }
+    retireSqliteDatabaseAdmissionForPath(stagedPath);
     throw error;
   } finally {
     await fs.rm(stagingDirectory, { recursive: true, force: true }).catch(() => {
diff --git a/src/snapshot/local-repository.ts b/src/snapshot/local-repository.ts
index 528c42d0c8c..1b14f900aff 100644
--- a/src/snapshot/local-repository.ts
+++ b/src/snapshot/local-repository.ts
@@ -29,6 +29,7 @@ import {
 import { findGitRoot } from "../infra/git-root.js";
 import { openNodeSqliteDatabase } from "../infra/node-sqlite.js";
 import { applyPrivateModeSync } from "../infra/private-mode.js";
+import { retireSqliteDatabaseAdmissionForPath } from "../infra/sqlite-database-admission.js";
 import { SQLITE_SIDECAR_SUFFIXES } from "../infra/sqlite-files.js";
 import { assertSqliteIntegrity } from "../infra/sqlite-integrity.js";
 import {
@@ -670,6 +671,7 @@ async function verifySnapshotDatabaseFile(
         }
       } finally {
         database.close();
+        retireSqliteDatabaseAdmissionForPath(validationPath);
       }
       const validatedArtifact = await hashSnapshotArtifact(validationDir);
       if (!sameFileIdentity(validationArtifact.identity, validatedArtifact.identity)) {

'@ -replace "`r", '' | Set-Content -NoNewline -LiteralPath (Join-Path $kit 'fix.patch') -Encoding utf8NoBOM
@'
// Before/after proof for openclaw/openclaw#236382. Made-up fixtures only. cwd = upstream checkout.
// before = the three production files exactly as in the PR's parent commit; head = the PR head.
import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const kit = path.resolve(process.argv[2]);
const MB = Number(process.env.PROOF_MB || 256);
const win = process.platform === "win32";
const FILES = {
  "src/snapshot/local-repository.ts": ["528c42d0c8ce9d6719809ccab10f2db42af1f5c3", "1b14f900aff55a030fa980d5b71300de48ba30d8"],
  "src/snapshot/git-backup-codec.ts": ["3598e9b16fe5986fb65374d1fed1e1db1ecaa2e4", "9d70ad98ef9ca3833e4661e3aee4d20a82109549"],
  "src/infra/sqlite-migration-scoped-snapshot.ts": ["dd1ba2bd0b3cd5e7d32842c414aeaeb6de0cbea3", "d8247eef4d5a247c361afd03aa13846d8ae4eba1"],
};
const summary = [];
const say = (line) => { summary.push(line); console.log(line); };
const t0 = Date.now();
const note = (line) => console.log(`  .. ${Math.round((Date.now() - t0) / 1000)}s ${line}`);
const root = path.join(win ? process.env.LOCALAPPDATA : os.tmpdir(), "oc236382");
if (fs.existsSync(root)) throw new Error("fixture root exists");
fs.mkdirSync(root, { mode: 0o700 });
const real = fs.realpathSync.native(root);
const redact = (s) => String(s ?? "").replaceAll("\\\\?\\", "").replaceAll(real, "<root>").replaceAll(root, "<root>")
  .replaceAll(os.homedir(), "<home>").replaceAll("\\", "/");
const git = (...args) => {
  const r = spawnSync("git", args, { encoding: "utf8" });
  if (r.status !== 0) throw new Error(`git ${args[0]} failed: ${r.stderr.slice(0, 300)}`);
  return r.stdout.trim();
};
const freeMb = () => { const s = fs.statfsSync(root); return (s.bavail * s.bsize) / 2 ** 20; };
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

function envFor(home) {
  const keep = ["PATH", "Path", "SystemRoot", "ComSpec", "PATHEXT", "SystemDrive", "WINDIR", "windir",
    "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE", "ProgramFiles", "ProgramData", "PSModulePath", "USERNAME", "USERDOMAIN"];
  const env = Object.fromEntries(keep.filter((k) => process.env[k]).map((k) => [k, process.env[k]]));
  for (const dir of ["tmp", "local", "roaming", "state"]) fs.mkdirSync(path.join(home, dir), { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(home, "state", "openclaw.json"),
    JSON.stringify({ gateway: { mode: "local", port: 39482 }, update: { checkOnStart: false } }));
  return Object.assign(env, {
    HOME: home, USERPROFILE: home, TEMP: path.join(home, "tmp"), TMP: path.join(home, "tmp"), TMPDIR: path.join(home, "tmp"),
    LOCALAPPDATA: path.join(home, "local"), APPDATA: path.join(home, "roaming"),
    OPENCLAW_STATE_DIR: path.join(home, "state"), OPENCLAW_CONFIG_PATH: path.join(home, "state", "openclaw.json"),
    OPENCLAW_NO_RESPAWN: "1", OPENCLAW_TEST_DISABLE_UPDATE_CHECK: "1", NO_COLOR: "1",
    GIT_AUTHOR_NAME: "proof", GIT_AUTHOR_EMAIL: "proof@users.noreply.github.com",
    GIT_COMMITTER_NAME: "proof", GIT_COMMITTER_EMAIL: "proof@users.noreply.github.com",
  });
}
const TSX = ["--import", "./scripts/tsx.mjs"];
const observer = ["--import", pathToFileURL(path.join(kit, "observe.mjs")).href];

// Runs one command. With observe, reads free space before it, while it is held at exit, and after it is gone.
async function run(args, env, observe = false) {
  const report = path.join(root, `observe-${Date.now()}.json`);
  const before = freeMb();
  const child = spawn(process.execPath, [...(observe ? observer : []), ...args], {
    env: observe ? { ...env, PROOF_OBSERVE: report } : env, windowsHide: true, stdio: ["ignore", "pipe", "pipe"],
  });
  let stdout = "", stderr = "", code;
  child.stdout.on("data", (d) => (stdout += d));
  child.stderr.on("data", (d) => (stderr += d));
  const closed = new Promise((done) => child.on("close", (c) => done((code = c))));
  const deadline = Date.now() + 600_000;
  let seen, freeHeld, freeAfter;
  if (observe) {
    while (code === undefined && !fs.existsSync(report) && Date.now() < deadline) await sleep(100);
    if (fs.existsSync(report)) {
      seen = JSON.parse(fs.readFileSync(report, "utf8"));
      await sleep(2000);
      freeHeld = freeMb();
      fs.writeFileSync(report + ".release", "");
    }
  }
  const timer = setTimeout(() => child.kill(), Math.max(1000, deadline - Date.now()));
  await closed;
  clearTimeout(timer);
  if (observe) { await sleep(3000); freeAfter = freeMb(); }
  return { code, stdout, stderr, seen, before, freeHeld, freeAfter };
}
const must = (r, what) => {
  if (r.code !== 0) throw new Error(`${what} exit ${r.code}: ${redact(r.stderr + r.stdout).slice(-1500)}`);
  return r;
};
let deletedLinks = 0; // what this system reports for a deleted file that is still open (read from the control)
const KINDS = [".tmp-verify-", ".git-backup-restore-", ".sqlite-publish-", ".scoped-migration-"];
const mb = (n) => Math.round(n);

function record(side, name, r, result) {
  if (!r.seen) throw new Error(`${name}: no observation; exit ${r.code} ${redact(r.stderr).slice(-800)}`);
  // links=0: the file is deleted and only this handle keeps it. links=1 with the old name gone: it lives on under its final name.
  const deleted = r.seen.held.filter((h) => h.at !== "same file" && h.links <= deletedLinks);
  const renamed = r.seen.held.filter((h) => h.at !== "same file" && h.links > deletedLinks && KINDS.some((k) => h.file?.includes(k)));
  const freed = r.freeAfter - r.freeHeld;
  say(`[${side}] ${name}: exit ${r.code}, ${result}`);
  say(`[${side}]   deleted files still held open: ${deleted.length} (${mb(deleted.reduce((n, h) => n + h.bytes, 0) / 2 ** 20)} MB); handles left on published files: ${renamed.length}; free space gained when the process ended: ${mb(freed)} MB`);
  for (const h of r.seen.held) {
    if (!deleted.includes(h) && !renamed.includes(h) && !(h.at === "same file" && /\.bak$/.test(h.file))) continue;
    say(`[${side}]     fd ${h.fd} ${mb(h.bytes / 2 ** 20)} MB links=${h.links} ${h.at === "same file" ? "still at path" : h.at} ${redact(h.file ?? "(name unknown)")}`);
  }
  return { deleted, freed, kinds: Object.fromEntries(KINDS.map((k) => [k, [...deleted, ...renamed].filter((h) => h.file?.includes(k)).length])) };
}

function setSide(side) {
  const patch = path.join(kit, "fix.patch");
  const at = side === "head" ? 1 : 0;
  const hashes = () => Object.keys(FILES).map((f) => git("hash-object", f));
  if (hashes().some((h, i) => h !== Object.values(FILES)[i][at])) git("apply", ...(at ? [] : ["-R"]), patch);
  if (hashes().some((h, i) => h !== Object.values(FILES)[i][at])) throw new Error("production files are not the expected blobs");
  say(`[${side}] the three production files match the ${at ? "PR head" : "parent commit"} blobs`);
}

const CLI = [...TSX, "src/entry.ts"];
const results = {};
let ok = true;
const expect = (label, pass) => { if (!pass) ok = false; say(`check: ${label}: ${pass ? "yes" : "NO"}`); };

async function control() {
  const env = envFor(path.join(root, "control"));
  const file = path.join(root, "control.bin");
  for (const keep of [true, false]) {
    const code = `import fs from "node:fs"; fs.writeFileSync(${JSON.stringify(file)}, Buffer.alloc(${MB} * 2 ** 20, 1));
      const fd = fs.openSync(${JSON.stringify(file)}, "r"); ${keep ? "" : "fs.closeSync(fd);"} fs.rmSync(${JSON.stringify(file)});`;
    const r = await run(["--input-type=module", "-e", code], env, true);
    if (keep) deletedLinks = r.seen?.held.find((h) => h.file === file)?.links ?? 0;
    const seen = record("control", keep ? "file deleted while still open" : "file closed, then deleted", r, "no OpenClaw code");
    expect(`control ${keep ? "sees the retained copy" : "is clean"}`, keep
      ? seen.deleted.length === 1 && seen.freed > MB * 0.8 : seen.deleted.length === 0 && Math.abs(seen.freed) < MB * 0.3);
  }
}

async function side(name) {
  setSide(name);
  const seedFile = path.join(kit, "seed.mts");
  const got = (results[name] = {});
  const attempt = async (what, work) => {
    try { await work(); } catch (e) { ok = false; say(`[${name}] ${what} ERROR: ${redact(e.message).slice(0, 1500)}`); }
  };
  if (!process.env.PROOF_ONLY) await attempt("backup workflows", async () => {
  const home = path.join(root, name);
  const env = envFor(home);
  must(await run([...TSX, seedFile, "current", String(MB)], env), "seed");
  const repo = path.join(home, "snapshots"), gitRepo = path.join(home, "gitbackup");
  const made = must(await run([...CLI, "backup", "sqlite", "create", "--global", "--repository", repo, "--json"], env), "sqlite create");
  const snapshot = findSnapshot(repo);
  note(`snapshot ${redact(snapshot)} (${made.code})`);
  let r = await run([...CLI, "backup", "sqlite", "verify", snapshot, "--json"], env, true);
  got.verify = record(name, "backup sqlite verify", r, redact(r.stdout || r.stderr).replace(/\s+/g, " ").slice(0, 160));
  got.verify.code = r.code;
  must(await run([...CLI, "backup", "git", "init", "--repository", gitRepo], env), "git init");
  must(await run([...CLI, "backup", "git", "create", "--global", "--repository", gitRepo], env), "git create");
  const target = path.join(home, "restored", "openclaw.sqlite");
  r = await run([...CLI, "backup", "git", "restore", "--global", "--repository", gitRepo, "--target", target, "--json"], env, true);
  got.restore = record(name, "backup git restore", r,
    `restored file ${fs.existsSync(target) ? mb(fs.statSync(target).size / 2 ** 20) + " MB" : "MISSING"}`);
  got.restore.code = r.code;
  clean(home);
  });
  await attempt("doctor", async () => {
  const old = path.join(root, `${name}-doctor`);
  const oldEnv = envFor(old);
  const seeded = must(await run([...TSX, seedFile, "v28", String(MB)], oldEnv), "seed v28");
  note(`doctor fixture ${seeded.stdout.trim()}`);
  const r = await run([...CLI, "doctor", "--fix", "--non-interactive"], oldEnv, true);
  fs.writeFileSync(path.join(root, `${name}-doctor.log`), redact(r.stdout + r.stderr));
  const dir = path.join(old, "state", "state");
  const { DatabaseSync } = await import("node:sqlite");
  const db = new DatabaseSync(path.join(dir, "openclaw.sqlite"), { readOnly: true });
  const version = db.prepare("PRAGMA user_version").get().user_version;
  const rows = db.prepare("SELECT count(*) AS n FROM meeting_transcript_utterances").get().n;
  db.close();
  const backups = fs.readdirSync(dir).filter((f) => f.endsWith(".bak"));
  got.doctor = record(name, "doctor --fix", r, `state schema 28 -> ${version}, ${rows} rows kept, ${backups.length} backups`);
  Object.assign(got.doctor, { code: r.code, version, held: r.seen.held.filter((h) => h.at === "same file" && /\.scoped\.bak$/.test(h.file)).length });
  for (const f of backups) say(`[${name}]     backup ${mb(fs.statSync(path.join(dir, f)).size / 2 ** 20 * 10) / 10} MB ${f}`);
  if (r.code !== 0) console.log("doctor output:\n" + redact(r.stdout + r.stderr).slice(-6000));
  clean(old);
  });
}
function clean(dir) {
  try { fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 500 }); } catch (e) { note(`cleanup: ${e.code}`); }
}
function findSnapshot(repo) {
  const dirs = fs.readdirSync(repo, { recursive: true, withFileTypes: true })
    .filter((e) => e.isFile() && e.name === "manifest.json").map((e) => e.parentPath);
  if (dirs.length !== 1) throw new Error(`expected one snapshot, found ${dirs.length}`);
  return dirs[0];
}

try {
  say(`node ${process.version} ${process.platform} ${os.release()}; fixture ${MB} MB`);
  await control();
  note("before side"); await side("before");
  note("head side"); await side("head");
  const { before, head } = results;
  const kept = (side, w, kind) => results[side][w]?.kinds[kind];
  for (const w of ["verify", "restore", "doctor"]) {
    if (w !== "doctor" && process.env.PROOF_ONLY) continue;
    expect(`${w} succeeds on both sides`, before[w]?.code === 0 && head[w]?.code === 0);
    expect(`head keeps none of the named copies after ${w}`, !!head[w] && KINDS.every((k) => head[w].kinds[k] === 0));
  }
  if (!process.env.PROOF_ONLY) {
    expect("before keeps the .tmp-verify- copy", kept("before", "verify", ".tmp-verify-") === 1);
    expect("before keeps both restore copies", kept("before", "restore", ".git-backup-restore-") === 1 && kept("before", "restore", ".sqlite-publish-") === 1);
  }
  expect("before keeps the .scoped-migration- copy", kept("before", "doctor", ".scoped-migration-") === 1);
  expect("synchronous capture: backup handle left open before, none on head", before.doctor?.held === 1 && head.doctor?.held === 0);
  expect("doctor migrated the state on both sides", before.doctor?.version === 43 && head.doctor?.version === 43);
} catch (e) {
  ok = false; say("DRIVER ERROR: " + redact(e.stack).slice(0, 2500));
} finally {
  try { setSide("head"); } catch (e) { say("restore failed: " + redact(e.message)); }
}
console.log("===== SUMMARY =====");
for (const line of summary) console.log(line);
console.log(`total ${Math.round((Date.now() - t0) / 1000)}s; result ${ok ? "AS EXPECTED" : "NOT AS EXPECTED"}`);
// Exit 0 = every case ran and was recorded, or the failure is printed above; the verdict is the result line.
process.exit(0);

'@ -replace "`r", '' | Set-Content -NoNewline -LiteralPath (Join-Path $kit 'drive.mjs') -Encoding utf8NoBOM
$env:PROOF_MB = '128'
node (Join-Path $kit 'drive.mjs') $kit
exit $LASTEXITCODE
