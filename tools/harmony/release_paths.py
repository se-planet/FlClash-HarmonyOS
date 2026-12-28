"""Check the extracted payload, including native source locations in stripped libraries."""
from pathlib import Path
import os
import re


def check_release_paths(archive):
    markers = {b'/' + b'Users/', b'/' + b'var/folders/', b'FlClash-Backups/'}
    for folder in [Path.home(), *(Path(os.environ[k]) for k in ('FLOW_BUILD_DIR', 'CARGO_HOME') if os.environ.get(k))]:
        for path in (folder.absolute(), folder.resolve()):
            if path != Path(path.anchor):
                markers.add(os.fsencode(path) + b'/')
    home_path = re.compile(rb'(?<![A-Za-z0-9_./-])/home/')
    for entry in archive.namelist():
        data = archive.read(entry)
        if (any(key in data or key in entry.encode() for key in markers) or
                home_path.search(data) or home_path.search(entry.encode())):
            raise ValueError(f'Local build path in {entry}. Rebuild the native library without --ui.')
