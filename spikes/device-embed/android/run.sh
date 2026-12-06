#!/bin/bash
# Uma rodada de medição do de-0 Android: cada caminho com N=20, intercalados. Só números (JSON por linha) em results.jsonl.
# Pré: emulator-5554 ligado com gRPC (Android Studio já liga), app de teste instalado e aberto (tapapp/build.sh),
# venv com grpcio grpcio-tools numpy av em $PY.
set -euo pipefail
cd "$(dirname "$0")"
PY="${PY:-python3}"
ROUND="${1:-1}"
free=$(df -m /System/Volumes/Data | awk 'NR==2{print $4}')
[ "$free" -lt 5000 ] && { echo "disco livre ${free} MB < 5 GB: parei" >&2; exit 1; }
for args in "scrcpy" "grpc" "grpc --mmap" "grpc --width 720" "grpc --fmt png" "scrcpy --finger"; do
  echo "== $args  ($(uptime | sed 's/.*load averages*: //'))" >&2
  $PY measure.py $args -n 20 2>/dev/null | tail -1 | sed "s/^{/{\"round\": $ROUND, /" >> results.jsonl
done
