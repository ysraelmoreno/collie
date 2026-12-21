#!/bin/sh
# statics.sh <repoPath>: static measures of a delivered tree as JSON (see statics.py). Run after the agents stop.
exec python3 -I "$(cd "$(dirname "$0")" && pwd)/statics.py" "$@"
