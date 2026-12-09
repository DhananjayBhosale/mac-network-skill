#!/usr/bin/env bash
# Run every test file. Usage: tests/run.sh [test_name ...]
# Set TEST_BASH to run the scripts with another bash (for example /bin/bash on macOS).
cd "$(dirname "$0")" || exit 1
files=("$@"); [ ${#files[@]} -gt 0 ] || files=(test_*.sh)
failed=0
for f in "${files[@]}"; do
  echo "== $f"
  bash "$f" || failed=$((failed + 1))
  echo
done
if [ "$failed" = 0 ]; then echo "all test files passed"; else echo "$failed test file(s) failed"; exit 1; fi
