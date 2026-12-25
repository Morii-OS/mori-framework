#!/usr/bin/env bash
# Fetches the pinned PDFium revision into third_party/pdfium, with only the
# folders the library is built from, and the few files of Chromium's build
# and of dragonbox and fast_float it includes into third_party/pdfium-deps.
# FreeType, lcms2, libjpeg, zlib, ICU, OpenJPEG and Abseil come from the
# system.
#
# Every host here has to serve the pinned revision as the pinned tree, so a
# mirror that disagrees fails the build rather than quietly changing what is
# compiled. Set MORI_PDFIUM_URLS to a space separated list of PDFium hosts and
# MORI_FETCH_ATTEMPTS to how many times each download is tried.
set -Eeuo pipefail

PDFIUM_URLS=${MORI_PDFIUM_URLS:-https://pdfium.googlesource.com/pdfium https://github.com/chromium/pdfium}
PDFIUM_BRANCH=chromium/8158
PDFIUM_REVISION=99da130a26ad610843d041a509efd8ea68cc05b7
# The tree at PDFIUM_REVISION. Measured on pdfium.googlesource.com and
# confirmed identical on github.com/chromium/pdfium on 2026-12-25.
PDFIUM_TREE=20a3f1f24c09b46ae4eb43f3ab61bdd73b7362a7
# The revisions PDFium's DEPS names at PDFIUM_REVISION. Chromium's mirrors of
# dragonbox and fast_float and the projects' own repositories hold the same
# commits with the same trees, measured the same way.
CHROMIUM_GIT=https://chromium.googlesource.com
BUILD_REVISION=0c62137b8623a3fab2c6aa5d7c94f719b3aa31f6
DRAGONBOX_REVISION=beeeef91cf6fef89a4d4ba5e95d47ca64ccb3a44
DRAGONBOX_TREE=176383f02746d0248e7b04409367f691cc231cef
FAST_FLOAT_REVISION=42f254836ee416ffcf2f4e6576260003ac33d48c
FAST_FLOAT_TREE=3a319ac45a0905d1ddfb4b6886f38116c890313b
# Where a host is fetched into before it is believed. A failed blobless fetch
# leaves the host's URL in the repository config as the place to ask for the
# blobs, and a later checkout then goes back to that dead host for them, so
# every attempt gets a repository of its own that is thrown away on failure.
WORK=.pdfium-fetch

# A count of attempts per source, outside that range the default is used so a
# mistyped environment variable cannot mean "never retry" or "retry forever".
ATTEMPTS=${MORI_FETCH_ATTEMPTS:-3}
[[ "$ATTEMPTS" =~ ^[1-9]$ ]] || { echo "MORI_FETCH_ATTEMPTS must be a digit, using 3" >&2; ATTEMPTS=3; }

mkdir -p "$(dirname "$0")/../third_party"
cd "$(dirname "$0")/../third_party"

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }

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

# fetch_folder <gitiles path> <revision> <dest> <folder> <origin url> <tree>
# The gitiles archive is primary, the project's own repository the fallback.
fetch_folder() {
  mkdir -p "$3"
  local attempt
  for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
    if curl_to "$CHROMIUM_GIT/$1/+archive/$2/$4.tar.gz" "$4.tar.gz" \
        && tar xzf "$4.tar.gz" -C "$3"; then
      rm -f "$4.tar.gz"
      return 0
    fi
    log "$CHROMIUM_GIT/$1: attempt $attempt of $ATTEMPTS failed"
    rm -f "$4.tar.gz"
    (( attempt < ATTEMPTS )) && sleep $(( attempt * 15 ))
  done
  log "the gitiles archive of $1 did not work, trying $5"
  local work
  work=$(mktemp -d)
  if git init --quiet --initial-branch=main "$work" \
      && ( cd "$work" && git fetch --quiet --depth 1 "$5" "$2" ) \
      && [[ "$(git -C "$work" rev-parse "$2^{tree}")" == "$6" ]] \
      && ( cd "$work" && git checkout --quiet --detach "$2" ); then
    cp -a "$work/$4/." "$3/"
    rm -rf "$work"
    [[ -n "$(ls -A "$3")" ]] || { log "$5 served an empty $4 of $1"; return 1; }
    printf '%s\t%s\t%s\n' "$5" "$2" "$6" >> pdfium-deps/hosts
    log "$1 came from $5"
    return 0
  fi
  rm -rf "$work"
  log "no source served $1 at $2 as tree $6"
  return 1
}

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
  [[ -n "$fetched_from" ]] || { log "no host served $PDFIUM_REVISION: $PDFIUM_URLS"; exit 1; }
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
stamp="$deps/.revision"
if [[ "$(cat "$stamp" 2>/dev/null)" != "$PDFIUM_REVISION" ]]; then
  rm -rf "$deps"
  mkdir -p "$deps/build"
  : > "$deps/hosts"
  for file in build_config.h buildflag.h; do
    # Chromium's build folder is only reachable through chromium/src, which
    # mirrors none of it at this revision, so the retries and the stamp are what
    # keep a failed or half-done fetch from being used.
    for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
      if curl_to "$CHROMIUM_GIT/chromium/src/build/+/$BUILD_REVISION/$file?format=TEXT" \
          "$deps/build/$file.enc" \
          && base64 --decode < "$deps/build/$file.enc" > "$deps/build/$file"; then
        rm -f "$deps/build/$file.enc"
        break
      fi
      log "$CHROMIUM_GIT/chromium/src/build/$file: attempt $attempt of $ATTEMPTS failed"
      rm -f "$deps/build/$file.enc" "$deps/build/$file"
      (( attempt < ATTEMPTS )) && sleep $(( attempt * 15 ))
      [[ $attempt -lt $ATTEMPTS ]] || { log "no source served $file at $BUILD_REVISION"; exit 1; }
    done
  done
  fetch_folder external/github.com/jk-jeon/dragonbox "$DRAGONBOX_REVISION" \
      "$deps/dragonbox/include" include https://github.com/jk-jeon/dragonbox "$DRAGONBOX_TREE"
  fetch_folder external/github.com/fastfloat/fast_float "$FAST_FLOAT_REVISION" \
      "$deps/fast_float/include" include https://github.com/fastfloat/fast_float "$FAST_FLOAT_TREE"
  echo "$PDFIUM_REVISION" > "$stamp"
fi
