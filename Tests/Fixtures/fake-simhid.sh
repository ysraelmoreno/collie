#!/bin/sh
# Fake collie-simhid for SimHIDSessionTests: `--udid <mode> --width W --height H`; the mode picks the behavior (no env:
# the suites run in parallel).
#   missing   prints the missing list and exits 3 (SimHID.exitMissing)
#   readyexit prints ready and exits 0
#   silent    never answers
#   ok        prints ready, then {"ok":true} per stdin line
#   timeout   prints ready, answers the first line {"error":"send-timeout"} and exits 4 (SimHID.exitWedged)
case "$2" in
  missing) echo '{"missing":["SimDeviceLegacyHIDClient"],"xcode":"test"}'; exit 3 ;;
  readyexit) echo '{"ready":true,"xcode":"test"}'; exit 0 ;;
  silent) exec sleep 600 ;;
  ok) echo '{"ready":true,"xcode":"test"}'; while read -r l; do echo '{"ok":true}'; done ;;
  timeout) echo '{"ready":true,"xcode":"test"}'; read -r l; echo '{"error":"send-timeout"}'; exit 4 ;;
esac
exit 2
