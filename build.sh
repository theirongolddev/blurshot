#!/bin/bash
set -e
cd "$(dirname "$0")"
swiftc -o blurshot blurshot.swift -framework AppKit -O
cp blurshot BlurShot.app/Contents/MacOS/blurshot
codesign --force --sign "Apple Development: Taylor Eernisse (LMLP5386FT)" BlurShot.app
echo "Built, installed, and signed BlurShot.app"
