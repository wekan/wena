#!/usr/bin/env sh
set -eu
root_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_dir="${TMPDIR:-/tmp}/wena-sqlite-workspace-test-$$"
mkdir -p "$test_dir"
trap 'rm -rf "$test_dir"' EXIT HUP INT TERM
python3 "$root_dir/scripts/embed_test_files.py" "$test_dir/wena_test_files.h" "$root_dir/server/migrations/001_initial.sql"
run_workspace_test() {
  profile=$1
  shift
  # Accept the same SQLite flags as the desktop build. Apple's system SQLite
  # does not support the auto-extension API used to inject a test failure.
  cc "$@" -std=c89 -pedantic-errors -Wall -Wextra -Werror ${WENA_SQLITE_CFLAGS:-} -I"$test_dir" "$root_dir/tests/support/test_files.c" \
    "$root_dir/tests/sqlite_workspace_test.c" \
    "$root_dir/server/sqlite_workspace.c" "$root_dir/server/sqlite_storage.c" \
    "$root_dir/models/model.c" \
    "$root_dir/server/sha256.c" ${WENA_SQLITE_LIBS:--lsqlite3} -o "$test_dir/test"
  mkdir "$test_dir/$profile"
  "$test_dir/test" "$root_dir/server/migrations/001_initial.sql" "$test_dir/$profile"
}
run_workspace_test posix
# Exercise Haiku's reservation and rename path without requiring a BFS volume.
# Haiku's compiler defines __HAIKU__ but does not define __unix__ in C89 mode.
run_workspace_test haiku -D__HAIKU__ -U__unix__
