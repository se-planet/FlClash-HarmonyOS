"""Check unsigned HAPs, requiring release unless debug was explicitly requested."""
from pathlib import Path
import hashlib
import json
import re
import sys
from zipfile import ZipFile
from geo_asset import database
from license_notices import verify as verify_rust_notices
from release_paths import check_release_paths

root = Path(__file__).resolve().parents[2]
if not __debug__:
    raise SystemExit('HAP verification requires Python assertions')
assert 2 <= len(sys.argv) <= 4
mode = sys.argv[2] if len(sys.argv) >= 3 else 'release'
dual = len(sys.argv) == 4
assert mode in ('debug', 'release')
with ZipFile(sys.argv[1]) as z:
    assert z.testzip() is None
    if mode == 'release':
        check_release_paths(z)
    names = z.namelist()
    assert len(names) == len(set(names))
    assert not any(n.endswith(('.cer', '.p12', '.p7b', '.key', '.pem', '.yaml', '.yml')) for n in names)
    doc = json.loads(z.read('module.json'))
    app, mod = doc['app'], doc['module']
    expected = json.loads((root / 'ohos/AppScope/app.json5').read_text())['app']
    assert app['bundleName'] == 'cn.seplanet.flclash'
    core = z.read('libs/arm64-v8a/libflcore.so')
    assert not re.search(rb's0\.[a-z][a-z0-9._]{1,}', core)
    assert b'haps/entry_test/' not in core
    ark = z.read('ets/modules.abc')
    forbidden = (b'FlowLabV2', b'FlowScopeTun', b'FlowLife', b'cn.seplanet.flclash.lab', b'canary-s004.invalid',
                 b'ManualScopeSetup', b'WindowProbe', b'ManualWindows', b'ManualPrivacyRetention', b'NC07CommitThenLostAckThenColdDuplicate', b'UsageV2.test', b'UsageJournal', b'ManualStorageCrash',
                 b'S003_SAMPLE', b'S004_RAM', b'S006_SETUP', b'S007_BUDGET', b'S005_PARSE',
                 b'ohosTest', b'@ohos/hypium', b'entry_test', b'ManualParserMatrix', b's005/',
                 b'ManualParserRetention', b'S005_ITER', b'S001_NAV', b'NativeBoundaryV2')
    assert all(marker not in ark for marker in forbidden)
    assert not any('ohosTest' in name or 'entry_test' in name or '/s005/' in name for name in names)
    assert 'entry_test' not in doc['module']['name']
    assert all(app[k] == expected[k] for k in ('versionCode', 'versionName'))
    assert not any(Path(n).name.startswith(('device-apps-', 'apps-', 'profile-', 'picker-import.')) for n in names)
    assert app['label'] == '$string:app_name' and b'FlClash' in z.read('resources.index')
    assert app['targetAPIVersion'] == app['minAPIVersion'] == 260000026
    assert app['buildMode'] == mode and app['debug'] is (mode == 'debug')
    assert {x['name'] for x in mod['requestPermissions']} == {
        'ohos.permission.INTERNET', 'ohos.permission.GET_NETWORK_INFO',
        'ohos.permission.READ_PASTEBOARD'
    }
    assert {(x['name'],x['type'],x['exported']) for x in mod['extensionAbilities']} == {
        ('FlowVpn','vpn',False), ('FlowForm','form',True)
    }
    for filename in ('LICENSE', 'concord/THIRD_PARTY_NOTICES.md', 'ohos/entry/src/main/resources/rawfile/HARMONY_NOTICES.md'):
        path = root / filename
        assert z.read('resources/rawfile/' + path.name) == path.read_bytes()
    verify_rust_notices(z.read('resources/rawfile/RUST_NOTICES.txt'))
    resources = root / 'ohos/entry/src/main/resources'
    media = resources / 'base/media'
    packaged = {n for n in names if n.startswith('resources/base/media/') and not n.endswith('/')}
    expected = {'resources/base/media/flclash.svg': root / 'ohos/AppScope/resources/base/media/flclash.svg'}
    for path in media.glob('*.svg'):
        assert not path.name.startswith('brand_')
        expected['resources/base/media/' + path.name] = path
    # SDK 26.0.1 rasterizes the launcher SVG to 512 px, leaving the splash SVG unchanged.
    raster = 'resources/base/media/flclash.png'
    if raster in packaged:
        source = expected.pop('resources/base/media/flclash.svg')
        assert source.read_bytes() == (media / 'flclash_glyph.svg').read_bytes()
        assert hashlib.sha256(z.read(raster)).hexdigest() == 'dfb7fdc197736b2db8e9941e3b4dc2177e7f2a992fbf5443292846c4033c4928'
        packaged.remove(raster)
    assert packaged == set(expected), packaged.symmetric_difference(expected)
    for name, path in expected.items():
        assert z.read(name) == path.read_bytes(), name
    assert z.read('resources/rawfile/ICON_NOTICES.txt') == (resources / 'rawfile/ICON_NOTICES.txt').read_bytes()
    libs = {n for n in names if n.endswith('.so')}
    allowed = {'libs/arm64-v8a/libflcore.so', 'libs/arm64-v8a/libflclash.so'}
    if dual:
        from dual_core import artifacts
        assert mode == 'debug'
        allowed.add('libs/arm64-v8a/libflcandidate.so')
        for path, payload in artifacts(Path(sys.argv[3])):
            assert z.read(path) == payload, path
        assert b'libflcandidate.so' in z.read('libs/arm64-v8a/libflclash.so')
    assert libs == allowed
    for lib in sorted(libs):
        raw = z.read(lib)
        if mode == 'release' and lib.endswith('/libflcore.so'):
            assert database() in raw, 'Missing approved DB-IP country database'
        assert raw[:5] == b'\x7fELF\x02' and int.from_bytes(raw[18:20], 'little') == 183
        print(lib, hashlib.sha256(raw).hexdigest())
    print('Verified', app['bundleName'], app['versionName'], app['compileSdkVersion'])
