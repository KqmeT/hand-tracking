#!/bin/bash
# dist/HandLink.app から、ダブルクリックで開くインストーラー（.pkg）を作る。
# 使い方: bash pc/installer/mac/build_pkg.sh <バージョン> <出力ファイル名>
set -euo pipefail
VERSION="$1"
OUT="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"

mkdir -p "$WORK/root/Applications"
cp -R dist/HandLink.app "$WORK/root/Applications/"
# 既存の HandLink.app が別の場所にあっても、必ず /Applications に入れる
pkgbuild --analyze --root "$WORK/root" "$WORK/component.plist"
plutil -replace 0.BundleIsRelocatable -bool NO "$WORK/component.plist"
pkgbuild --root "$WORK/root" --component-plist "$WORK/component.plist" \
  --identifier local.hand.link --version "$VERSION" --install-location / "$WORK/HandLink-component.pkg"

mkdir -p "$WORK/resources/ja.lproj"
cp "$HERE/welcome.html" "$HERE/conclusion.html" "$WORK/resources/ja.lproj/"
cat > "$WORK/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>HandLink $VERSION</title>
  <welcome file="welcome.html" mime-type="text/html"/>
  <conclusion file="conclusion.html" mime-type="text/html"/>
  <options customize="never" require-scripts="false" hostArchitectures="x86_64,arm64"/>
  <domains enable_localSystem="true"/>
  <choices-outline><line choice="default"/></choices-outline>
  <choice id="default" title="HandLink"><pkg-ref id="local.hand.link"/></choice>
  <pkg-ref id="local.hand.link" version="$VERSION">HandLink-component.pkg</pkg-ref>
</installer-gui-script>
XML
productbuild --distribution "$WORK/distribution.xml" --resources "$WORK/resources" \
  --package-path "$WORK" "$OUT"
echo "作成: $OUT"
