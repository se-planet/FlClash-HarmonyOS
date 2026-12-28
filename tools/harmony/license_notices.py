"""Collect the pinned OHOS normal dependency graph without downloading anything."""
from collections import defaultdict
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys

TARGET = 'aarch64-unknown-linux-ohos'
EXPECTED = '2162cab99b31b21f21ac3ebe733ed9b7bcf5e47a3d4cd301d94e9730a5de462b'
SUPPLEMENT = Path(__file__).with_name('license_supplement.txt')
NOTICE = re.compile(r'^(?:licen[cs]e|copyright|notice|copying|unlicense)(?:$|[._-])', re.I)
NESTED = {
    'aws-lc-sys': ('aws-lc/LICENSE', 'aws-lc/third_party/fiat/LICENSE'),
    'boring-sys': ('deps/boringssl/LICENSE',),
    'regex-syntax': ('src/unicode_tables/LICENSE-UNICODE',),
    'rquickjs-sys': ('quickjs/LICENSE', 'vendor/wasi-libc/NOTICE.md'),
    'tracing-core': ('src/spin/LICENSE',),
}


def packages(stage):
    output = subprocess.check_output([
        'cargo', 'tree', '--frozen', '-p', 'flcore', '--target', TARGET, '--edges', 'normal',
        '--prefix', 'none', '--format', '{p}|{l}', '--color', 'never'
    ], cwd=stage, encoding='utf-8')
    home = Path(os.environ.get('CARGO_HOME', Path.home() / '.cargo'))
    registry = sorted((home / 'registry/src').glob('*'))
    rows = {re.sub(r' \(\*\)$', '', line) for line in output.splitlines()}
    for row in sorted(rows):
        match = re.fullmatch(r'([\w-]+) v(\S+?)(?: \(proc-macro\))?(?: \((.+)\))?\|([^|]*)', row)
        if not match:
            raise ValueError('无法识别 Cargo 依赖记录')
        name, version, location, license_id = match.groups()
        if location:
            folder = Path(location).resolve()
            source = folder.relative_to(stage).as_posix()
        else:
            source = 'crates.io'
            folder = next((r / f'{name}-{version}' for r in registry if (r / f'{name}-{version}').is_dir()), None)
            if not folder:
                raise ValueError(f'缺少离线依赖 {name} {version}')
        yield name, version, license_id, source, folder


def collect(stage):
    texts = defaultdict(list)
    index = []
    missing = []
    for name, version, license_id, source, folder in packages(stage.resolve()):
        label = f'{name} {version}'
        index.append(f'{label} | {license_id or "见移植说明"} | {source}')
        if source.startswith(('crates/', 'bins/')):
            continue
        files = [f for f in folder.iterdir() if f.is_file() and NOTICE.match(f.name)]
        if not files:
            missing.append(f'{label} | {license_id}')
        files.extend(folder / child for child in NESTED.get(name, ()))
        for path in sorted(files):
            if not path.resolve().is_relative_to(folder.resolve()) or path.stat().st_size > 1024 * 1024:
                raise ValueError('异常的许可文件 ' + label)
            body = path.read_text(encoding='utf-8-sig')
            if not body.strip() or '\0' in body:
                raise ValueError('许可文件为空或非纯文本 ' + label)
            texts[body].append(f'{label} / {path.relative_to(folder).as_posix()}')
    extra = SUPPLEMENT.read_text(encoding='utf-8')
    if sorted(re.findall(r'^◆ (.+)$', extra, re.M)) != sorted(missing):
        raise ValueError('缺少顶层许可的包与补充声明不匹配，请复核版本和来源')
    out = [
        'FlClash-OpenHarmony · Rust 依赖与许可原文',
        'flcore · ' + TARGET + ' · cargo tree --edges normal',
        '下表包括过程宏及本地包，不能据此断定每个包均进入最终二进制。多许可表达式保留原样。',
        'Concord、移植说明和图标另见 LICENSE、THIRD_PARTY_NOTICES.md、HARMONY_NOTICES.md 与 ICON_NOTICES.txt。',
        'registry 包的源码可按名称和版本在 https://crates.io 查询。vendor 路径指向固定版本的 Concord，另应用本项目补丁。',
        '', f'依赖图共 {len(index)} 个包版本', *index,
        '', f'已为 {len(missing)} 个第三方包补入许可来源及文本。另附 Rust 标准库说明及 LLVM 运行库相关声明。',
        '', extra, '', f'以下为本地依赖目录收集的 {len(texts)} 组许可及声明原文。同文合列，标题列出来源。',
    ]
    for body, origins in texts.items():
        out.extend(['', '————————————————', *origins, '', body])
    return ('\n'.join(out) + '\n').encode('utf-8')


def verify(data):
    digest = hashlib.sha256(data).hexdigest()
    if digest != EXPECTED:
        raise ValueError(f'Rust 许可清单与已核对版本不一致，请复核依赖及原文。SHA-256 {digest}')


if __name__ == '__main__':
    content = collect(Path(sys.argv[1]))
    verify(content)
    Path(sys.argv[2]).write_bytes(content)
