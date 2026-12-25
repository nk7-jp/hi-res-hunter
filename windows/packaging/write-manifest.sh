#!/bin/bash
# アプリが更新の確認に使う「ファイル名.json」を、ファイルのとなりに作る。使い方: write-manifest.sh <版> <ファイル>
set -euo pipefail
sha=$(sha256sum "$2" | cut -d' ' -f1)
printf '{"version":"%s","sha256":"%s"}\n' "$1" "$sha" > "$2.json"
