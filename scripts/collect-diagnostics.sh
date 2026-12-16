#!/bin/sh
# Collects ZeroCut diagnostics into a zip on the Desktop (works even if the app won't open).
# Includes: Mac and app versions, ffmpeg versions, ZeroCut settings and logs, macOS crash
# reports for ZeroCut and the last 2 days of ZeroCut's system log. No videos are included.
STAMP=$(date +%Y-%m-%d-%H%M%S)
DIR="$(mktemp -d)/ZeroCut-diagnostics-$STAMP"
mkdir -p "$DIR/crash-reports"
{
  echo "Collected $STAMP"
  sw_vers
  echo "Mac: $(sysctl -n hw.model), $(($(sysctl -n hw.memsize) / 1073741824)) GB, $(uname -m)"
  for APP in /Applications/ZeroCut.app "$HOME/Applications/ZeroCut.app"; do
    [ -d "$APP" ] || continue
    echo "App: $APP version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null) build $(/usr/libexec/PlistBuddy -c 'Print :ZeroCutCommit' "$APP/Contents/Info.plist" 2>/dev/null)"
    codesign -dv "$APP" 2>&1 | grep -E "Signature|Identifier"
    echo "Quarantine: $(xattr -p com.apple.quarantine "$APP" 2>/dev/null || echo none)"
  done
  for T in ffmpeg ffprobe; do echo "$T: $(command -v $T || echo 'not on PATH') $($T -hide_banner -version 2>/dev/null | head -1)"; done
  for P in /opt/homebrew/bin/ffmpeg /usr/local/bin/ffmpeg; do [ -x "$P" ] && echo "$P: $($P -hide_banner -version | head -1)"; done
} > "$DIR/about.txt" 2>&1
defaults read io.github.sahilsk.zerocut > "$DIR/settings.txt" 2>&1
cp "$HOME"/Library/Logs/ZeroCut/*.log "$DIR/" 2>/dev/null
cp "$HOME"/Library/Logs/DiagnosticReports/ZeroCut* "$HOME"/Library/Logs/DiagnosticReports/Retired/ZeroCut* "$DIR/crash-reports/" 2>/dev/null
log show --last 2d --style compact --predicate 'process == "ZeroCut"' > "$DIR/system-log.txt" 2>&1
log show --last 2d --style compact --predicate 'eventMessage CONTAINS[c] "ZeroCut"' > "$DIR/system-mentions.txt" 2>&1
ZIP="$HOME/Desktop/ZeroCut-diagnostics-$STAMP.zip"
ditto -c -k --norsrc --keepParent "$DIR" "$ZIP" && echo "Saved $ZIP" && open -R "$ZIP"
