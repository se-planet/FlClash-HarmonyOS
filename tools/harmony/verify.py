"""Offline source checks. HAP packaging is a separate SDK-dependent job."""
import hashlib
from geo_asset import database, DIGEST
import json
import re
import xml.etree.ElementTree as xml
from pathlib import Path
import subprocess

def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()

base = 'dc3f620159197a3bfeb99f6d70185266d314de42'
core = '1a5fa60285bc2a864a5cd539c55a81f13b31eba0'
git('merge-base', '--is-ancestor', base, 'HEAD')
assert git('rev-parse', 'HEAD:concord') == core == git('-C', 'concord', 'rev-parse', 'HEAD')
assert git('rev-parse', 'HEAD:plugins/prism_ui') == 'be311026e8951345a39a9152559aa924fd9dc021'
for source, local in [('LICENSE', 'LICENSE'), ('README.md', 'README.upstream.md'),
                      ('README_zh_CN.md', 'README.upstream.zh.md')]:
    assert Path(local).read_bytes() == subprocess.check_output(['git', 'show', f'{base}:{source}']), local
assert Path('concord/LICENSE').read_bytes() == Path('LICENSE').read_bytes()
assert 'license = "GPL-3.0-or-later"' in Path('concord/Cargo.toml').read_text()
assert Path('concord/THIRD_PARTY_NOTICES.md').read_bytes() == subprocess.check_output(
    ['git', '-C', 'concord', 'show', f'{core}:THIRD_PARTY_NOTICES.md'])
attribution = Path('ohos/entry/src/main/resources/rawfile/HARMONY_NOTICES.md').read_text()
for item in (base, core, 'GPL-3.0-or-later', 'vendor/gotatun', 'MPL-2.0', 'RUST_NOTICES.txt', 'ICON_NOTICES.txt'):
    assert item in attribution, item
database()
assert 'DB-IP' in attribution and 'https://creativecommons.org/licenses/by/4.0/' in attribution
assert DIGEST in Path('ohos/entry/src/main/ets/storage/GeoStore.ets').read_text()
audit = Path('ohos/OPEN_SOURCE.md').read_text()
assert hashlib.sha256(Path('tools/harmony/concord.patch').read_bytes()).hexdigest() in audit
schemas = Path('concord/schema')
for name, digest in [
    ('api.json', 'ea395b318945c5ba72d298df0f72a299ba89d4feea7794c4f4608cba926c9b86'),
    ('config-schema.json', '482ff45b11e06da15ed364ee287ec70b74d48296e61ab84d7aeaf0368e2cba22')
]:
    assert hashlib.sha256((schemas / name).read_bytes()).hexdigest() == digest, name
api = json.loads((schemas / 'api.json').read_text())
methods = {item['name'] for item in api['methods']}
assert api['version'] == 1
assert {'config.apply', 'config.general', 'tun.start', 'tun.stop', 'network.update', 'engine.state',
        'proxy.groups', 'proxy.select', 'rule.list', 'delay.test', 'probe.services', 'core.stats', 'core.hello', 'core.init'} <= methods
assert 'fellBack' in api['$defs']['GeneralState']['properties']
jobs = list(Path('.github/workflows').glob('*.y*ml'))
assert len(jobs) == 1 and jobs[0].read_text().split('on:\n',1)[1].split('permissions:',1)[0].strip() == 'workflow_dispatch:'
for path in git('ls-files', '-z', 'ohos', 'tools/harmony', '.github/workflows', '.gitmodules').rstrip('\0').split('\0'):
    assert not path.endswith(('.cer','.p7b','.p12','.hap','.so','.jks','local.properties')), path
    assert not Path(path).name.startswith(('device-apps-', 'apps-', 'profile-', 'picker-import.')), path
    if not Path(path).exists() and re.fullmatch(
            r'ohos/(AppScope/resources/base/media/flclash[.]png|entry/src/main/resources/base/media/(brand_\w+[.]svg|flclash_glyph[.]webp))', path):
        continue  # Removed legacy artwork may still be in the development index.
    raw = Path(path).read_bytes().lower()
    assert not any(marker in raw for marker in [b'kepler' + b'16f/', b'github.com/' + b'tljk/', b'/use' + b'rs/']), path
print('FlClash and Concord pins, protocol and manual workflows verified.')
subprocess.run(['git','-C','concord','apply','--check','--whitespace=nowarn',
                '../tools/harmony/concord.patch'], check=True)
app = json.loads(Path('ohos/AppScope/app.json5').read_text())['app']
assert app['bundleName'] == 'cn.seplanet.flclash'
assert app['label'] == '$string:app_name'
assert app['versionCode'] >= 4
assert app['versionName'] in Path('ohos/entry/src/main/ets/pages/Index.ets').read_text()
labels = json.loads(Path('ohos/AppScope/resources/base/element/string.json').read_text())['string']
assert [v['value'] for v in labels if v['name'] == 'app_name'] == ['FlClash']
assert json.loads(Path('ohos/oh-package.json5').read_text())['name'] == 'flclash-openharmony'
entry = Path('ohos/entry/src/main')
module = json.loads((entry / 'module.json5').read_text())['module']
ability = module['abilities'][0]
assert app['icon'] == ability['icon'] == '$media:flclash'
assert ability['startWindowIcon'] == '$media:flclash_glyph'
media = entry / 'resources/base/media'
mark = Path('ohos/AppScope/resources/base/media/flclash.svg')
assert hashlib.sha256(mark.read_bytes()).hexdigest() == '26b47e169445066ccd16b1705885ad76bb3b754bcddda61360caf427eaa364e2'
assert mark.read_bytes() == (media / 'flclash_glyph.svg').read_bytes()
assert not list(media.glob('brand_*')) and not (media / 'flclash_glyph.webp').exists()
assert not mark.with_suffix('.png').exists()
assert len(list(media.glob('ic_*.svg'))) == 19 and len(list(media.glob('shortcut_*.svg'))) == 2
for path in [mark, *media.glob('*.svg')]:
    svg = xml.parse(path)
    if path.name.startswith('ic_'):
        # ArkUI fills open strokes when Image.fillColor is applied.
        assert all('stroke' not in node.attrib and node.get('fill') != 'none' for node in svg.iter()), path
    assert svg.getroot().tag == '{http://www.w3.org/2000/svg}svg'
    for node in svg.iter():
        assert node.tag.rsplit('}', 1)[-1] in {'svg','path','circle','defs','linearGradient','stop','g','rect','ellipse'}
        assert not any(attr.lower().endswith('href') or attr.lower().startswith('on') for attr in node.attrib)
icons = (entry / 'resources/rawfile/ICON_NOTICES.txt').read_text()
assert 'GNU GPL' in icons and '不内置其他应用的品牌图标' in icons
for record in module['abilities'] + module['extensionAbilities']:
    assert (entry / record['srcEntry']).is_file()
    assert {i['name'] for i in module['requestPermissions']} == {
        'ohos.permission.INTERNET', 'ohos.permission.GET_NETWORK_INFO', 'ohos.permission.READ_PASTEBOARD'
    }
for source in (entry / 'ets').rglob('*.ets'):
    assert 'caData:' not in source.read_text(), source
assert 'setCustomDensity' not in (entry / 'ets/entryability/EntryAbility.ets').read_text()
print('Pinned patch, entry points and permissions verified.')
