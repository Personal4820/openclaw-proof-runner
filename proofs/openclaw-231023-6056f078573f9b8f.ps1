# openclaw/openclaw#231023: assembled install.sh, piped to bash, zsh startup files, disposable homes. Public fixtures only.
$ErrorActionPreference = 'Stop'
if (-not $IsMacOS -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'macOS' -or $env:GITHUB_WORKFLOW -ne 'proof') { exit 2 }
$Head = '3f97928bf36c8151194fadfda19030602dcd3c60'
$Base = '7a5da9e8b139dd1355ca107d3709a4d52dfa72b1'
if ((git rev-parse HEAD).Trim() -ne $Head) { exit 3 }
$ErrorActionPreference = 'Continue'
node scripts/build-installers.mjs /private/tmp/oc231023-asm-head
if ($LASTEXITCODE -ne 0) { Write-Output 'head assembly failed'; exit 4 }
git fetch -q --no-tags --depth 1 origin $Base
if ($LASTEXITCODE -ne 0) { Write-Output 'base fetch failed'; exit 5 }
git checkout -q --detach $Base
if ((git rev-parse HEAD).Trim() -ne $Base) { exit 6 }
node scripts/build-installers.mjs /private/tmp/oc231023-asm-base
if ($LASTEXITCODE -ne 0) { Write-Output 'base assembly failed'; exit 7 }
@'
#!/bin/bash
# zsh lanes for openclaw/openclaw#231023. Args: <src checkout with head and base available> . Prints at most 60 non-blank lines.
set -u
HEAD_SHA=3f97928bf36c8151194fadfda19030602dcd3c60
ROOT=${LANE_ROOT:-/private/tmp/oc231023}; rm -rf "$ROOT"; mkdir -p "$ROOT"; chmod 700 "$ROOT"
NODE_DIR=$(cd "$(dirname "$(command -v node)")" && pwd); ZSH=${LANE_ZSH:-/bin/zsh}
START="$NODE_DIR:/usr/bin:/bin:/usr/sbin:/sbin"; BAD=0
want(){ if eval "$2"; then echo "  ok: $1"; else echo "  NOT OK: $1"; BAD=$((BAD+1)); fi; }
clean(){ sed $'s/\x1b\\[[0-9;?]*[a-zA-Z]//g' | tr -d '\r' | sed "s#$NODE_DIR#<node-dir>#g"; }
E(){ env -i HOME="$H" USER=demo LOGNAME=demo SHELL="$ZSH" TERM=dumb LANG=en_US.UTF-8 TMPDIR="$ROOT" PATH="$START" npm_config_cache="${LANE_CACHE:-$ROOT/npm-cache}" npm_config_update_notifier=false ${LANE_OFFLINE:+npm_config_offline=true} "$@"; }
home(){ # new disposable home; the only mention of the npm bin directory is in the Bash profile that zsh never reads
  H=$ROOT/$1; D=$H/npm-prefix/bin; mkdir -p "$H/npm-prefix"; printf 'prefix=%s\n' "$H/npm-prefix" > "$H/.npmrc"
  printf 'export PATH="%s:$PATH"\n' "$D" > "$H/.bash_profile"; printf '# my zsh settings\n' > "$H/.zshrc"; cd "$H" || exit 9; }
install(){ # <side>: pipe the assembled installer, print only its PATH block
  O=$ROOT/out-$(basename "$H").txt; S0=$(cat "$H"/.bash_profile "$H"/.z* | cksum)
  E bash -c 'cat "$1" | bash -s -- --no-onboard' _ "$ROOT/asm-$1/install.sh" > "$O.raw" 2>&1; local rc=$?; clean < "$O.raw" > "$O"
  echo "\$ cat install.sh | bash -s -- --no-onboard   # $1, exit $rc"
  sed -n '/^! PATH missing/,/Skipping onboard/p' "$O" | grep -v 'Skipping onboard'
  if [ $rc != 0 ]; then BAD=$((BAD+1)); tail -n 25 "$O"; fi
  [ "$S0" = "$(cat "$H"/.bash_profile "$H"/.z* | cksum)" ] || { echo "  NOT OK: installer changed a startup file"; BAD=$((BAD+1)); }; }
fresh(){ # <flags> <yes|no>
  E "$ZSH" "$1" 'command -v openclaw; openclaw --version' < /dev/null 2>&1 | clean > "$ROOT/f"
  echo "\$ zsh $1 'command -v openclaw; openclaw --version'"; sed 's/^/    /' "$ROOT/f" | head -n 3
  if grep -qxF "$D/openclaw" "$ROOT/f" && grep -q '^OpenClaw 20' "$ROOT/f"; then local got=yes; else local got=no; fi
  [ $got = "$2" ] || { echo "  NOT OK: expected found=$2"; BAD=$((BAD+1)); }; }
printed(){ sed -n '/For this shell, run:/{n;s/^    //p;q;}' "$O"; }
ZL='make sure the same line is in ~/.zshrc (or $ZDOTDIR/.zshrc if you set ZDOTDIR), after any line that sets PATH.'

echo "$(uname -sm), $(sw_vers -productVersion 2>/dev/null), $("$ZSH" --version), node $(node -v), npm $(npm -v)"
for s in head base; do shasum -a 256 "$ROOT/../oc231023-asm-$s/install.sh" >/dev/null 2>&1 || { echo "no assembled $s"; exit 9; }; mkdir -p "$ROOT/asm-$s"; cp "$ROOT/../oc231023-asm-$s/install.sh" "$ROOT/asm-$s/"; echo "assembled $s install.sh sha256 $(shasum -a 256 "$ROOT/asm-$s/install.sh" | cut -c1-16)"; done

echo "== A base: only ~/.bash_profile mentions the directory"; home base-a; install base
want "base gives no file, then points at the Bash profile" 'grep -qF "check your shell startup file." "$O" && grep -qF "If your shell reads $H/.bash_profile" "$O"'
echo "== A head: same fixture"; home head-a; install head
want "names ~/.zshrc, Bash profile not mentioned, no .zlogin line" 'grep -qF "$ZL" "$O" && ! grep -qE "bash_profile|zlogin" "$O"'
fresh -lic no
L=$(printed); [ -n "$L" ] || { echo "  NOT OK: no printed command"; BAD=$((BAD+1)); }
printf '%s\n' "$L" >> .zshrc; echo "# printed command appended to ~/.zshrc"; fresh -ic yes; fresh -lic yes
echo "== B head: plus ~/.zlogin that sources a file which resets PATH"; home head-b
printf 'PATH="%s"\n' "$START" > .path-reset.zsh; printf 'source ~/.path-reset.zsh\n' > .zlogin; install head
want "names ~/.zshrc and the .zlogin follow-up" 'grep -qF "$ZL" "$O" && grep -qF "Login shells read $H/.zlogin after .zshrc. If it sets PATH, add the same line at its end too." "$O"'
L=$(printed); printf '%s\n' "$L" >> .zshrc; echo "# printed command appended to ~/.zshrc only"; fresh -ic yes; fresh -lic no
printf '%s\n' "$L" >> .zlogin; echo "# same command appended to the end of ~/.zlogin too"; fresh -lic yes
echo "unexpected results: $BAD"; cd /; [ "$BAD" = 0 ]
'@ | Set-Content -LiteralPath /private/tmp/oc231023-body.sh
/bin/bash /private/tmp/oc231023-body.sh
exit $LASTEXITCODE
