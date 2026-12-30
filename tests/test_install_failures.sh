#!/usr/bin/env bash
# Test that install.sh and 'eic-shell --upgrade' report failure when the image
# cannot be downloaded or deployed, e.g. because the disk is full (eic/eic-shell#43),
# and that a failure never leaves a truncated image or launcher behind.
#
# apptainer, singularity, docker, wget and curl are replaced by mocks, so no
# network access or container runtime is needed. The scenarios with a full
# install prefix mount a small tmpfs in a user namespace ('unshare -rm'); they
# are skipped when unprivileged user namespaces are not available.
#
# Usage: tests/test_install_failures.sh [path/to/install.sh]

set -u

INSTALL_SH=$(realpath "${1:-$(dirname "$0")/../install.sh}")
INSTALL_PY=$(dirname "$INSTALL_SH")/install.py
WORK=$(mktemp -d -t eic-shell-test-XXXXXXXXXX)
trap 'rm -rf "$WORK"' EXIT
MOCK=$WORK/mock
SIF_NAME=local/lib/eic_xl-nightly.sif

echo "=================================================="
echo "Testing install failure handling: $INSTALL_SH"
echo "=================================================="

PASSED=0
FAILED=0
SKIPPED=0

## mocks
mkdir -p "$MOCK"
## MOCK_PULL: ok (default), enospc (fail, no file), partial (fail, partial file),
##            truncated (exit 0, but the file is shorter than its SIF descriptors say)
cat > "$MOCK/apptainer" << 'EOF'
#!/bin/bash
case "$1" in
  --version) echo "apptainer version 1.4.0" ;;
  pull)
    dest="$3"
    case "${MOCK_PULL:-ok}" in
      enospc)
        echo "FATAL:   While making image from oci registry: write /tmp/rootfs: no space left on device" >&2
        exit 255 ;;
      partial)
        head -c 100000 /dev/zero > "$dest"
        echo "FATAL:   While performing build: no space left on device" >&2
        exit 255 ;;
      truncated)
        head -c 100000 /dev/zero > "$dest" ;;
      *)
        head -c "${MOCK_SIZE:-2000000}" /dev/zero > "$dest" ;;
    esac ;;
  sif)
    [ "$2" = list ] || exit 1
    [ "$3" = --help ] && exit 0
    [ -f "$3" ] || { echo "FATAL: $3: no such file" >&2; exit 1; }
    end=$(wc -c < "$3")
    [ "${MOCK_PULL:-ok}" = truncated ] && end=2000000
    echo "ID   |GROUP   |LINK    |SIF POSITION (start-end)  |TYPE"
    echo "3    |1       |NONE    |36864-$end   |FS (Squashfs/*System/amd64)" ;;
  *) echo "mock apptainer $*" ;;
esac
EOF
ln -s apptainer "$MOCK/singularity"
## MOCK_DOCKER_PULL: ok (default) or enospc
cat > "$MOCK/docker" << 'EOF'
#!/bin/bash
case "$1" in
  pull)
    if [ "${MOCK_DOCKER_PULL:-ok}" = enospc ]; then
      echo "failed to register layer: write /var/lib/docker/...: no space left on device" >&2
      exit 1
    fi ;;
  image) exit 1 ;;
esac
EOF
printf '#!/bin/bash\ncp "%s" .\n' "$INSTALL_PY" > "$MOCK/wget"
printf '#!/bin/bash\ncat "%s"\n' "$INSTALL_SH" > "$MOCK/curl"
chmod +x "$MOCK"/*

## environment for all scenarios: mocks first, no network for install.py
export PATH="$MOCK:$PATH"
export https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9
export TMPDIR=$WORK/tmp
mkdir -p "$TMPDIR"
unset SINGULARITY

## result <desc> <ok> [details]
result() {
  printf "Test %2d: %-62s " "$((PASSED + FAILED + 1))" "$1"
  if [ "$2" = 0 ]; then
    echo "[PASS]"
    PASSED=$((PASSED + 1))
  else
    echo "[FAIL] $3"
    FAILED=$((FAILED + 1))
  fi
}

skip() {
  printf "Test --: %-62s [SKIP] %s\n" "$1" "$2"
  SKIPPED=$((SKIPPED + 1))
}

## checksum of a file, or 'none'
sum() { [ -e "$1" ] && cksum < "$1" || echo none; }

## run_in <prefix> <command...>: run in <prefix>, output to $LOG, exit code in $RC
run_in() {
  local prefix=$1; shift
  LOG=$WORK/log.$((PASSED + FAILED + 1))
  RC=0
  (cd "$prefix" && "$@") > "$LOG" 2>&1 || RC=$?
}

## expect_failure <desc> <prefix> <sif_before> <launcher_before> <command...>
## The command must fail, and leave image and launcher as they were before.
expect_failure() {
  local desc=$1 prefix=$2 sif_before=$3 launcher_before=$4; shift 4
  run_in "$prefix" "$@"
  local why=""
  [ "$RC" -ne 0 ] || why="exit code 0;"
  grep -q "upgrade successful\|setup successful" "$LOG" && why="$why reported success;"
  [ "$(sum "$prefix/$SIF_NAME")" = "$sif_before" ] || why="$why image changed;"
  [ "$(sum "$prefix/eic-shell")" = "$launcher_before" ] || why="$why eic-shell changed;"
  local f
  for f in "$prefix"/eic-shell.tmp.* "$prefix"/local/lib/*.tmp.*; do
    [ -e "$f" ] && why="$why temporary file left: $f;"
  done
  [ -z "$why" ]
  result "$desc" $? "($why see below)"
  [ -z "$why" ] || sed 's/^/       /' "$LOG"
}

## a good install in a new prefix <prefix>
good_install() {
  mkdir -p "$1"
  run_in "$1" bash "$INSTALL_SH" -n
  [ "$RC" -eq 0 ] && [ -s "$1/$SIF_NAME" ] && bash -n "$1/eic-shell"
}

# 1. control: a successful install works and produces a valid launcher
good_install "$WORK/ok"
result "Successful install exits 0 with image and launcher" $? "(exit $RC)"

# 2. control: a successful upgrade exits 0
run_in "$WORK/ok" ./eic-shell --upgrade
[ "$RC" -eq 0 ] && grep -q "upgrade successful" "$LOG"
result "Successful eic-shell --upgrade exits 0" $? "(exit $RC)"

# 3. new install, pull fails on a full disk
mkdir -p "$WORK/new"
expect_failure "New install, pull fails (no space left)" "$WORK/new" none none \
  env MOCK_PULL=enospc bash "$INSTALL_SH" -n

# 4. new install, pull fails and leaves a partial image
mkdir -p "$WORK/partial"
expect_failure "New install, pull fails leaving a partial image" "$WORK/partial" none none \
  env MOCK_PULL=partial bash "$INSTALL_SH" -n

# 5. new install, pull reports success but the image is truncated
mkdir -p "$WORK/truncated"
expect_failure "New install, pull succeeds with a truncated image" "$WORK/truncated" none none \
  env MOCK_PULL=truncated bash "$INSTALL_SH" -n

# 6. reinstall over an existing install, pull fails: keep the old image
good_install "$WORK/re"
expect_failure "Reinstall, pull fails: exits non-zero, old install kept" "$WORK/re" \
  "$(sum "$WORK/re/$SIF_NAME")" "$(sum "$WORK/re/eic-shell")" \
  env MOCK_PULL=enospc bash "$INSTALL_SH" -n

# 7. eic-shell --upgrade, pull fails
good_install "$WORK/up"
expect_failure "eic-shell --upgrade, pull fails: exits non-zero" "$WORK/up" \
  "$(sum "$WORK/up/$SIF_NAME")" "$(sum "$WORK/up/eic-shell")" \
  env MOCK_PULL=enospc ./eic-shell --upgrade

# 8. eic-shell --upgrade, installer exits with an error (no image left at all)
good_install "$WORK/up2"
rm "$WORK/up2/$SIF_NAME"
expect_failure "eic-shell --upgrade, installer errors: exits non-zero" "$WORK/up2" \
  none "$(sum "$WORK/up2/eic-shell")" \
  env MOCK_PULL=enospc ./eic-shell --upgrade

# 9. an image that is linked in place (here from .gitlab-ci) but truncated is refused
mkdir -p "$WORK/damaged/.gitlab-ci"
head -c 100000 /dev/zero > "$WORK/damaged/.gitlab-ci/eic_xl-nightly.sif"
expect_failure "Install of a truncated linked image is refused" "$WORK/damaged" \
  "$(sum "$WORK/damaged/.gitlab-ci/eic_xl-nightly.sif")" none \
  env MOCK_PULL=truncated bash "$INSTALL_SH" -n

# 10. docker install, pull fails
mkdir -p "$WORK/docker"
expect_failure "Docker install, docker pull fails" "$WORK/docker" none none \
  env MOCK_DOCKER_PULL=enospc bash "$INSTALL_SH" -d

## full install prefix: a 1 MiB tmpfs in a user namespace
if unshare -rm true 2> /dev/null; then
  ## full_prefix <name> <setup> <command...>: mount a tmpfs at $WORK/<name>,
  ## run <setup> in it, then <command> in it, all in the same namespace,
  ## and print RC= and the sums of image and launcher before and after
  full_prefix() {
    local dir=$WORK/$1 setup=$2; shift 2
    mkdir -p "$dir"
    unshare -rm bash -c '
      dir=$1 setup=$2; shift 2
      mount -t tmpfs -o size=1m tmpfs "$dir" || exit 99
      cd "$dir" && eval "$setup"
      s0=$( [ -e local/lib/eic_xl-nightly.sif ] && cksum < local/lib/eic_xl-nightly.sif || echo none)
      l0=$( [ -e eic-shell ] && cksum < eic-shell || echo none)
      rc=0; "$@" > "$dir.log" 2>&1 || rc=$?
      s1=$( [ -e local/lib/eic_xl-nightly.sif ] && cksum < local/lib/eic_xl-nightly.sif || echo none)
      l1=$( [ -e eic-shell ] && cksum < eic-shell || echo none)
      tmp=$(for f in eic-shell.tmp.* local/lib/*.tmp.*; do [ -e "$f" ] && echo "$f"; done)
      echo "RC=$rc"
      [ "$s0" = "$s1" ] || echo "image changed: $s0 -> $s1"
      [ "$l0" = "$l1" ] || echo "eic-shell changed: $l0 -> $l1"
      [ -z "$tmp" ] || echo "temporary file left: $tmp"
      grep -q "setup successful" "$dir.log" && echo "reported success"
      true
    ' bash "$dir" "$setup" "$@"
  }
  ## check_full <desc> <output of full_prefix> <log>: failed, and nothing changed
  check_full() {
    local desc=$1 out=$2 log=$3 ok=1
    ## exactly one line, a non-zero RC= record (empty output means the scenario did not run)
    echo "$out" | head -1 | grep -qx 'RC=[1-9][0-9]*' && [ "$(echo "$out" | wc -l)" -eq 1 ] && ok=0
    result "$desc" $ok "($(echo "$out" | tr '\n' ';') see below)"
    [ $ok -eq 0 ] || sed 's/^/       /' "$log"
  }

  # 11. new install, the image does not fit in the prefix
  out=$(full_prefix full1 "true" bash "$INSTALL_SH" -n)
  check_full "Full prefix, new install: no partial image or launcher" "$out" "$WORK/full1.log"

  # 12. existing install, the new image does not fit in the prefix (even without the old one)
  out=$(full_prefix full2 "MOCK_SIZE=300000 bash $INSTALL_SH -n > /dev/null 2>&1" \
    env MOCK_SIZE=1500000 bash "$INSTALL_SH" -n)
  check_full "Full prefix, reinstall: old image and launcher kept" "$out" "$WORK/full2.log"

  # 13. image is linked in place (from .gitlab-ci, as already installed), but
  #     the prefix is full, so the launcher cannot be written
  out=$(full_prefix full3 "mkdir -p .gitlab-ci
      head -c 300000 /dev/zero > .gitlab-ci/eic_xl-nightly.sif
      bash $INSTALL_SH -n > /dev/null 2>&1
      head -c 2000000 /dev/zero > filler 2> /dev/null" \
    bash "$INSTALL_SH" -n)
  check_full "Full prefix, launcher write fails: old launcher kept" "$out" "$WORK/full3.log"
else
  skip "Full prefix scenarios" "(unprivileged user namespaces not available)"
fi

echo "=================================================="
echo "Summary: $PASSED passed, $FAILED failed, $SKIPPED skipped"
echo "=================================================="

[ "$FAILED" -eq 0 ]
