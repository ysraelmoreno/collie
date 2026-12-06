#!/usr/bin/env bash
# Regenerates the Android emulator gRPC client (de-3): Sources/CollieEmulatorGrpc/Proto/emulator_controller.{pb,grpc}.swift
# from the committed emulator_controller.proto. Run by hand after updating the proto; the build and the CI never run protoc.
#   scripts/gen-emulator-grpc.sh [--from-sdk]   --from-sdk: first copy the proto from $ANDROID_HOME (default ~/Library/Android/sdk)/emulator/lib
# Client only: the tests fake the three methods they need by hand (EmulatorGrpcTests). Needs protoc (brew install protobuf). The two plugins are built from the pinned packages (Package.resolved), so the
# generated code matches the runtime versions.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR=Sources/CollieEmulatorGrpc/Proto
if [ "${1:-}" = --from-sdk ]; then
  cp "${ANDROID_HOME:-$HOME/Library/Android/sdk}/emulator/lib/emulator_controller.proto" "$DIR/"
fi
command -v protoc >/dev/null || { echo "falta o protoc (brew install protobuf)" >&2; exit 1; }
swift build -c release --product protoc-gen-swift
swift build -c release --product protoc-gen-grpc-swift-2
BIN="$(swift build -c release --show-bin-path)"
# google/protobuf/empty.proto (the only import) comes with protoc and is already in SwiftProtobuf (Google_Protobuf_Empty).
protoc -I "$DIR" \
  --plugin=protoc-gen-swift="$BIN/protoc-gen-swift" --swift_out="$DIR" --swift_opt=Visibility=Public \
  --plugin=protoc-gen-grpc-swift="$BIN/protoc-gen-grpc-swift-2" --grpc-swift_out="$DIR" \
  --grpc-swift_opt=Visibility=Public,Server=false,Client=true \
  "$DIR/emulator_controller.proto"
echo "gerado: $DIR/emulator_controller.pb.swift $DIR/emulator_controller.grpc.swift"
