#!/bin/sh
# publish-html.sh: publish an HTML file, a folder or a ZIP and get a public URL.
# Needs: sh, curl, awk, od, and zip for folders. No account.
# https://github.com/bon5co/publish-html (MIT). Host: https://bon5.co
set -eu
umask 077
LC_ALL=C
export LC_ALL

API=${PUBLISH_HTML_API:-https://bon5.co}
SOURCE=${PUBLISH_HTML_SOURCE:-github-publish-html}
STORE=${PUBLISH_HTML_KEYS:-.publish-html-keys}
TAB=$(printf '\t')

usage() {
  cat <<'EOF'
Usage:
  publish-html.sh PATH [--name NAME] [--no-remix]   publish, print the public URL
  publish-html.sh check PATH [--name NAME]          check only, store nothing
  publish-html.sh update PATH [--name NAME]         replace the site, same URL
  publish-html.sh delete NAME                       take the site offline
  publish-html.sh list                              sites in the local key file

PATH is an .html file, a folder with index.html at its root, or a .zip of one.
Hidden files and symbolic links in a folder are never uploaded.
--no-remix stops other people from downloading the upload and publishing a
changed copy of it on the host.

Environment:
  PUBLISH_HTML_KEYS     key file (default: .publish-html-keys in this folder)
  PUBLISH_HTML_KEY      edit key for update and delete, for CI; needs the name
  PUBLISH_HTML_SOURCE   what the host is told about where you found it

Exit status: 0 done, 1 failed, 2 wrong usage.
EOF
}

say() { printf '%s\n' "$*" >&2; }
die() { say "error: $*"; exit 1; }
misuse() { say "error: $*"; say "Run 'publish-html.sh --help' for the usage."; exit 2; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 is not installed. $2"; }

# Turns one JSON document into lines of "path<TAB>value", such as
# "warnings.0.message<TAB>text", so that jq is not needed.
flatten_json() {
  awk '
    function text(   out, c, h) {
      out = ""; i++
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "\"") { i++; return out }
        if (c == "\\") {
          i++; c = substr(s, i, 1)
          if (c == "u") {
            h = tolower(substr(s, i + 1, 4)); i += 4
            if (h == "003c") c = "<"
            else if (h == "003e") c = ">"
            else if (h == "0026") c = "&"
            else if (h == "0027") c = "\047"
            else c = "\\u" h
          } else if (c ~ /[nrtbf]/) c = " "
        }
        out = out c; i++
      }
      return out
    }
    function blanks() { while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++ }
    function value(path,   c, k, j, sep) {
      blanks(); c = substr(s, i, 1); sep = (path == "" ? "" : ".")
      if (c == "{") {
        i++; blanks()
        while (i <= n && substr(s, i, 1) != "}") {
          k = text(); blanks(); i++; value(path sep k); blanks()
          if (substr(s, i, 1) == ",") i++
          blanks()
        }
        i++
      } else if (c == "[") {
        i++; j = 0; blanks()
        while (i <= n && substr(s, i, 1) != "]") {
          value(path sep j++); blanks()
          if (substr(s, i, 1) == ",") i++
          blanks()
        }
        i++
      } else if (c == "\"") print path "\t" text()
      else {
        k = ""
        while (i <= n && substr(s, i, 1) !~ /[],} \t\r\n]/) { k = k substr(s, i, 1); i++ }
        if (k == "") i = n + 1
        print path "\t" k
      }
    }
    { s = s $0 " " }
    END { n = length(s); i = 1; if (s ~ /^[ ]*[{[]/) value("") }
  '
}

# The value of one field of the last answer, or nothing.
field() {
  awk -v want="$1" '{ t = index($0, "\t"); if (substr($0, 1, t - 1) == want) { print substr($0, t + 1); exit } }' "$WORK/flat"
}

# call METHOD PATH [CONTENT_TYPE FILE]: sets STATUS, fills $WORK/flat.
# One idempotency key covers all attempts, so a retry never publishes twice.
call() {
  method=$1; url=$API$2; type=${3:-}; file=${4:-}
  hex=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  idem=$(printf '%s' "$hex" | sed 's/^\(.\{8\}\)\(.\{4\}\).\(.\{3\}\).\(.\{3\}\)\(.\{12\}\)$/\1-\2-4\3-8\4-\5/')
  attempt=1
  while :; do
    : >"$WORK/body"
    : >"$WORK/headers"
    set -- -sS -X "$method" --connect-timeout 15 --max-time 180 \
      -H "Idempotency-Key: $idem" -o "$WORK/body" -D "$WORK/headers" -w '%{http_code}' -K -
    if [ -n "$file" ]; then
      set -- "$@" -H "Content-Type: $type" --data-binary "@$file"
    fi
    # The key goes in through standard input: arguments show up in ps.
    if STATUS=$(if [ -n "$KEY" ]; then printf 'header = "Authorization: Bearer %s"\n' "$KEY"; fi |
      curl "$@" "$url" 2>"$WORK/curl-error"); then
      case $STATUS in 5??) ;; *) break ;; esac
    else
      STATUS=000
    fi
    [ "$attempt" -lt 3 ] || break
    sleep "$attempt"
    attempt=$((attempt + 1))
  done
  flatten_json <"$WORK/body" >"$WORK/flat"
}

# Explains the last answer and stops, unless it was a 2xx.
require_ok() {
  case $STATUS in 2??) return 0 ;; esac
  if [ "$STATUS" = 000 ]; then
    say "error: no answer from $API: $(cat "$WORK/curl-error")"
  elif [ -n "$(field error.code)" ]; then
    say "error: $(field error.message) ($(field error.code), HTTP $STATUS)"
    say "fix: $(field error.fix)"
    wait=$(tr -d '\r' <"$WORK/headers" | awk 'tolower($1) == "retry-after:" { print $2 }')
    [ -z "$wait" ] || say "Retry-After: $wait seconds"
  else
    say "error: HTTP $STATUS from $API, and the answer is not one this script knows."
  fi
  exit 1
}

show_notes() {
  awk '
    { t = index($0, "\t"); p = substr($0, 1, t - 1); v = substr($0, t + 1) }
    p ~ /^ignored\.[0-9]+$/ { print "left out by the host: " v }
    p ~ /^warnings\.[0-9]+\.message$/ { print "warning: " v }
  ' "$WORK/flat" >&2
}

# Sets TYPE and UPLOAD from PATH.
pack() {
  if [ -d "$1" ]; then
    [ -f "$1/index.html" ] || die "$1 has no index.html at its root."
    need zip "Install it (Debian: apt install zip, Alpine: apk add zip) or pass a .zip file."
    store_name=$(basename "$STORE")
    (cd "$1" && find . -name '.?*' -prune -o -type f ! -name "$store_name" -print) >"$WORK/files"
    (cd "$1" && find . -name '.?*' -prune -print -o -type l -print) | sed 's/^/not uploaded (hidden or a link): /' >&2
    (cd "$1" && zip -q -X -@ "$WORK/site.zip") <"$WORK/files" >&2 || die "zip failed."
    TYPE=application/zip UPLOAD=$WORK/site.zip
  elif [ -f "$1" ]; then
    [ -s "$1" ] || die "$1 is empty."
    case $1 in
      *.zip | *.ZIP) TYPE=application/zip ;;
      *.html | *.htm | *.HTML | *.HTM)
        TYPE=text/html
        links=$(grep -Eio '(src|href)="[^"#:/?][^":]*\.(css|js|mjs|png|jpe?g|gif|webp|svg|ico)"' "$1" | sort -u || :)
        if [ -n "$links" ]; then
          say "warning: $1 uses files that are not part of this upload. Publish the folder instead:"
          say "$links"
        fi
        ;;
      *) die "$1 is not an .html file, a .zip file or a folder." ;;
    esac
    cp "$1" "$WORK/upload"
    UPLOAD=$WORK/upload
  else
    die "$1 does not exist."
  fi
}

absolute() {
  if [ -d "$1" ]; then (cd "$1" && pwd -P)
  else printf '%s/%s\n' "$(cd "$(dirname "$1")" && pwd -P)" "$(basename "$1")"; fi
}

check_name() {
  case $1 in
    '' | -* | *- | *[!a-z0-9-]*) misuse "a name has lowercase letters, digits and hyphens inside: '$1'" ;;
  esac
}

# The key file: name, edit key, URL, local path and state, divided by tabs.
store_get() {
  [ -f "$STORE" ] || return 0
  awk -F '\t' -v name="$1" -v col="$2" '$1 == name { v = $col } END { if (v != "") print v }' "$STORE"
}
store_find_path() {
  [ -f "$STORE" ] || return 0
  WANT=$1 awk -F '\t' '$4 == ENVIRON["WANT"] { print $1 }' "$STORE"
}
store_set_state() {
  [ -f "$STORE" ] || return 0
  awk -F '\t' -v OFS='\t' -v name="$1" -v state="$2" '$1 == name { $5 = state } { print }' "$STORE" >"$WORK/store"
  cat "$WORK/store" >"$STORE"
}

# Makes the key file private and unknown to git before anything is published.
store_prepare() {
  dir=$(dirname "$STORE"); base=$(basename "$STORE")
  [ -d "$dir" ] || die "the folder of the key file does not exist: $dir"
  if command -v git >/dev/null 2>&1 && (cd "$dir" && git rev-parse --is-inside-work-tree) >/dev/null 2>&1; then
    if (cd "$dir" && git ls-files --error-unmatch -- "$base") >/dev/null 2>&1; then
      die "$STORE is tracked by git. Take it out first: git rm --cached $STORE"
    fi
    if ! (cd "$dir" && git check-ignore -q -- "$base"); then
      (
        cd "$dir"
        exclude=$(git rev-parse --git-path info/exclude)
        mkdir -p "$(dirname "$exclude")"
        printf '\n%s\n' "$base" >>"$exclude"
        git check-ignore -q -- "$base"
      ) || die "could not make git ignore $STORE. Add it to .gitignore."
      say "git now ignores $base (added to .git/info/exclude)"
    fi
  fi
  { touch "$STORE" && chmod 600 "$STORE"; } || die "cannot write $STORE"
}

# With the key of the site, the host applies the limits of the plan of that site.
validate() {
  query=
  [ -z "$1" ] || query="?slug=$1"
  call POST "/v1/validate$query" "$TYPE" "$UPLOAD"
  require_ok
}

# Sets NAME and KEY for update and delete.
find_site() {
  if [ -n "${PUBLISH_HTML_KEY:-}" ]; then
    [ -n "$NAME" ] || misuse "PUBLISH_HTML_KEY needs the name of the site too."
    KEY=$PUBLISH_HTML_KEY
  else
    if [ -z "$NAME" ]; then
      NAME=$(store_find_path "$(absolute "$1")")
      case $NAME in
        '') die "$1 was not published from here ($STORE). Give --name, or publish it first." ;;
        *"
"*) die "$1 was published under more than one name. Give --name." ;;
      esac
    fi
    KEY=$(store_get "$NAME" 2)
    [ -n "$KEY" ] || die "no edit key for $NAME in $STORE. Without the key nobody can change the site."
  fi
  case $KEY in *[!A-Za-z0-9_.-]*) die "the edit key has characters that no edit key has." ;; esac
}

do_publish() {
  path=$(absolute "$1")
  known=$(store_find_path "$path" | head -n 1)
  [ -z "$known" ] || die "$1 is already published as $known. To change that site: publish-html.sh update $1 --name $known"
  case $path in *"$TAB"*) die "a path with a tab in it cannot be kept in the key file." ;; esac
  validate "$NAME"
  [ "$(field slug_available)" != false ] || die "the name $NAME is taken. Choose another one, or leave --name out."
  store_prepare
  query="?source=$(printf '%s' "$SOURCE" | od -An -v -tx1 | tr -d ' \n' | sed 's/../%&/g')"
  [ -z "$NAME" ] || query="$query&slug=$NAME"
  [ "$REMIX" = yes ] || query="$query&remix=false"
  call POST "/v1/sites$query" "$TYPE" "$UPLOAD"
  require_ok
  name=$(field slug); key=$(field edit_key); link=$(field url)
  [ -n "$name" ] && [ -n "$key" ] && [ -n "$link" ] || die "published, but the answer has no name, key or URL: $(cat "$WORK/body")"
  printf '%s\t%s\t%s\t%s\tonline\n' "$name" "$key" "$link" "$path" >>"$STORE" || {
    say "The key could not be saved. Keep it, it is not shown again: $key"
    printf '%s\n' "$link"
    exit 1
  }
  show_notes
  say "Published $name. The edit key is in $STORE."
  say "Anyone can open the link, and search engines may list it."
  [ "$REMIX" = no ] || say "Others may download and remix the files. Publish with --no-remix to prevent that."
  printf '%s\n' "$link"
}

do_update() {
  find_site "$1"
  check_name "$NAME"
  validate "$NAME"
  call PUT "/v1/sites/$NAME" "$TYPE" "$UPLOAD"
  require_ok
  store_set_state "$NAME" online
  show_notes
  say "Updated $NAME to version $(field version). Caches can show the old one for about a minute."
  field url
}

do_delete() {
  find_site ""
  call DELETE "/v1/sites/$NAME"
  require_ok
  store_set_state "$NAME" deleted
  say "Deleted $NAME. Caches can show it for about a minute. Its key still works: an update puts the site back."
}

do_list() {
  [ -s "$STORE" ] || { say "No sites in $STORE."; return 0; }
  awk -F '\t' '{ print $5 "\t" $3 "\t" $4 }' "$STORE"
}

COMMAND=publish
case ${1:-} in
  '') usage >&2; exit 2 ;;
  -h | --help | help) usage; exit 0 ;;
  publish | check | update | delete | list) COMMAND=$1; shift ;;
esac

NAME='' TARGET='' REMIX=yes KEY=''
while [ $# -gt 0 ]; do
  case $1 in
    --name)
      [ $# -ge 2 ] || misuse "--name needs a value."
      NAME=$2; check_name "$NAME"; shift 2 ;;
    --no-remix)
      [ "$COMMAND" = publish ] || misuse "--no-remix is for publishing."
      REMIX=no; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) misuse "unknown option $1" ;;
    *)
      [ -z "$TARGET" ] || misuse "one path or name at a time, and '$1' is a second one."
      [ -n "$1" ] || misuse "the path is empty."
      TARGET=$1; shift ;;
  esac
done

if [ "$COMMAND" = list ]; then
  [ -z "$TARGET$NAME" ] || misuse "list takes nothing else."
  do_list
  exit 0
fi
[ -n "$TARGET" ] || misuse "$COMMAND needs a $([ "$COMMAND" = delete ] && echo name || echo path)."
need curl "Install curl first."

WORK=$(mktemp -d "${TMPDIR:-/tmp}/publish-html.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$COMMAND" = delete ]; then
  [ -z "$NAME" ] || misuse "delete takes the name without --name."
  NAME=$TARGET
  check_name "$NAME"
  do_delete
  exit 0
fi

pack "$TARGET"
case $COMMAND in
  publish) do_publish "$TARGET" ;;
  update) do_update "$TARGET" ;;
  check)
    validate "$NAME"
    show_notes
    awk -F '\t' '$1 ~ /^files\.[0-9]+\.path$/ { print $2 }' "$WORK/flat"
    [ "$(field slug_available)" != false ] || die "the name $NAME is taken."
    say "OK, $(field size_bytes) bytes. Nothing was published."
    ;;
esac
