"""Materialize pinned upstream inputs in a fresh, separate build directory."""
import argparse
from pathlib import Path
import shutil
import subprocess as sp
import sys

ROOT = Path(__file__).resolve().parent
BASE = 'dc3f620159197a3bfeb99f6d70185266d314de42'
CORE = '1a5fa60285bc2a864a5cd539c55a81f13b31eba0'


def fetch(dest, source, revision):
    sp.run(['git', 'init', '-q', str(dest)], check=True)
    git = ['git', '-C', str(dest)]
    sp.run([*git, 'fetch', '--quiet', '--no-tags', '--depth=1', source, revision], check=True)
    if sp.check_output([*git, 'rev-parse', 'FETCH_HEAD'], text=True).strip() != revision:
        raise SystemExit('Wrong upstream revision')
    return git


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument('destination', type=Path)
    cli.add_argument('--source', help='Optional local upstream checkout with a concord submodule', type=Path)
    args = cli.parse_args()
    dest = args.destination.resolve()
    dest.mkdir(parents=True, exist_ok=False)
    source = args.source.resolve() if args.source else None
    git = fetch(dest, str(source) if source else 'https://github.com/concord-net/FlClash.git', BASE)
    sp.run([*git, 'update-ref', 'HEAD', BASE], check=True)
    inputs = ['LICENSE', 'README.md', 'README_zh_CN.md']
    sp.run([*git, 'checkout', BASE, '--', *inputs], check=True)
    if (dest / 'LICENSE').read_bytes() != (ROOT / 'LICENSE').read_bytes():
        raise SystemExit('Upstream license mismatch')
    for name, target in [('README.md','README.upstream.md'),('README_zh_CN.md','README.upstream.zh.md')]:
        (dest / name).rename(dest / target)
    core = fetch(dest / 'concord', str(source / 'concord') if source else 'https://github.com/concord-net/concord.git', CORE)
    sp.run([*core, 'checkout', '--quiet', '--detach', CORE], check=True)
    shutil.copy2(ROOT / 'DISCLAIMER.md', dest / 'DISCLAIMER.md')
    for folder in ['tools', 'ohos', '.github']:
        shutil.copytree(ROOT / folder, dest / folder, ignore=shutil.ignore_patterns('__pycache__','*.pyc','oh_modules','build','.hvigor','.idea','local.properties'))
    sp.run([*git, 'add', '--', 'ohos','tools/harmony','.github/workflows'], check=True)
    sp.run([sys.executable,'-B','tools/harmony/verify.py'],cwd=dest,check=True)


if __name__ == '__main__':
    main()
