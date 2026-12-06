#!/bin/sh
# Builds the de-0 iOS probe (macOS, ObjC, no Xcode project).
cd "$(dirname "$0")" && clang -fobjc-arc -O2 -framework Foundation -framework AppKit -framework IOSurface -framework ImageIO -framework CoreGraphics probe.m -o probe
