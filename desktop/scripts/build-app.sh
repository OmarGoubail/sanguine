#!/bin/zsh
# Builds a self-contained Sanguine.app.
#   scripts/build-app.sh DESK FONT_DIR OUT_DIR
# DESK      the engine executable built with `blood build desk.main` (copied to Contents/Helpers/desk)
# FONT_DIR  directory holding Literata-{Regular,Italic,Bold,BoldItalic}.ttf (copied to Contents/Resources/fonts)
# OUT_DIR   where Sanguine.app is written
# SANGUINE_ATS_HOST  optional .ts.net/.local host whose library uses a pinned self-signed key. ATS needs the exception for
#                    that key. The app still refuses plain HTTP to any host but this Mac.
# Uses Xcode's toolchain when installed (SwiftUI macros need it), through DEVELOPER_DIR only.
set -euo pipefail
here=${0:A:h}/..
desk=${1:?desk executable}; fonts=${2:?font directory}; out=${3:?output directory}
[[ -x $desk ]] || { print -u2 "not executable: $desk"; exit 1 }
for f in Regular Italic Bold BoldItalic; do [[ -f $fonts/Literata-$f.ttf ]] || { print -u2 "missing $fonts/Literata-$f.ttf"; exit 1 }; done
if [[ -z ${DEVELOPER_DIR:-} && -d /Applications/Xcode.app/Contents/Developer ]]; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi
(cd $here && swift build -c release --product Sanguine)
bin=$(cd $here && swift build -c release --show-bin-path)
app=$out/Sanguine.app
rm -rf $app
mkdir -p $app/Contents/{MacOS,Helpers,Resources/fonts}
cp $bin/Sanguine $app/Contents/MacOS/Sanguine
cp $desk $app/Contents/Helpers/desk
chmod 755 $app/Contents/Helpers/desk
# desk links bgrep, bloodbuzz/HarfRust, Unicode data and typst-blood code: ship every engine notice, as iOS does.
engine=$fonts/../..
if [[ -d $engine/licenses ]]; then
  mkdir -p $app/Contents/Resources/licenses
  cp $engine/licenses/*.txt $app/Contents/Resources/licenses/
  [[ -f $engine/licenses/README.md ]] && cp $engine/licenses/README.md $app/Contents/Resources/licenses/
  [[ -f $engine/pkg/bloodbuzz/LICENSE ]] && cp $engine/pkg/bloodbuzz/LICENSE $app/Contents/Resources/licenses/bloodbuzz-MIT.txt
fi
cp $fonts/Literata-{Regular,Italic,Bold,BoldItalic}.ttf $app/Contents/Resources/fonts/
[[ -f $fonts/../../licenses/OFL-Literata.txt ]] && cp $fonts/../../licenses/OFL-Literata.txt $app/Contents/Resources/fonts/
# The sans family is optional. desk looks for it beside Literata; Appearance offers it only when it is there.
if [[ -f $fonts/FiraSans-Regular.ttf ]]; then
  for f in Regular Italic Bold BoldItalic; do [[ -f $fonts/FiraSans-$f.ttf ]] || { print -u2 "missing $fonts/FiraSans-$f.ttf"; exit 1 }; done
  [[ -f $fonts/../../licenses/OFL-FiraSans.txt ]] || { print -u2 "missing the Fira Sans license"; exit 1 }
  cp $fonts/FiraSans-{Regular,Italic,Bold,BoldItalic}.ttf $fonts/../../licenses/OFL-FiraSans.txt $app/Contents/Resources/fonts/
fi
cp $here/Resources/Info.plist $app/Contents/Info.plist
# One ATS exception for a library with a pinned self-signed key, named by host (ATS cannot name IP addresses).
if [[ -n ${SANGUINE_ATS_HOST:-} ]]; then
  [[ $SANGUINE_ATS_HOST == *.ts.net || $SANGUINE_ATS_HOST == *.local ]] || { print -u2 "SANGUINE_ATS_HOST must be a .ts.net or .local name"; exit 1 }
  pb=/usr/libexec/PlistBuddy
  $pb -c "Add :NSAppTransportSecurity:NSExceptionDomains dict" $app/Contents/Info.plist
  $pb -c "Add :NSAppTransportSecurity:NSExceptionDomains:$SANGUINE_ATS_HOST dict" $app/Contents/Info.plist
  $pb -c "Add :NSAppTransportSecurity:NSExceptionDomains:$SANGUINE_ATS_HOST:NSExceptionAllowsInsecureHTTPLoads bool true" $app/Contents/Info.plist
  $pb -c "Add :NSAppTransportSecurity:NSExceptionDomains:$SANGUINE_ATS_HOST:NSIncludesSubdomains bool false" $app/Contents/Info.plist
fi
[[ -f $here/Resources/Sanguine.icns ]] && cp $here/Resources/Sanguine.icns $app/Contents/Resources/
print -n 'APPL????' > $app/Contents/PkgInfo
# Ad-hoc signatures: enough to run on this Mac. Distribution needs a Developer ID and notarization.
codesign --force --sign - --options runtime $app/Contents/Helpers/desk
codesign --force --sign - --options runtime $app
codesign --verify --strict $app
print "built $app"
