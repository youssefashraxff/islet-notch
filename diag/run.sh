set -x; sw_vers
A=Vendor/MediaRemoteAdapter; mkdir -p D.app/Contents/MacOS
clang -fobjc-arc -framework AppKit -framework MediaPlayer diag/player.m -o D.app/Contents/MacOS/D
cat > D.app/Contents/Info.plist <<P
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.diag.player</string><key>CFBundleExecutable</key><string>D</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
P
codesign -f -s - D.app
S="/usr/bin/perl $A/mediaremote-adapter.pl $A/MediaRemoteAdapter.framework"
mkdir t; cp $(ls Sources/NotchMusic/*.swift | grep -v 'NotchMusicApp\|NotchWindow\|NotchViews\|PointerCursor') diag/main.swift t/
swiftc -swift-version 5 t/*.swift -o islettest || exit 1
mkdir o; cp t/*.swift o/; rm o/PlaybackProbe.swift; curl -sfL https://raw.githubusercontent.com/youssefashraxff/islet-notch/main/Sources/NotchMusic/NowPlayingService.swift -o o/NowPlayingService.swift
swiftc -swift-version 5 o/*.swift -o oldtest
set +x
for m in playpause toggleonly all; do for t in oldtest islettest; do
 rm -f player.log; open ./D.app --stderr $PWD/player.log --args $m; sleep 1
 [ $t = oldtest ] && { echo "CASE raw $m"; for k in 2 1; do echo "ROW send $k: $($S send $k 2>&1) exit=$?"; sleep 1; done; pkill -x D; sleep 1; rm -f player.log; open ./D.app --stderr $PWD/player.log --args $m; sleep 1; }
 echo "CASE $t $m"; NOTCHMUSIC_ADAPTER_DIR=$PWD/$A ./$t | sed 's/^/ROW /' & sleep 22; pkill -x $t
 sed 's/^/ROW /' player.log; pkill -x D; pkill -f mediaremote-adapter.pl; sleep 1; done; done
