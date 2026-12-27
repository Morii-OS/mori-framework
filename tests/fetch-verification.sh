#!/usr/bin/env bash
# Checks what scripts/fetch-pdfium.sh refuses.
#
# Each case below is a set of files that must NOT be believed, against fixtures
# this script makes: a header whose bytes differ by one, an archive holding a
# file the record does not name, an archive missing one that it does, an archive
# whose member names a path outside the folder it was fetched for, a member that
# is a link rather than a file, a record that is missing, blank, malformed or
# unsafe, a pin that is not an object id, a host serving the revision as another
# tree, a fallback repository whose tree disagrees, a transfer fragment an earlier
# run left beside the stage. Each has to end with no verified dependencies in
# place: not the directory, not the stamp beside it that tells a build the headers
# were checked, not the stage they are assembled in, not that fragment.
#
# Three cases are deliberately accepted, since a check that had silently stopped
# applying would otherwise read as a passing one: the exact files the record
# names, the same files arriving from a project's own repository when the archive
# host does not hold them, and a directory already in place that still matches. A
# fourth changes one of those files afterwards and shows the next run noticing.
#
# Nothing here reaches the network: the download host is a server on 127.0.0.1
# started below, and PDFium and the two projects are local git repositories.

# The pins and the record path below are set by the fixture file this script
# sources, which a linter cannot follow.
# shellcheck disable=SC2154
set -Eeuo pipefail

# A shell that cannot set the requested locale says so on stderr in a line that
# reads like a tool failure, which is what crashed() looks for.
export LC_ALL=C

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

work="$(mktemp -d)"
server=
stop() { if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; fi; }
trap 'stop; rm -rf "$work"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; if [[ -n "${2:-}" ]]; then printf '     %s\n' "$2"; fi; }

# A refusal has to be the script saying no, not a tool falling over on the way:
# otherwise a check that had stopped being reachable still reads as one that
# worked. These are the ways that happens here.
CRASHES='unbound variable|syntax error|command not found|Traceback|uninitialized|Segmentation|Killed'
crashed() { printf '%s\n' "$1" | grep -qE "$CRASHES"; }

# ------------------------------------------------------- what upstream holds
# The thirteen files the vendored dependencies consist of, under the names the
# real record uses, so that an extra or a missing one here is the same shape of
# problem as it would be in a build.
python3 - "$work" <<'PY'
import base64, hashlib, io, os, subprocess, sys, tarfile

work = sys.argv[1]
build_rev = '4' * 40
files = {
    'build/build_config.h': b'#define MORI_BUILD_CONFIG_H fixture\n',
    'build/buildflag.h': b'#define MORI_BUILDFLAG(cond) cond\n',
    'dragonbox/include/dragonbox/dragonbox.h': b'// dragonbox.h\n',
    'dragonbox/include/dragonbox/dragonbox_to_chars.h': b'// dragonbox_to_chars.h\n',
    'fast_float/include/fast_float/ascii_number.h': b'// ascii_number.h\n',
    'fast_float/include/fast_float/bigint.h': b'// bigint.h\n',
    'fast_float/include/fast_float/constexpr_feature_detect.h': b'// constexpr_feature_detect.h\n',
    'fast_float/include/fast_float/decimal_to_binary.h': b'// decimal_to_binary.h\n',
    'fast_float/include/fast_float/digit_comparison.h': b'// digit_comparison.h\n',
    'fast_float/include/fast_float/fast_float.h': b'// fast_float.h\n',
    'fast_float/include/fast_float/fast_table.h': b'// fast_table.h\n',
    'fast_float/include/fast_float/float_common.h': b'// float_common.h\n',
    'fast_float/include/fast_float/parse_number.h': b'// parse_number.h\n',
}
# kind -> (where a gitiles mirror of it sits, the project's own repository)
sources = {
    'dragonbox': ('external/github.com/jk-jeon/dragonbox', 'jk-jeon/dragonbox'),
    'fast_float': ('external/github.com/fastfloat/fast_float', 'fastfloat/fast_float'),
}
# The two headers the build starts from, which the checkout has to hold.
pdfium_files = {
    'constants/xconstants.cpp': b'// constants\n',
    'core/fxfa/fxfa.cpp': b'// core\n',
    'public/fpdfview.h': b'#ifndef FPDFVIEW_H\n#define FPDFVIEW_H\n#endif\n',
    'fpdfsdk/fpdf_view.cpp': b'// fpdf_view\n',
    'fxjs/js_definition.h': b'// fxjs\n',
    'third_party/agg23/agg_rasterizer.h': b'// agg\n',
}


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'wb') as handle:
        handle.write(data)


def repo_of(kind):
    """One project's files, as they sit in that project's own repository."""
    return {name[len(kind) + 1:]: data
            for name, data in files.items() if name.startswith(kind + '/')}


def archive_of(kind):
    """The same files as an archive of the include folder names them."""
    cut = len(kind) + len('/include/')
    return {name[cut:]: data
            for name, data in files.items() if name.startswith(kind + '/include/')}


def commit(path, contents):
    """A repository holding exactly those files, returning its revision and tree."""
    os.makedirs(path, exist_ok=True)
    for name, data in contents.items():
        write(os.path.join(path, name), data)
    git = ['git', '-C', path, '-c', 'user.email=fetch@tests.invalid', '-c', 'user.name=fetch']
    subprocess.run(git + ['init', '--quiet', '--initial-branch=main'], check=True)
    subprocess.run(git + ['add', '-A'], check=True)
    subprocess.run(git + ['commit', '--quiet', '-m', 'fixture'], check=True)

    def read(*args):
        return subprocess.run(git + list(args), check=True,
                              capture_output=True).stdout.decode().strip()
    return read('rev-parse', 'HEAD'), read('rev-parse', 'HEAD^{tree}')


def tarball(path, members, link=None, extra=None, escape=None):
    """An archive of one include folder, with the one thing this scene changes."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with tarfile.open(path, 'w:gz') as package:
        for name, data in members.items():
            if link and name == link:
                continue
            head = tarfile.TarInfo(name)
            head.size = len(data)
            package.addfile(head, io.BytesIO(data))
        if link:
            head = tarfile.TarInfo(link)
            head.type = tarfile.SYMTYPE
            head.linkname = 'fast_float/float_common.h'
            package.addfile(head)
        if extra:
            head = tarfile.TarInfo(extra)
            body = b'// something the record never heard of\n'
            head.size = len(body)
            package.addfile(head, io.BytesIO(body))
        if escape:
            head = tarfile.TarInfo(escape)
            body = b'// a path outside the folder it was fetched for\n'
            head.size = len(body)
            package.addfile(head, io.BytesIO(body))


# The repositories first: the URLs the script builds carry the revisions these
# hold, so the pins and the fixtures have to be measured from the same objects.
pins = {}
pins['pdfium'] = commit(os.path.join(work, 'pdfium-host'), pdfium_files)
pins['short'] = commit(os.path.join(work, 'pdfium-host-short'),
                       {k: v for k, v in pdfium_files.items() if k != 'public/fpdfview.h'})
for kind, (mirror, own) in sources.items():
    pins[kind] = commit(os.path.join(work, 'projects', own), repo_of(kind))

# The download tree, per scene: the good files, then one stated difference each.
for scene in ('good', 'header-byte', 'extra', 'missing', 'escaping', 'symlink',
              'no-archive', 'dead'):
    if scene == 'dead':
        # Nothing published at all, so that the fallback repositories cannot
        # stand in for the host that is not there.
        continue
    for name in ('build_config.h', 'buildflag.h'):
        data = files['build/' + name]
        if scene == 'header-byte' and name == 'build_config.h':
            # The same length, so only the hash can say this is not what was
            # measured.
            data = data[:-2] + b'X\n'
        write(os.path.join(work, 'www', scene, 'chromium/src/build', '+', build_rev, name),
              base64.b64encode(data))
    for kind, (mirror, own) in sources.items():
        members = archive_of(kind)
        link = extra = escape = None
        if kind == 'fast_float':
            if scene == 'missing':
                members = {n: d for n, d in members.items()
                           if n != 'fast_float/bigint.h'}
            if scene == 'symlink':
                link = 'fast_float/bigint.h'
        if kind == 'dragonbox':
            if scene == 'extra':
                extra = 'dragonbox/extra.h'
            if scene == 'escaping':
                escape = '../escape.h'
        tarball(os.path.join(work, 'www', scene, mirror, '+archive', pins[kind][0],
                             'include.tar.gz'),
                members, link=link, extra=extra, escape=escape)
    if scene == 'no-archive':
        os.remove(os.path.join(work, 'www', scene, sources['dragonbox'][0],
                               '+archive', pins['dragonbox'][0], 'include.tar.gz'))

with open(os.path.join(work, 'pins'), 'w') as handle:
    handle.write('build_rev=%s\n' % build_rev)
    for key in ('pdfium', 'short', 'dragonbox', 'fast_float'):
        handle.write('%s_rev=%s\n%s_tree=%s\n' % (key, pins[key][0], key, pins[key][1]))

# The record, with a comment above the entries like the real one has: skipping
# comments is part of what the accepted cases below prove it still does.
with open(os.path.join(work, 'record'), 'w') as handle:
    handle.write('# The fixture dependencies, in the shape '
                 'scripts/pdfium-checksums.txt has.\n')
    for name in sorted(files):
        handle.write('%s  %s\n' % (hashlib.sha256(files[name]).hexdigest(), name))
PY

# shellcheck disable=SC1090
source "$work/pins"
record=$work/record

# ------------------------------------------------------- the download host
python3 - "$work" > "$work/port" <<'PY' &
import http.server, os, sys

root = sys.argv[1]

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    hits = 0

    def log_message(self, *args):
        pass

    def do_GET(self):
        parts = [p for p in self.path.split('?')[0].split('/') if p]
        # How many downloads have been asked for, so that a script which says it
        # stopped on its record can be shown to have asked a host for nothing.
        if parts == ['count']:
            body = str(Handler.hits).encode()
            self.send_response(200)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        Handler.hits += 1
        file = os.path.join(root, 'www', *parts)
        if not os.path.isfile(file):
            return self.send_error(404, 'nothing published here')
        with open(file, 'rb') as handle:
            body = handle.read()
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
PY
server=$!
for _ in $(seq 40); do
  if [[ -s "$work/port" ]]; then break; fi
  sleep 0.25
done
if [[ ! -s "$work/port" ]]; then echo "the fixture download host never started"; exit 1; fi
base="http://127.0.0.1:$(cat "$work/port")"

# The sources each case is built from. A case that needs a different one says so
# beside itself, so that why it refused stays readable next to the case.
pdfium_host=$work/pdfium-host
projects=$work/projects

# The pins the accepted cases are built around: every one of them is a real
# object in one of the repositories the fixture committed above.
pins_good=(
    "PDFIUM_REVISION=$pdfium_rev" "PDFIUM_TREE=$pdfium_tree"
    "BUILD_REVISION=$build_rev"
    "DRAGONBOX_REVISION=$dragonbox_rev" "DRAGONBOX_TREE=$dragonbox_tree"
    "FAST_FLOAT_REVISION=$fast_float_rev" "FAST_FLOAT_TREE=$fast_float_tree"
)

# new_case <name> [pin=value ...]: a copy of the script in a directory of its
# own, with the pins moved one at a time, so that what is refused is that pin or
# those bytes and not something else. A later one wins, which is how a case
# overrides a single pin of the good set.
case_dir=
new_case() {
  local name=$1
  shift
  case_dir="$work/case-$(printf '%s' "$name" | tr -cs '[:alnum:]' '-')"
  rm -rf "$case_dir"
  mkdir -p "$case_dir/scripts" "$case_dir/third_party"
  cp "$REPO/scripts/fetch-pdfium.sh" "$case_dir/scripts/"
  local pair
  for pair in "${pins_good[@]}" "$@"; do
    sed -e "s|^${pair%%=*}=.*|${pair}|" "$case_dir/scripts/fetch-pdfium.sh" > "$case_dir/scripts/next"
    mv "$case_dir/scripts/next" "$case_dir/scripts/fetch-pdfium.sh"
  done
}

# run_pdfium <scene>: fetch into this case's third_party and keep what was said.
out='' status=''
run_pdfium() {
  local scene=$1
  out="$(MORI_PDFIUM_URLS="$pdfium_host" MORI_CHROMIUM_GIT="$base/$scene" \
        MORI_GITHUB="$projects" MORI_PDFIUM_CHECKSUMS="$record" MORI_FETCH_ATTEMPTS=1 \
        bash "$case_dir/scripts/fetch-pdfium.sh" 2>&1)" && status=0 || status=$?
}

# judge <name> <pass|fail> <needle>: the case ended the way it had to, for the
# reason it had to, and not because a tool gave up.
judge() {
  local name=$1 expect=$2 needle=$3
  if crashed "$out"; then
    bad "$name: stopped on a shell error, not on a refusal" "$(printf '%s\n' "$out" | grep -m1 -E "$CRASHES")"
  elif [[ "$expect" == pass && $status -ne 0 ]]; then
    bad "$name: expected the fetch to be accepted, exit $status" "$(printf '%s\n' "$out" | tail -1)"
  elif [[ "$expect" == fail && $status -eq 0 ]]; then
    bad "$name: expected the fetch to be refused, but it was accepted"
  elif [[ -n "$needle" && "$out" != *"$needle"* ]]; then
    bad "$name: stopped for some other reason" "wanted: $needle"
    printf '     got: %s\n' "$(printf '%s\n' "$out" | tail -1)"
  else
    ok "$name"
  fi
}

# nothing_installed <name>: a refusal may not leave anything a build would use.
nothing_installed() {
  local name=$1 left
  if [[ ! -d "$case_dir/third_party" ]]; then
    ok "$name: it stopped before third_party was even made"
    return
  fi
  left=$(cd "$case_dir/third_party" && find . \( -name 'pdfium-deps*' -o -name '.pdfium-deps*' \))
  if [[ -n "$left" ]]; then
    bad "$name: refused, yet something was left behind" "$(printf '%s' "$left" | tr '\n' ' ')"
  else
    ok "$name: nothing left for a build to compile against"
  fi
}

# quiet_case <name> <needle> [pin=value ...]: a refusal that comes from the
# record or a pin rather than from a download. The host in front of it is ready
# to serve the recorded files, so going on to fetch anyway is visible here as
# requests made, not just as an exit status that happens to be wrong for some
# other reason.
quiet_case() {
  local name=$1 needle=$2
  shift 2
  new_case "$name" "$@"
  local before after
  before="$(curl -fsS "$base/count")"
  run_pdfium good
  after="$(curl -fsS "$base/count")"
  judge "$name" fail "$needle"
  if [[ "$before" == "$after" ]]; then
    ok "$name: it stopped before asking the host for anything"
  else
    bad "$name: went on to fetch" "$((after - before)) requests made"
  fi
  nothing_installed "$name"
}

# broken_record <name> <needle> <file>: a record that cannot be read, or that
# cannot be obeyed, with the good files ready to be served in front of it. The
# host is asked for nothing, because the record is read first.
broken_record() {
  local name=$1 needle=$2 file=$3 keep=$record
  record=$file
  quiet_case "$name" "$needle"
  record=$keep
}

# mismatched_record <name> <needle> <file>: a record that is well formed and
# names something the sources do not hold. That can only be found once the files
# have arrived, so what is asserted here is that they are then not installed.
mismatched_record() {
  local name=$1 needle=$2 file=$3 keep=$record
  record=$file
  new_case "$name"
  run_pdfium good
  judge "$name" fail "$needle"
  nothing_installed "$name"
  record=$keep
}

# ------------------------------------------------------------------- the cases
# Accepted: every file is the one the record measured, so the directory and the
# stamp beside it are written and the build has headers to compile against. The
# record this uses has a comment above its entries, which has to be skipped.
new_case "a verified fetch" "${pins_good[@]}"
run_pdfium good
judge "a fetch whose every file matches the record is accepted" pass "holds the 13 files"
if [[ "$(cd "$case_dir/third_party/pdfium-deps" && find . -type f | sed -e 's|^\./||' | LC_ALL=C sort | tr '\n' ' ')" \
      == "$(grep -E '^[0-9a-f]{64} ' "$record" | cut -d' ' -f3 | LC_ALL=C sort | tr '\n' ' ')" ]]; then
  ok "and the files in place are exactly the thirteen the record names"
else
  bad "the installed file set is not the record's" \
      "$(cd "$case_dir/third_party/pdfium-deps" 2>/dev/null && find . -type f | sed -e 's|^\./||' | tr '\n' ' ')"
fi
if [[ "$(cat "$case_dir/third_party/pdfium-deps.revision" 2>/dev/null)" == "$pdfium_rev" ]]; then
  ok "and the stamp naming the revision it was fetched for is beside the directory, not inside it"
else
  bad "pdfium-deps.revision does not name the revision" "$(cat "$case_dir/third_party/pdfium-deps.revision" 2>/dev/null)"
fi
if (cd "$case_dir/third_party/pdfium-deps" && sha256sum --check --strict --quiet "$record"); then
  ok "and what is on disk hashes to the record, read back from the files themselves"
else
  bad "the installed bytes do not match the record"
fi
if [[ -d "$case_dir/third_party/pdfium-deps/build" && -d "$case_dir/third_party/pdfium-deps/dragonbox/include/dragonbox"
      && -d "$case_dir/third_party/pdfium-deps/fast_float/include/fast_float" ]]; then
  ok "and the folders the build includes from are the ones it expects"
else
  bad "the installed layout is not what pdf/CMakeLists.txt points at" \
      "$(cd "$case_dir/third_party" && find pdfium-deps -type d | tr '\n' ' ')"
fi
good_case=$case_dir

# A second run has to notice the directory is already right and ask a host for
# nothing, so that configuring a build is not a re-download every time.
before="$(curl -fsS "$base/count")"
run_pdfium good
judge "a directory that already matches is kept without a download" pass "already holds the 13 files"
after="$(curl -fsS "$base/count")"
if [[ "$before" == "$after" ]]; then
  ok "and it made no request to the host at all"
else
  bad "the verified directory still fetched" "$((after - before)) requests made"
fi

# A fetch that dies in the middle of a transfer leaves the file it was writing
# beside the stage, in third_party rather than inside pdfium-deps, where nothing
# can see it again. A source tree is not a place to keep partial downloads, so a
# run clears one it finds there -- on the way to a good result and on the way out
# of a refusal.
fragments=
count_fragments() {
  fragments=$(cd "$case_dir/third_party" && find . -maxdepth 1 -name '.pdfium-deps.staging.archive*')
}

seeded_fragment() {
  local name=$1 scene=$2 expect=$3 needle=$4
  new_case "$name" "${pins_good[@]}"
  printf 'half of a tarball, from a run that did not finish' \
      > "$case_dir/third_party/.pdfium-deps.staging.archive.leftbehind"
  run_pdfium "$scene"
  judge "$name" "$expect" "$needle"
  count_fragments
  if [[ -n "$fragments" ]]; then
    bad "$name: the transfer fragment was still there when it ended" "$fragments"
  else
    ok "$name: the folder it works in holds no partial download afterwards"
  fi
}

seeded_fragment "a fragment left for a fetch that works" good pass "holds the 13 files"
seeded_fragment "a fragment left for a fetch that is refused" header-byte fail "not what the record measured"

# The same files, arriving from a project's own repository because the archive
# host does not hold them: the fallback is a vendored download like any other and
# has to be recorded as one.
new_case "a fallback to the project's own repository" "${pins_good[@]}"
run_pdfium no-archive
judge "the project's own repository serves what the record names" pass "holds the 13 files"
if grep -q "$(printf '\t%s\t%s' "$dragonbox_rev" "$dragonbox_tree")" \
    "$case_dir/third_party/pdfium-deps.provenance" 2>/dev/null; then
  ok "and which repository and revision those files came from is written next to them"
else
  bad "pdfium-deps.provenance does not name the repository" \
      "$(cat "$case_dir/third_party/pdfium-deps.provenance" 2>/dev/null)"
fi

# One byte of a header changed, its length kept: only the hash can say this is
# not the file that was measured.
new_case "a header changed in one byte" "${pins_good[@]}"
run_pdfium header-byte
judge "a header whose bytes differ by one is refused" fail "not what the record measured"
nothing_installed "a header whose bytes differ by one"

# An archive with a file in it the record does not name: that file is one a build
# would compile, so nothing is installed.
new_case "an archive holding a file that was never named" "${pins_good[@]}"
run_pdfium extra
judge "an archive holding an unnamed file is refused" fail "files the record does not name"
nothing_installed "an archive holding an unnamed file"

# A named file that the archive does not hold: the build would fail later, on a
# header nothing has said anything about, so the fetch fails now.
new_case "an archive missing a file the record names" "${pins_good[@]}"
run_pdfium missing
judge "an archive missing a named file is refused" fail "missing files the record names"
nothing_installed "an archive missing a named file"

# An archive whose member names a path outside the folder asked for. The
# project's own repository is not reachable either, so the case ends as a
# refusal; what is being looked at is that the member was never unpacked.
projects=$work/no-projects
new_case "an archive naming a path outside its folder" "${pins_good[@]}"
run_pdfium escaping
judge "an archive naming a path outside its folder is not unpacked" fail "not unpacking it"
if [[ -n "$(find "$case_dir" -name 'escape.h')" ]]; then
  bad "the escaped member was written after all" "$(find "$case_dir" -name 'escape.h')"
else
  ok "and nothing was written outside the directory being fetched into"
fi
nothing_installed "an archive naming a path outside its folder"
projects=$work/projects

# A member that is a link rather than a file. Whatever a link points at, its
# bytes were not the ones measured under this name.
new_case "a dependency that is a link and not a file" "${pins_good[@]}"
run_pdfium symlink
judge "a dependency that is a link is refused" fail "not a plain file"
nothing_installed "a dependency that is a link"

# A checkout that verifies as the pinned tree but does not hold one of the two
# headers the build starts from.
pdfium_host=$work/pdfium-host-short
new_case "a checkout missing a file the build starts from" \
    "PDFIUM_REVISION=$short_rev" "PDFIUM_TREE=$short_tree"
run_pdfium good
judge "a checkout missing a file the build starts from is refused" fail "is incomplete"
pdfium_host=$work/pdfium-host

# A host serving the pinned revision as a different tree.
new_case "a host serving the revision as another tree" "PDFIUM_TREE=$dragonbox_tree"
run_pdfium good
judge "a host serving the revision as another tree is not used" fail "not using it"
nothing_installed "a host serving the revision as another tree"

# The fallback repository's tree disagreeing with the pin, with the archive host
# holding nothing: this is the only source left, and it is refused rather than
# used, because what it calls that revision is not the tree that was measured.
new_case "a fallback repository whose tree disagrees" "DRAGONBOX_TREE=$fast_float_tree"
run_pdfium no-archive
judge "a fallback repository whose tree disagrees is refused" fail \
    "no source served external/github.com/jk-jeon/dragonbox"
nothing_installed "a fallback repository whose tree disagrees"

# Nothing served at all.
new_case "a host that serves no dependency" "${pins_good[@]}"
run_pdfium dead
judge "a host serving nothing leaves no dependencies" fail "no source served build_config.h"
nothing_installed "a host serving nothing"

# ------------------------------------------------------------- the record itself
# A record that is not there cannot describe anything, which is a reason to stop
# and not a reason to let the files through unchecked.
broken_record "a checksums file that is not there stops the fetch" \
    "no checksums file to read" "$work/does-not-exist"

: > "$work/record-empty"
broken_record "an empty checksums file stops the fetch" "names no file at all" "$work/record-empty"

printf '# a comment, and nothing else\n' > "$work/record-comments"
broken_record "a checksums file of comments only stops the fetch" \
    "names no file at all" "$work/record-comments"

# One line of the good record moved out of shape at a time, by the same command
# that would put it right, so that the thing refused is the shape of that line
# and not the fetch. Line 1 is the comment, so line 2 is the first entry.
sed -e '2s|^\([0-9a-f]\{6\}\).*|\1|' "$record" > "$work/record-truncated"
broken_record "a truncated hash stops the fetch" \
    "is not a SHA-256, a separator and a path" "$work/record-truncated"

sed -e '2s|^\([0-9a-f]\{64\}\)  |AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA|' \
    "$record" > "$work/record-not-hex"
broken_record "a hash that is not hexadecimal stops the fetch" \
    "is not a SHA-256, a separator and a path" "$work/record-not-hex"

sed -e '2s|  build/build_config.h|  /etc/build_config.h|' "$record" > "$work/record-absolute"
broken_record "a checksums entry with an absolute path stops the fetch" \
    "not a file inside the dependencies" "$work/record-absolute"

sed -e '2s|  build/build_config.h|  ../../build_config.h|' "$record" > "$work/record-climbing"
broken_record "a checksums entry climbing out of the directory stops the fetch" \
    "climbs out of the dependencies" "$work/record-climbing"

sed -e '2s|  build/build_config.h|  build/build config.h|' "$record" > "$work/record-space"
broken_record "a checksums entry naming a path with a space stops the fetch" \
    "a path with a space in it" "$work/record-space"

# A record naming a file no source holds, added to the thirteen that do match:
# twelve of thirteen agreeing is not a reason to believe the fetch.
cp "$record" "$work/record-absent"
printf '%s\n' '0000000000000000000000000000000000000000000000000000000000000000  build/absent.h' \
    >> "$work/record-absent"
mismatched_record "a record naming a file no source holds stops the fetch" \
    "missing files the record names" "$work/record-absent"

# ------------------------------------------------------------------ the pins
broken_record "a record whose own file is a directory stops the fetch" \
    "no checksums file to read" "$work/www"

quiet_case "a revision pin that is not an object id stops the fetch" \
    "is not a git object id" "PDFIUM_REVISION="
quiet_case "a tree pin that is not an object id stops the fetch" \
    "PDFIUM_TREE is not a git object id" "PDFIUM_TREE=deadbeef"
quiet_case "a dependency revision that is not an object id stops the fetch" \
    "DRAGONBOX_REVISION is not a git object id" "DRAGONBOX_REVISION=not-an-object-id"
quiet_case "a dependency tree that is not an object id stops the fetch" \
    "FAST_FLOAT_TREE is not a git object id" "FAST_FLOAT_TREE=xyz"

# ------------------------------------------------- a file changed after the fact
# The directory was verified and stamped, and then one of its files was edited.
# A stamp on its own is not a reason to compile against bytes, so the next run
# has to say so out loud and put the recorded file back.
case_dir=$good_case
printf '// edited after the fetch\n' > "$case_dir/third_party/pdfium-deps/build/buildflag.h"
run_pdfium good
judge "a file changed after it was verified is noticed" pass "is not what the record describes"
if (cd "$case_dir/third_party/pdfium-deps" && sha256sum --check --strict --quiet "$record"); then
  ok "and the file the record measured is what is there afterwards"
else
  bad "the edited file was left in place"
fi

# A stamp from a revision that is no longer the pinned one is the same shape of
# problem: the directory was verified against something else.
printf '%s\n' "$short_rev" > "$case_dir/third_party/pdfium-deps.revision"
run_pdfium good
judge "a stamp naming another revision is not believed" pass "holds the 13 files"
if [[ "$(cat "$case_dir/third_party/pdfium-deps.revision")" == "$pdfium_rev" ]]; then
  ok "and the stamp says what is in place now, not what was fetched before"
else
  bad "pdfium-deps.revision still names the old revision" \
      "$(cat "$case_dir/third_party/pdfium-deps.revision")"
fi

printf '\n%d accepted, %d refused wrongly\n' "$pass" "$fail"
if (( fail > 0 )); then exit 1; fi
