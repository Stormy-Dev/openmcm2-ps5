#!/usr/bin/env bash
# tools/deploy.sh <title folder>: copies <title>/build/app/<titleId> to the console over FTP
# (/data/homebrew/<titleId>/) and checks every file's size on the console afterwards. Touches
# nothing else on the PS5.
#   PS5_FTP=ftp://<console IP>:2121, from the environment or tools/local.env (not committed)
set -euo pipefail
[[ $# == 1 && -f "$1/sce_sys/param.json" ]] || { echo "usage: tools/deploy.sh <title folder>" >&2; exit 1; }
HERE="$(cd "$1" && pwd)"
[[ -f "$(dirname "$0")/local.env" ]] && source "$(dirname "$0")/local.env"
FTP="${PS5_FTP:?set PS5_FTP=ftp://<console IP>:2121 (environment or tools/local.env)}"
TITLE_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["titleId"])' "$HERE/sce_sys/param.json")"
APP="$HERE/build/app/$TITLE_ID"; DEST="/data/homebrew/$TITLE_ID"
[[ -f "$APP/eboot.bin" ]] || { echo "no build at $APP (toolchain/b0.sh ${HERE##*/})" >&2; exit 1; }
cd "$APP"
# A title that ran keeps eboot.bin busy until the console lets go of it (overwriting gives 550);
# renaming works, so the old one is moved aside first and removed after the new one is checked.
curl -sS --max-time 20 "$FTP/" -Q "RNFR $DEST/eboot.bin" -Q "RNTO $DEST/eboot.old" -o /dev/null 2>/dev/null || true
find . -type f | sed 's|^\./||' | sort | while read -r f; do
  curl -sS --ftp-create-dirs --max-time 300 -T "$f" "$FTP$DEST/$f"
  echo "   sent $f ($(stat -f %z "$f") bytes)"
done
# verify sizes as the console reports them
bad=0
while read -r f; do
  local_size=$(stat -f %z "$f")
  remote_size=$(curl -sS --max-time 30 -I "$FTP$DEST/$f" | awk '/Content-Length/ {print $2}' | tr -d '\r')
  if [[ "$remote_size" != "$local_size" ]]; then echo "   MISMATCH $f: local $local_size, console ${remote_size:-?}"; bad=1; fi
done < <(find . -type f | sed 's|^\./||' | sort)
[[ $bad == 0 ]] && { curl -sS --max-time 20 "$FTP/" -Q "DELE $DEST/eboot.old" -o /dev/null 2>/dev/null || true; } && echo "   verified: every file on the console has its size ($DEST, build $(cat build-id.txt))"
exit $bad
