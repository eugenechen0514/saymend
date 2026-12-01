#!/bin/zsh
# 組出 build/Saymend.app：SwiftPM 產物 + Info.plist + 資源 bundle + 簽章，再安裝到 /Applications；
# 安裝成功就刪掉 build/ 那份，沒安裝才留著。
# 簽章優先用穩定的 Apple Development 憑證（TCC 授權可跨重建保留）；
# 找不到憑證才退回 ad-hoc（每次重簽，輔助使用授權會失效需重勾）。
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/Saymend.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"

cp .build/release/SaymendApp "$APP/Contents/MacOS/Saymend"
# `saymend` CLI（本機控制介面的 client，docs/control-interface.md）放 Helpers 而非 MacOS：
# 檔案系統不分大小寫，Contents/MacOS/saymend 會跟主程式 Saymend 撞名。
cp .build/release/SaymendCLI "$APP/Contents/Helpers/saymend"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# App icon：從 1024px 原圖用 sips 縮出各尺寸，再用 iconutil 組成 AppIcon.icns
# （Info.plist 的 CFBundleIconFile 指向它）。iconset 放暫存目錄，不留在 build/。
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for SIZE in 16 32 128 256 512; do
  sips -z $SIZE $SIZE Resources/AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
  sips -z $((SIZE * 2)) $((SIZE * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"
# 遠端橋接的 client（docs/remote.md）：app 用 ssh 把它裝到遠端的 ~/.saymend-remote/
mkdir -p "$APP/Contents/Resources/remote"
cp Resources/remote/saymend_remote.py "$APP/Contents/Resources/remote/saymend_remote.py"
# SwiftyOpenCC 等資源 bundle（Bundle.module 會在 Contents/Resources 找）
cp -R .build/release/*.bundle "$APP/Contents/Resources/" 2>/dev/null || true

IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/{print $2; exit}')
# 巢狀的執行檔要先簽，外層 bundle 的簽章才涵蓋得到它（不用 --deep）
codesign --force --sign "${IDENTITY:--}" "$APP/Contents/Helpers/saymend"
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "簽章身分：${IDENTITY:-ad-hoc}"

# 安裝到 /Applications：實測 Bartender 7（7.3.0，macOS 27）不會顯示從 repo 內 build/
# 啟動的 app 的選單列圖示，從 /Applications 啟動才正常。
# 只取代 bundle id 相同的既有 bundle；同名但不是我們的就不動。
# 先 ditto 到同目錄的暫存名稱再換上，縮短 bundle 不存在的空窗。
# SAYMEND_SKIP_INSTALL=1 可略過；SAYMEND_INSTALL_DIR 可改安裝目錄（預設 /Applications）。
INSTALLED=""
if [[ -z "${SAYMEND_SKIP_INSTALL:-}" ]]; then
  INSTALL_DIR="${SAYMEND_INSTALL_DIR:-/Applications}"
  DEST="$INSTALL_DIR/Saymend.app"
  # 用 plutil 而非 PlistBuddy：PlistBuddy 讀不到檔案時會把錯誤印到 stdout，被當成 bundle id
  BUNDLE_ID=$(plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist")
  EXISTING_ID=""
  if [[ -e "$DEST" ]]; then
    EXISTING_ID=$(plutil -extract CFBundleIdentifier raw -o - "$DEST/Contents/Info.plist" 2>/dev/null || true)
  fi
  if [[ ! -w "$INSTALL_DIR" ]]; then
    echo "略過安裝：$INSTALL_DIR 不可寫入"
  elif [[ -e "$DEST" && "$EXISTING_ID" != "$BUNDLE_ID" ]]; then
    echo "略過安裝：$DEST 已存在且 bundle id 不是 $BUNDLE_ID（${EXISTING_ID:-讀不到}）"
  else
    STAGING="$INSTALL_DIR/.Saymend.app.installing"
    rm -rf "$STAGING"
    ditto "$APP" "$STAGING"
    rm -rf "$DEST"
    mv "$STAGING" "$DEST"
    INSTALLED="$DEST"
    echo "已安裝 → $DEST"
    # 安裝後 build/ 那份只是中間產物，留著容易誤開（Bartender 下看不到選單列圖示）
    rm -rf "$APP"
    if pgrep -f "$DEST/Contents/MacOS/Saymend" >/dev/null; then
      echo "注意：Saymend 正在執行，結束後重新開啟才會用到新版"
    fi
  fi
fi

# 在 ~/.local/bin 建 `saymend` symlink，指向這次打包的 CLI：有安裝就指向安裝後的 bundle，
# 否則指向 build/ 裡的 bundle。
# 只取代既有的 symlink；同名的一般檔案不動（那不是我們放的）。SAYMEND_SKIP_CLI_LINK=1 可略過。
if [[ -z "${SAYMEND_SKIP_CLI_LINK:-}" ]]; then
  BIN_DIR="$HOME/.local/bin"
  LINK="$BIN_DIR/saymend"
  if [[ -n "$INSTALLED" ]]; then
    CLI_TARGET="$INSTALLED/Contents/Helpers/saymend"
  else
    CLI_TARGET="$PWD/$APP/Contents/Helpers/saymend"
  fi
  mkdir -p "$BIN_DIR"
  if [[ -e "$LINK" && ! -L "$LINK" ]]; then
    echo "略過 symlink：$LINK 已存在且不是 symlink"
  else
    ln -sfn "$CLI_TARGET" "$LINK"
    echo "CLI → $LINK -> $CLI_TARGET"
  fi
fi
echo "完成 → ${INSTALLED:-$APP}"
