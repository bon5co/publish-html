#!/bin/sh
# Tests for publish-html.sh.
#   sh test.sh          offline, with a stand-in for curl
#   sh test.sh --live   publishes one small site on bon5.co, updates and deletes it
# shellcheck disable=SC2015 # "a && b || fail" is meant: fail when either is false
set -eu
ROOT=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d)
NAME=
cleanup() {
  # A live test that stops half way must not leave its site behind.
  if [ -n "$NAME" ]; then (cd "$T/work" && sh "$ROOT/publish-html.sh" delete "$NAME") || :; fi
  rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
unset PUBLISH_HTML_KEY PUBLISH_HTML_KEYS PUBLISH_HTML_API
COUNT=0
ok() { COUNT=$((COUNT + 1)); echo "ok $COUNT - $1"; }
fail() { echo "FAILED: $1"; echo "--- stdout"; cat "$T/out"; echo "--- stderr"; cat "$T/err"; exit 1; }
run() {
  CODE=0
  sh "$ROOT/publish-html.sh" "$@" >"$T/out" 2>"$T/err" || CODE=$?
}
run_with_key() {
  PUBLISH_HTML_KEY=$1; export PUBLISH_HTML_KEY; shift
  run "$@"
  unset PUBLISH_HTML_KEY
}
expect() { # WHAT EXIT_STATUS [TEXT_IN_STDERR]
  [ "$CODE" -eq "$2" ] || fail "$1: exit status $CODE, expected $2"
  if [ -n "${3:-}" ]; then grep -Fq -- "$3" "$T/err" || fail "$1: stderr lacks '$3'"; fi
  ok "$1"
}
mode() { find "$1" -perm 600; }

mkdir -p "$T/work/site/css"
cd "$T/work"
git init -q . 2>/dev/null || :
cat >site/index.html <<'EOF'
<!doctype html><html lang="en"><meta charset="utf-8"><title>publish-html test</title>
<link rel="stylesheet" href="css/site.css"><h1>First version</h1></html>
EOF
echo 'h1 { color: teal }' >site/css/site.css
echo 'SECRET=1' >site/.env
echo 'outside' >outside.html
ln -s ../outside.html site/link.html

if [ "${1:-}" = --live ]; then
  PUBLISH_HTML_SOURCE=${PUBLISH_HTML_SOURCE:-release check}
  export PUBLISH_HTML_SOURCE
  get() { curl -sS -o "$T/page" -w '%{http_code}' "$1"; }
  # The host caches a page for up to 60 seconds, so a change may take that long.
  wait_for() { # URL STATUS [TEXT]
    tries=0
    while :; do
      if [ "$(get "$1")" = "$2" ] && grep -q -- "${3:-}" "$T/page"; then return 0; fi
      tries=$((tries + 1))
      [ "$tries" -lt 30 ] || return 1
      sleep 3
    done
  }

  run check site; expect "check a folder" 0 "Nothing was published"
  run site --no-remix; expect "publish a folder" 0 "Published"
  LINK=$(cat "$T/out")
  NAME=${LINK##*/}
  [ "$(get "$LINK/")" = 200 ] && grep -q 'First version' "$T/page" || fail "the page is not online"
  [ "$(get "$LINK/css/site.css")" = 200 ] || fail "the stylesheet is not online"
  [ "$(get "$LINK/.env")" = 404 ] && [ "$(get "$LINK/link.html")" = 404 ] || fail "a hidden file or a link is online"
  ok "the page and its stylesheet are online, hidden files are not"
  [ -n "$(mode .publish-html-keys)" ] || fail "the key file is not mode 600"
  ok "key file has mode 600"
  run site; expect "a second publish of the same folder is refused" 1 "already published as $NAME"
  run check site --name "$NAME"; expect "a taken name is reported" 1 "is taken"
  run_with_key ek_wrong update site --name "$NAME"; expect "a wrong key is refused" 1 "not_your_site"

  sed 's/First/Second/' site/index.html >"$T/new" && cp "$T/new" site/index.html
  run update site; expect "update a folder" 0 "version 2"
  [ "$(cat "$T/out")" = "$LINK" ] || fail "the URL changed"
  wait_for "$LINK/" 200 'Second version' || fail "the update is not online"
  ok "the update is online under the same URL"

  echo '<!doctype html><title>publish-html test</title><h1>Third version</h1>' >page.html
  KEY=$(cut -f 2 .publish-html-keys)
  mv .publish-html-keys "$T/keys"
  run_with_key "$KEY" update page.html --name "$NAME"
  [ ! -e .publish-html-keys ] || fail "a key file was made in CI"
  mv "$T/keys" .publish-html-keys
  expect "update with the key from the environment, as in CI" 0 "version 3"

  (cd site && zip -q ../upload.zip index.html css/site.css)
  run update upload.zip --name "$NAME"; expect "update from a ZIP" 0 "version 4"

  run delete "$NAME"; expect "delete" 0 "Deleted"
  NAME=
  wait_for "$LINK/" 404 || fail "the page is still online"
  ok "the page is gone"
  echo "All $COUNT live tests passed."
  exit 0
fi

# The stand-in writes down its arguments and standard input and answers from files.
mkdir "$T/bin" "$T/answer"
cat >"$T/bin/curl" <<'EOF'
#!/bin/sh
echo "$*" >>"$FAKE/args"
cat >>"$FAKE/stdin"
for last; do :; done
while [ $# -gt 0 ]; do
  case $1 in
    -o) out=$2; shift ;;
    -D) [ ! -f "$FAKE/headers" ] || cp "$FAKE/headers" "$2"; shift ;;
    -X) method=$2; shift ;;
    --data-binary) cp "${2#@}" "$FAKE/upload"; shift ;;
  esac
  shift
done
case "$method $last" in
  *validate*) answer=validate ;;
  *) answer=$method ;;
esac
if [ -f "$FAKE/fail" ]; then
  left=$(cat "$FAKE/fail")
  if [ "$left" -gt 0 ]; then
    echo $((left - 1)) >"$FAKE/fail"
    echo 'curl: (7) no connection' >&2
    exit 7
  fi
fi
tail -n +2 "$FAKE/$answer" >"$out"
head -n 1 "$FAKE/$answer" | tr -d '\n'
EOF
chmod +x "$T/bin/curl"
FAKE=$T/answer
PATH=$T/bin:$PATH
export FAKE PATH
answer() { printf '%s\n%s\n' "$2" "$3" >"$FAKE/$1"; }
reset() { rm -f "$FAKE/args" "$FAKE/stdin" "$FAKE/upload" "$FAKE/fail"; }
answer validate 200 '{"ok":true,"files":[{"path":"css/site.css","size_bytes":19},{"path":"index.html","size_bytes":9}],"size_bytes":28,"ignored":[],"warnings":[]}'
answer POST 201 '{"slug":"calm-river-1","url":"https://host.example/calm-river-1","edit_key":"ek_test-KEY_1","version":1,"ignored":["a ]\"b.txt"],"warnings":[{"code":"c","message":"\"/a.css\" starts with \u003c/\u003e","file":"index.html"}]}'
answer PUT 200 '{"slug":"calm-river-1","url":"https://host.example/calm-river-1","version":2,"ignored":[],"warnings":[]}'
answer DELETE 204 ''

run; expect "no arguments" 2 "Usage"
run nothing.html; expect "missing path" 1 "does not exist"
run site --name Bad_Name; expect "bad name" 2 "lowercase"
run site --nmae x; expect "unknown option" 2 "unknown option"
run site other; expect "two paths" 2 "second one"
run test.txt; expect "missing text file" 1 "does not exist"
echo x >test.txt; run test.txt; expect "wrong type" 1 "not an .html file"
mkdir empty; run empty; expect "folder without index.html" 1 "no index.html"
run update site; expect "update before publish" 1 "was not published from here"
run list; expect "empty list" 0 "No sites"

reset; run check site; expect "check" 0 "Nothing was published"
[ "$(grep -c validate "$FAKE/args")" -eq 1 ] && ! grep -q '/v1/sites' "$FAKE/args" || fail "check sent something else"
[ ! -e .publish-html-keys ] || fail "check made a key file"
ok "check only asks /v1/validate"

answer validate 422 '{"error":{"code":"file_type_not_allowed","message":"Not allowed: \"a.pdf\".","fix":"Remove them."}}'
reset; run site; expect "a refused check stops the publish" 1 'Not allowed: "a.pdf". (file_type_not_allowed, HTTP 422)'
! grep -q '/v1/sites' "$FAKE/args" || fail "it published after a refused check"
answer validate 429 '{"error":{"code":"rate_limited","message":"Too many.","fix":"Wait."}}'
printf 'HTTP/2 429\r\nretry-after: 77\r\n\r\n' >"$FAKE/headers"
run site; expect "the wait after too many requests is shown" 1 "Retry-After: 77 seconds"
rm "$FAKE/headers"
answer validate 200 '{"ok":true,"slug_available":false,"warnings":[],"ignored":[]}'
run site --name taken-name; expect "taken name" 1 "is taken"
answer validate 200 '{"ok":true,"slug_available":true,"warnings":[],"ignored":[]}'

reset; run site --name calm-river-1 --no-remix; expect "publish" 0 "Published calm-river-1"
[ "$(cat "$T/out")" = https://host.example/calm-river-1 ] || fail "stdout is not just the URL"
ok "stdout is the URL and nothing else"
grep -Fq 'left out by the host: a ]"b.txt' "$T/err" && grep -Fq 'warning: "/a.css" starts with </>' "$T/err" || fail "notes of the host"
ok "what the host left out and warned about is shown"
grep -q 'slug=calm-river-1&remix=false' "$FAKE/args" || fail "query"
ok "name and --no-remix are sent"
unzip -l "$FAKE/upload" >"$T/out"
grep -q 'css/site.css' "$T/out" && ! grep -Eq '\.env|link\.html' "$T/out" || fail "contents of the ZIP"
ok "hidden files and links stay out of the ZIP"
[ -n "$(mode .publish-html-keys)" ] || fail "mode of the key file"
ok "key file has mode 600"
if command -v git >/dev/null; then
  git status --porcelain --untracked-files=all >"$T/out"
  ! grep -q publish-html-keys "$T/out" || fail "git sees the key file"
  ok "git ignores the key file"
fi

run site; expect "no second copy of a published folder" 1 "already published as calm-river-1"
reset; run update site; expect "update finds the site by its path" 0 "version 2"
grep -q 'Bearer ek_test-KEY_1' "$FAKE/stdin" && ! grep -q 'ek_test' "$FAKE/args" || fail "how the key is passed"
ok "the key is not in the arguments of curl"
run_with_key ek_ci update site; expect "key without a name" 2 "needs the name"
run_with_key 'a"b' update site --name calm-river-1; expect "odd key" 1 "no edit key has"

reset; echo 2 >"$FAKE/fail"; run update site; expect "retry after a lost connection" 0 "version 2"
[ "$(grep PUT "$FAKE/args" | sed 's/.*Idempotency-Key: \([^ ]*\).*/\1/' | sort -u | wc -l)" -eq 1 ] || fail "idempotency key changed"
reset; echo 9 >"$FAKE/fail"; run update site; expect "no connection" 1 "no connection"
reset; echo '<img src="a.png"><a href="https://host.example/b.png">' >page.html
run check page.html; expect "single page with local files" 0 'src="a.png"'
run delete calm-river-1; expect "delete" 0 "Deleted calm-river-1"
run list; expect "list" 0
grep -q '^deleted' "$T/out" || fail "state after delete"
ok "list shows the deleted site"
run delete unknown-name; expect "delete without a key" 1 "no edit key"
echo "All $COUNT tests passed."
