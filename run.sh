#!/bin/sh
# Builds everything, assembles Simulacro.app and opens it. Usage: ./run.sh
set -e
cd "$(dirname "$0")"
CONFIG=${CONFIG:-debug} # release.sh sets these three
swift build -c "$CONFIG"
Injected/build.sh >/dev/null
APP=${APP:-.build/Simulacro.app}
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/$CONFIG/Simulacro" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
# Light, dark, tinted and clear versions of the icon; the .icns is for what does not read them.
# Full paths: actool answers from a process that stays alive in the folder of whoever called it first.
mkdir -p .build/icon
xcrun actool "$PWD/Brand/AppIcon.icon" --compile "$PWD/.build/icon" --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist "$PWD/.build/icon/icon.plist" --errors --output-format human-readable-text >.build/icon/log ||
    { cat .build/icon/log; exit 1; }
cp .build/icon/Assets.car "$APP/Contents/Resources/"
cp Brand/AppIcon.icns "$APP/Contents/Resources/"
cp .build/SimulacroInjected.dylib "$APP/Contents/Resources/"
cp -R Localization/*.lproj "$APP/Contents/Resources/"
cp CHANGELOG.md LICENSE "$APP/Contents/Resources/" # Settings ▸ About shows them
cp -R skills "$APP/Contents/Resources/" # the guide Settings ▸ Agents links from the agents' folders
# A key missing from a table shows up raw on screen, silently: check both directions.
python3 - <<'PY'
import glob, re
source = ''.join(open(f).read() for f in glob.glob('Sources/Simulacro/**/*.swift', recursive=True))
def keys(lang):
    return re.findall(r'^"((?:[^"\\]|\\.)*)" = ', open('Localization/%s.lproj/Localizable.strings' % lang).read(), re.M)
en, es = keys('en'), keys('es')
assert len(en) == len(set(en)), 'Duplicate keys: %s' % sorted(k for k in set(en) if en.count(k) > 1)
assert set(en) == set(es), 'Keys not in both languages: %s' % sorted(set(en) ^ set(es))
# Keys built at run time ("monitor.how.\(id)") appear in the source only as their prefix.
unused = [k for k in en if '"' + k + '"' not in source and '"' + k.rsplit('.', 1)[0] + '.\\(' not in source]
assert not unused, 'Keys not used in the code: %s' % unused
# Any literal shaped like a key (area.name) must exist, or it would be shown raw.
areas = '|'.join(sorted({k.split('.')[0] for k in en}))
# Preference names (panel.side, …) have the same shape: leave out @AppStorage/forKey literals and Prefs.swift.
code = ''.join(open(f).read() for f in glob.glob('Sources/Simulacro/**/*.swift', recursive=True) if not f.endswith('Prefs.swift'))
code = re.sub(r'(AppStorage\(|forKey: )"[^"]*"', '', code)
shaped = set(re.findall(r'"((?:%s)\.[a-z0-9_.]+)"' % areas, code))
unknown = sorted(shaped - set(en))
assert not unknown, 'Keys used in the code but missing from the tables: %s' % unknown
# A translation whose %d / %@ differ from the original crashes in String(format:), or prints rubbish.
def table(lang):
    return dict(re.findall(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";', open('Localization/%s.lproj/Localizable.strings' % lang).read(), re.M))
spec = lambda text: re.findall(r'%(?:\d+\$)?[-+0#]*\d*(?:\.\d+)?(?:l{0,2})([@dfsuxXeg])', text.replace('%%', ''))
a, b = table('en'), table('es')
differ = sorted(k for k in a if k in b and sorted(spec(a[k])) != sorted(spec(b[k])))
assert not differ, 'Format specifiers differ between languages: %s' % differ
PY
# With a development certificate the camera permission survives rebuilds; without one, ad-hoc signing.
# IDENTITY names another one, for a release: then it is that one or nothing.
ASKED=$IDENTITY
[ -n "$ASKED" ] || IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ && !/REVOKED/ {print $2; exit}')
# Hardened: without `-o runtime` any process could load its own code into Simulacro and use its camera permission.
sign() { codesign -s "$1" --force -o runtime --entitlements Simulacro.entitlements "$APP"; }
if [ -n "$ASKED" ]; then
    # Apple only notarizes what is signed inside and out with that certificate and its time stamp.
    codesign -s "$ASKED" --force --timestamp "$APP/Contents/Resources/SimulacroInjected.dylib"
    codesign -s "$ASKED" --force --timestamp -o runtime --entitlements Simulacro.entitlements "$APP"
else
    sign "${IDENTITY:--}" >/dev/null 2>&1 || sign -
fi
[ -n "$NO_OPEN" ] && exit 0
pkill -x Simulacro && sleep 1 || true # wait for it to die, or open reuses the instance that is closing
open "$APP"
