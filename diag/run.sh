set -x; sw_vers
A=Vendor/MediaRemoteAdapter; mkdir -p D.app/Contents/MacOS
clang -fobjc-arc -framework AppKit -framework MediaPlayer diag/player.m -o D.app/Contents/MacOS/D
cat > D.app/Contents/Info.plist <<P
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.diag.player</string><key>CFBundleExecutable</key><string>D</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
P
codesign -f -s - D.app
clang -arch arm64e -arch arm64 -dynamiclib -fobjc-arc -framework Foundation -framework AppKit diag/spy.m -o spy.dylib; codesign -f -s - spy.dylib
S="/usr/bin/perl $A/mediaremote-adapter.pl $A/MediaRemoteAdapter.framework"
$S stream --no-diff --micros --debounce=60 --no-artwork 2>stream.err | perl -MTime::HiRes=time -ne 'BEGIN{$|=1} /"playing":(\w+)/; my $p=$1; /"playbackRate":([\d.]+)/; printf "%.1f STREAM playing=%s rate=%s len=%d\n",time,$p//"-",$1//"-",length' > stream.log &
/usr/bin/perl -MDynaLoader -e '$h=DynaLoader::dl_load_file("spy.dylib",0) or die DynaLoader::dl_error();$s=DynaLoader::dl_find_symbol($h,"spy");DynaLoader::dl_install_xsub("main::spy",$s);main::spy()' 2>spy.log &
sleep 2; open ./D.app --stderr $PWD/player.log
for i in $(seq 13); do sleep 2; T=$(perl -MTime::HiRes=time -e 'printf "%.1f",time'); echo "$T GET $($S get --micros --no-artwork 2>&1 | grep -o '"playing":[a-z]*\|"playbackRate":[0-9.]*\|null' | tr '\n' ' ') || BUNDLE $($S get --bundle-id=com.diag.player --micros --no-artwork 2>&1 | grep -o '"playing":[a-z]*\|\[\]' | head -1)"; done > get.log
set +x; for f in player stream stream.err spy get; do echo "=== $f"; cat $f.log $f 2>/dev/null; done; time $S get --micros --no-artwork >/dev/null
