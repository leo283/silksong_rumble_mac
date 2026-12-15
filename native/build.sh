#!/bin/sh
set -e
cd "$(dirname "$0")"
mkdir -p build

swiftc -O -emit-library -module-name SilkRumble \
  -target arm64-apple-macos12 \
  -framework GameController -framework CoreHaptics -framework IOKit \
  SilkRumble.swift -o build/libSilkRumble.dylib

codesign --force -s - build/libSilkRumble.dylib
echo "Built native/build/libSilkRumble.dylib"
lipo -info build/libSilkRumble.dylib
