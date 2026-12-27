#!/usr/bin/env bash
# Fetches the pinned PDFium revision into third_party/pdfium, with only the
# folders the library is built from, and the few files of Chromium's build
# and of dragonbox and fast_float it includes into third_party/pdfium-deps.
# FreeType, lcms2, libjpeg, zlib, ICU, OpenJPEG and Abseil come from the system.
#
# Every host here has to serve the pinned revision as the pinned tree, so a
# mirror that disagrees fails the build rather than quietly changing what is
# compiled.
#
# Nothing is left in third_party/pdfium-deps until every file in it has been
# matched against scripts/pdfium-checksums.txt. That record gives the SHA-256 of
# each file it expects and of no others, so a file that arrives without being
# named, a named file that does not arrive, and a named file whose bytes
# disagree are each a reason to write nothing at all. A record that is missing,
# empty or malformed stops the fetch too: a list that cannot be read verifies
# nothing, which is what an absent check would have to mean.
#
# Set MORI_PDFIUM_URLS to a space separated list of PDFium hosts,
# MORI_CHROMIUM_GIT and MORI_GITHUB to the places the dependencies are read
# from, MORI_PDFIUM_CHECKSUMS to another record, and MORI_FETCH_ATTEMPTS to how
# many times each download is tried.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PDFIUM_URLS=${MORI_PDFIUM_URLS:-https://pdfium.googlesource.com/pdfium https://github.com/chromium/pdfium}
PDFIUM_BRANCH=chromium/8158
PDFIUM_REVISION=99da130a26ad610843d041a509efd8ea68cc05b7
# The tree at PDFIUM_REVISION. Measured on pdfium.googlesource.com and
# confirmed identical on github.com/chromium/pdfium on 2026-12-25.
PDFIUM_TREE=20a3f1f24c09b46ae4eb43f3ab61bdd73b7362a7
# The revisions PDFium's DEPS names at PDFIUM_REVISION. Chromium's mirrors of
# dragonbox and fast_float and the projects' own repositories hold the same
# commits with the same trees, measured the same way.
CHROMIUM_GIT=${MORI_CHROMIUM_GIT:-https://chromium.googlesource.com}
GITHUB=${MORI_GITHUB:-https://github.com}
BUILD_REVISION=0c62137b8623a3fab2c6aa5d7c94f719b3aa31f6
DRAGONBOX_REVISION=beeeef91cf6fef89a4d4ba5e95d47ca64ccb3a44
DRAGONBOX_TREE=176383f02746d0248e7b04409367f691cc231cef
FAST_FLOAT_REVISION=42f254836ee416ffcf2f4e6576260003ac33d48c
FAST_FLOAT_TREE=3a319ac45a0905d1ddfb4b6886f38116c890313b
CHECKSUMS=${MORI_PDFIUM_CHECKSUMS:-$SCRIPT_DIR/pdfium-checksums.txt}
# Where a host is fetched into before it is believed. A failed blobless fetch
# leaves the host's URL in the repository config as the place to ask for the
# blobs, and a later checkout then goes back to that dead host for them, so
# every attempt gets a repository of its own that is thrown away on failure.
# The paths below are made absolute once this script has moved into
# third_party: the checks run from inside the directory they are checking, and a
# record named relative to wherever the script stood then points at nothing.
WORK=.pdfium-fetch
# The same for the dependencies: they are assembled here, checked there, and
# only moved into place once every file in them is the file the record named.
STAGE=.pdfium-deps.staging
# What is written into the stage, and the path each of its files came from when
# that was a project's own repository rather than a gitiles archive. The
# provenance stays outside the directory, so what is inside it is upstream's
# files and nothing else.
RECORD=.pdfium-deps.record
PROVENANCE=.pdfium-deps.provenance

# A count of attempts per source, outside that range the default is used so a
# mistyped environment variable cannot mean "never retry" or "retry forever".
ATTEMPTS=${MORI_FETCH_ATTEMPTS:-3}
[[ "$ATTEMPTS" =~ ^[1-9]$ ]] || { echo "MORI_FETCH_ATTEMPTS must be a digit, using 3" >&2; ATTEMPTS=3; }

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
fail() { log "$*"; exit 1; }

# A pin has to be an object id. One that has been broken by an edit or by an
# environment variable turns into a question no host can answer, and a script
# that then reported "the host did not serve it" would look like a check that
# had worked.
for pin in PDFIUM_REVISION PDFIUM_TREE BUILD_REVISION DRAGONBOX_REVISION DRAGONBOX_TREE \
    FAST_FLOAT_REVISION FAST_FLOAT_TREE; do
  [[ "${!pin}" =~ ^[0-9a-f]{40}$ ]] || fail "$pin is not a git object id: ${!pin}"
done

mkdir -p "$SCRIPT_DIR/../third_party"
cd "$SCRIPT_DIR/../third_party"
WORK="$PWD/$WORK" STAGE="$PWD/$STAGE" RECORD="$PWD/$RECORD" PROVENANCE="$PWD/$PROVENANCE"

# Anything left behind by a fetch that stopped part way through goes with it: a
# half-written stage must not be there for the next run to find.
cleaning() {
  rm -rf "$STAGE" "$RECORD" "$PROVENANCE"
  local f
  for f in "$STAGE".archive.*; do [[ -e "$f" ]] && rm -f "$f"; done
  # A trap that ends on the loop above returning false would give a fetch that
  # worked an exit status of its own.
  return 0
}
trap cleaning EXIT

# load_record: read the checksums file, or say what is wrong with it. Sets
# MANIFEST to the paths it names and writes the lines a checksum tool reads to
# $RECORD, comments and blank lines left out.
#
# Each line has to be a SHA-256, a separator and a plain relative path. A path
# that is absolute, that climbs out of the directory being filled, that holds
# whitespace, or that nothing can be hashed against is refused here rather than
# at the point where it would already have written a file somewhere.
MANIFEST=()
load_record() {
  if [[ ! -f "$CHECKSUMS" ]]; then
    fail "no checksums file to read at $CHECKSUMS: nothing can be verified"
  elif [[ ! -r "$CHECKSUMS" ]]; then
    fail "the checksums file $CHECKSUMS cannot be read: nothing can be verified"
  fi
  : > "$RECORD" || fail "cannot write $RECORD"
  local line number=0 path
  while IFS= read -r line || [[ -n "$line" ]]; do
    number=$((number + 1))
    if [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]]; then continue; fi
    if [[ ! "$line" =~ ^([0-9a-f]{64})\ [\ *](.+)$ ]]; then
      fail "line $number of $CHECKSUMS is not a SHA-256, a separator and a path: $line"
    fi
    path=${BASH_REMATCH[2]}
    if [[ "$path" == /* ]]; then
      fail "line $number of $CHECKSUMS names $path, which is not a file inside the dependencies"
    fi
    if [[ "$path" =~ (^|/)\.\.(/|$) ]]; then
      fail "line $number of $CHECKSUMS names $path, which climbs out of the dependencies"
    fi
    if [[ "$path" == *[[:space:]]* ]]; then
      fail "line $number of $CHECKSUMS names a path with a space in it: $path"
    fi
    printf '%s\n' "$line" >> "$RECORD"
    MANIFEST+=("$path")
  done < "$CHECKSUMS"
  (( ${#MANIFEST[@]} > 0 )) || fail "$CHECKSUMS names no file at all, so it verifies nothing"
}

# verified <dir>: every file the record names is there, nothing that it does not
# name is, and every byte matches. Non regular files are refused as well, since
# what belongs here is a header, not a link pointing somewhere else.
# Every reason is logged; the caller decides whether to keep going.
verified() {
  local dir=$1 other listed found extra missing out
  if [[ ! -d "$dir" ]]; then log "$dir is not there to be checked"; return 1; fi
  other=$(cd "$dir" && find . -mindepth 1 ! -type d ! -type f)
  if [[ -n "$other" ]]; then
    log "$dir holds something that is not a plain file: $(printf '%s' "$other" | tr '\n' ' ')"
    return 1
  fi
  listed=$(mktemp) || return 1
  found=$(mktemp) || { rm -f "$listed"; return 1; }
  printf '%s\n' "${MANIFEST[@]}" | LC_ALL=C sort > "$listed"
  (cd "$dir" && find . -mindepth 1 ! -type d | sed -e 's|^\./||') | LC_ALL=C sort > "$found"
  extra=$(LC_ALL=C comm -13 "$listed" "$found")
  missing=$(LC_ALL=C comm -23 "$listed" "$found")
  rm -f "$listed" "$found"
  if [[ -n "$extra" ]]; then
    log "$dir holds files the record does not name: $(printf '%s' "$extra" | tr '\n' ' ')"
    return 1
  fi
  if [[ -n "$missing" ]]; then
    log "$dir is missing files the record names: $(printf '%s' "$missing" | tr '\n' ' ')"
    return 1
  fi
  if ! out=$(cd "$dir" && sha256sum --check --strict --quiet "$RECORD" 2>&1); then
    log "the bytes in $dir are not what the record measured:"
    printf '%s\n' "$out" | while IFS= read -r line; do log "  $line"; done
    return 1
  fi
  return 0
}

# curl_to <url> <file>: a whole response or nothing. Each attempt writes its own
# file, so a transfer that dies halfway cannot leave a partial body behind.
curl_to() {
  local tmp
  tmp=$(mktemp "$2.XXXXXX") || return 1
  if curl --fail --silent --show-error --location --retry 3 --retry-delay 5 \
      --retry-all-errors --connect-timeout 20 --max-time 900 "$1" -o "$tmp"; then
    mv -f "$tmp" "$2"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# try_host <url>: one PDFium host, at most $ATTEMPTS tries with a growing pause.
# Ends with the revision in $WORK, or removes it. A host serving the commit as
# the wrong tree is dropped without retrying it, because it is wrong.
try_host() {
  local url=$1 attempt tree
  for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
    rm -rf "$WORK"
    if git init --quiet --initial-branch=main "$WORK" \
        && ( cd "$WORK" && git fetch --quiet --filter=blob:none --depth 1 "$url" "$PDFIUM_REVISION" ) \
        && tree=$(git -C "$WORK" rev-parse "$PDFIUM_REVISION^{tree}"); then
      if [[ "$tree" != "$PDFIUM_TREE" ]]; then
        log "$url serves $PDFIUM_REVISION as tree $tree, expected $PDFIUM_TREE; not using it"
        rm -rf "$WORK"
        return 2
      fi
      return 0
    fi
    log "$url: attempt $attempt of $ATTEMPTS failed"
    rm -rf "$WORK"
    (( attempt < ATTEMPTS )) && sleep $(( attempt * 15 ))
  done
  return 1
}

# fetch_folder <gitiles path> <revision> <folder> <dest> <origin url> <tree>
# The gitiles archive is primary, the project's own repository the fallback.
# An archive whose members name a path outside the folder asked for is not
# retried and not unpacked: it is the archive that is wrong, not the transfer.
fetch_folder() {
  local path=$1 revision=$2 folder=$3 dest=$4 url=$5 tree=$6
  mkdir -p "$dest"
  local attempt archive members
  for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
    members=
    archive=$(mktemp "$STAGE.archive.XXXXXX") || return 1
    if curl_to "$CHROMIUM_GIT/$path/+archive/$revision/$folder.tar.gz" "$archive" \
        && members=$(tar tzf "$archive" 2>/dev/null) \
        && ! printf '%s\n' "$members" | grep -qE '(^/|(^|/)\.\.(/|$))'; then
      if tar xzf "$archive" -C "$dest" --no-same-owner; then
        rm -f "$archive"
        return 0
      fi
    elif [[ -n "$members" ]] && printf '%s\n' "$members" | grep -qE '(^/|(^|/)\.\.(/|$))'; then
      rm -f "$archive"
      log "$CHROMIUM_GIT/$path served an archive of $folder naming a path outside it; not unpacking it"
      break
    fi
    rm -f "$archive"
    log "$CHROMIUM_GIT/$path: attempt $attempt of $ATTEMPTS failed"
    if (( attempt < ATTEMPTS )); then sleep $(( attempt * 15 )); fi
  done
  log "the gitiles archive of $path did not work, trying $url"
  local work
  work=$(mktemp -d) || return 1
  if git init --quiet --initial-branch=main "$work" \
      && ( cd "$work" && git fetch --quiet --depth 1 "$url" "$revision" ) \
      && [[ "$(git -C "$work" rev-parse "$revision^{tree}")" == "$tree" ]] \
      && ( cd "$work" && git checkout --quiet --detach "$revision" ); then
    local strange
    strange=$(cd "$work" && find "$folder" ! -type d ! -type f 2>/dev/null)
    if [[ -z "$strange" ]] && [[ -n "$(cd "$work" && find "$folder" -type f)" ]]; then
      cp -a "$work/$folder/." "$dest/"
      rm -rf "$work"
      printf '%s\t%s\t%s\n' "$url" "$revision" "$tree" >> "$PROVENANCE"
      log "$path came from $url"
      return 0
    fi
    log "$url served $folder of $path as something other than plain files"
  fi
  rm -rf "$work"
  log "no source served $path at $revision as tree $tree"
  return 1
}

load_record

if [[ "$(git -C pdfium rev-parse --verify --quiet HEAD 2>/dev/null)" != "$PDFIUM_REVISION" ]]; then
  fetched_from=
  for url in $PDFIUM_URLS; do
    log "fetching $PDFIUM_BRANCH ($PDFIUM_REVISION) from $url"
    try_host "$url" || continue
    rm -rf pdfium
    mv "$WORK" pdfium
    # Keep the host that served the checkout as origin, so the next maintenance
    # fetch and "git remote -v" say where these sources came from.
    git -C pdfium remote remove origin 2>/dev/null || true
    git -C pdfium remote add origin "$url"
    fetched_from=$url
    # Which host a checkout came from is recorded next to it, not inside it, so
    # the vendored tree stays exactly what upstream publishes.
    printf 'url=%s\nbranch=%s\nrevision=%s\ntree=%s\nfetched=%s\n' \
        "$url" "$PDFIUM_BRANCH" "$PDFIUM_REVISION" "$PDFIUM_TREE" \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > pdfium.provenance
    log "got $PDFIUM_REVISION from $url"
    break
  done
  rm -rf "$WORK"
  [[ -n "$fetched_from" ]] || fail "no host served $PDFIUM_REVISION: $PDFIUM_URLS"
fi

(
  cd pdfium
  # `git sparse-checkout set --cone <dirs>` does not understand the flag on
  # every git this runs under — measured on 2.34.1, where `--cone` becomes the
  # first pattern, the tree comes out half-written and every command still
  # reports success. `init --cone` followed by `set <dirs>` means the same thing
  # on old and new git.
  git sparse-checkout init --cone
  git sparse-checkout set constants core fpdfsdk fxjs public third_party/agg23 \
      third_party/bigint third_party/freetype
  git checkout --quiet --detach "$PDFIUM_REVISION"
  # A checkout can leave files out and still report success when the objects
  # were fetched without their blobs and the host holding them is unreachable,
  # so two headers the build starts from are checked before anything is believed.
  for file in public/fpdfview.h fpdfsdk/fpdf_view.cpp; do
    [[ -s "$file" ]] || { log "$PDFIUM_REVISION is incomplete, $file is missing"; exit 1; }
  done
)

deps=pdfium-deps
# Which revision was fetched last is written beside the directory, not inside
# it: everything in pdfium-deps has to be a file the record names, and a marker
# of the script's own would be refused as one too many on the next run.
stamp="$deps.revision"
if [[ "$(cat "$stamp" 2>/dev/null)" == "$PDFIUM_REVISION" ]] && verified "$deps"; then
  log "pdfium-deps already holds the ${#MANIFEST[@]} files the record names"
  rm -f "$RECORD"
  exit 0
fi

# An old stamp only says which revision was fetched last time. When the
# directory under it no longer matches the record, that directory is what has to
# go, and the message says so rather than the fetch looking like a first run.
if [[ -d "$deps" ]]; then
  log "what is in pdfium-deps is not what the record describes, fetching it again"
fi
rm -rf "$STAGE" "$PROVENANCE" "$deps.provenance"
mkdir -p "$STAGE/build"

for file in build_config.h buildflag.h; do
  # Chromium's build folder is only reachable through chromium/src, which
  # mirrors none of it at this revision, so the retries, the record and the
  # stamp are what keep a failed or half-done fetch from being used.
  for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
    if curl_to "$CHROMIUM_GIT/chromium/src/build/+/$BUILD_REVISION/$file?format=TEXT" \
        "$STAGE/build/$file.enc" \
        && base64 --decode < "$STAGE/build/$file.enc" > "$STAGE/build/$file"; then
      rm -f "$STAGE/build/$file.enc"
      break
    fi
    log "$CHROMIUM_GIT/chromium/src/build/$file: attempt $attempt of $ATTEMPTS failed"
    rm -f "$STAGE/build/$file.enc" "$STAGE/build/$file"
    if (( attempt < ATTEMPTS )); then sleep $(( attempt * 15 )); fi
    if (( attempt == ATTEMPTS )); then fail "no source served $file at $BUILD_REVISION"; fi
  done
done
fetch_folder external/github.com/jk-jeon/dragonbox "$DRAGONBOX_REVISION" include \
    "$STAGE/dragonbox/include" "$GITHUB/jk-jeon/dragonbox" "$DRAGONBOX_TREE"
fetch_folder external/github.com/fastfloat/fast_float "$FAST_FLOAT_REVISION" include \
    "$STAGE/fast_float/include" "$GITHUB/fastfloat/fast_float" "$FAST_FLOAT_TREE"

# No rm -rf "$STAGE" here: the EXIT trap below removes it, and every case that reaches
# this refusal is checked against that, so the trap is what is tested.
if ! verified "$STAGE"; then
  fail "the dependencies that arrived are not the ones $CHECKSUMS describes; nothing was written to $deps"
fi
if [[ -s "$PROVENANCE" ]]; then
  mv "$PROVENANCE" "$deps.provenance"
else
  rm -f "$PROVENANCE" "$deps.provenance"
fi
# The directory is in place and every file in it has been matched, so from here
# the stamp is written last: a half-built pdfium-deps never carries one.
rm -rf "$deps"
mv "$STAGE" "$deps"
echo "$PDFIUM_REVISION" > "$stamp"
log "pdfium-deps holds the ${#MANIFEST[@]} files the record names"
rm -f "$RECORD"
