#!/bin/sh
# Prepares a version: its number in Info.plist, and what was [Unreleased] in the changelog under it with today's date.
# It commits nothing. Usage: ./bump.sh 0.2.0
set -e
cd "$(dirname "$0")"
python3 - "$1" <<'PY'
import datetime, plistlib, re, sys
new = sys.argv[1]
if not re.fullmatch(r'\d+\.\d+\.\d+', new): sys.exit('Usage: ./bump.sh 0.2.0')
info, log = open('Info.plist', encoding='utf-8').read(), open('CHANGELOG.md', encoding='utf-8').read()
now = plistlib.loads(info.encode())
number = lambda v: [int(n) for n in (v.split('.') + ['0', '0'])[:3]]
if '## [%s]' % new in log: sys.exit('CHANGELOG.md already has %s' % new)
if number(new) < number(now['CFBundleShortVersionString']): sys.exit('The version is already %s' % now['CFBundleShortVersionString'])
head = '## [Unreleased]\n'
if '\n- ' not in log.split(head)[1].split('\n## [')[0]: sys.exit('Nothing under [Unreleased]')
def put(text, key, value):
    return re.sub(r'(<key>%s</key>\s*<string>)[^<]*' % key, lambda m: m[1] + value, text)
info = put(put(info, 'CFBundleShortVersionString', new), 'CFBundleVersion', str(int(now['CFBundleVersion']) + 1))
open('Info.plist', 'w', encoding='utf-8').write(info)
open('CHANGELOG.md', 'w', encoding='utf-8').write(log.replace(head, '%s\n## [%s] - %s\n' % (head, new, datetime.date.today()), 1))
print('%s, build %d. Now: a pull request to main.' % (new, int(now['CFBundleVersion']) + 1))
PY
