set -x; sw_vers
A=Vendor/MediaRemoteAdapter; mkdir -p D.app/Contents/MacOS
clang -fobjc-arc -framework AppKit -framework MediaPlayer diag/player.m -o D.app/Contents/MacOS/D
cat > D.app/Contents/Info.plist <<P
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.diag.player</string><key>CFBundleExecutable</key><string>D</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
P
codesign -f -s - D.app
clang -arch arm64e -arch arm64 -arch x86_64 -dynamiclib -fobjc-arc -framework Foundation -framework AppKit diag/spy.m -o spy.dylib; codesign -f -s - spy.dylib
S="/usr/bin/perl $A/mediaremote-adapter.pl $A/MediaRemoteAdapter.framework"
$S stream --no-diff --micros --debounce=60 --no-artwork 2>stream.err | perl -MTime::HiRes=time -ne 'BEGIN{$|=1} /"playing":(\w+)/; my $p=$1; /"playbackRate":([\d.]+)/; printf "%.1f STREAM playing=%s rate=%s len=%d\n",time,$p//"-",$1//"-",length' > stream.log &
/usr/bin/perl -MDynaLoader -e '$h=DynaLoader::dl_load_file("spy.dylib",0) or die DynaLoader::dl_error();$s=DynaLoader::dl_find_symbol($h,"spy");DynaLoader::dl_install_xsub("main::spy",$s);main::spy()' 2>spy.log &
sleep 2; open ./D.app --stderr $PWD/player.log
for i in $(seq 13); do sleep 2; T=$(perl -MTime::HiRes=time -e 'printf "%.1f",time'); echo "$T GET $($S get --micros --no-artwork 2>&1 | grep -o '"playing":[a-z]*\|"playbackRate":[0-9.]*\|null' | tr '\n' ' ') || BUNDLE $($S get --bundle-id=com.diag.player --micros --no-artwork 2>&1 | grep -o '"playing":[a-z]*\|\[\]' | head -1)"; done > get.log
set +x; grep 'IsPlayingDid\|PlaybackStateDid' spy.log | cut -c1-150 > x; mv x spy.log
for f in player stream stream.err spy get; do echo "=== $f"; cat $f.log $f 2>/dev/null; done; time $S get --micros --no-artwork >/dev/null
pkill -x D; sleep 1
mkdir t; cp $(ls Sources/NotchMusic/*.swift | grep -v 'NotchMusicApp\|NotchWindow\|NotchViews\|PointerCursor') diag/main.swift t/
swiftc -swift-version 5 t/*.swift -o islettest || exit 1
# "old": main's service; "stuck": adapter whose stream never changes `playing`
mkdir -p stuck; cp -R $A/MediaRemoteAdapter.framework stuck/; cp $A/mediaremote-adapter.pl stuck/real.pl
cat > stuck/mediaremote-adapter.pl <<'P'
use FindBin; my @a=("/usr/bin/perl","$FindBin::Bin/real.pl",@ARGV);
exec @a unless $ARGV[1] eq "stream";
$|=1; open(my $h,"-|",@a); while(<$h>){ s/"playing":false/"playing":true/; print } 
P
mkdir o; cp t/*.swift o/; rm o/PlaybackProbe.swift; curl -sfL https://raw.githubusercontent.com/youssefashraxff/islet-notch/main/Sources/NotchMusic/NowPlayingService.swift -o o/NowPlayingService.swift
swiftc -swift-version 5 o/*.swift -o oldtest
one(){ rm -f player.log r.log; open ./D.app --stderr $PWD/player.log; NOTCHMUSIC_ADAPTER_DIR=$2 ./$1 $3 > r.log & P=$!
 sleep 14; for k in 1 2 3; do ps -o pid,ppid,etime,command -ax | grep -v grep | grep 'mediaremote-adapter.pl\|real.pl' | cut -c1-150 > ps.$k; sleep 5; done; sleep 4
 N=$(grep -c playing= r.log); echo "CASE $1 $(basename $2): $N state changes"
 if kill -0 $P 2>/dev/null; then echo "STILL RUNNING"; cat r.log ps.2; sample $P 2 -mayDie 2>/dev/null | sed -n '/Call graph/,/Total number/p' | cut -c1-170 | head -90; kill -9 $P; fi
 pkill -x D; pkill -f mediaremote-adapter.pl; sleep 1; }
for k in 1 2 3 4; do one oldtest $PWD/$A; one islettest $PWD/$A; done; one oldtest $PWD/stuck; one islettest $PWD/stuck announce
