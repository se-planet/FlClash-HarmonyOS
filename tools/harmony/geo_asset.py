"""The release database is independent of FlClash's historical GeoIP snapshot."""
import gzip
import hashlib
import sys
from pathlib import Path

SOURCE = Path(__file__).parent / 'data' / 'dbip-country-lite-2026-12.mmdb.gz'
DIGEST = '83d74f5ddede7aa8a842e4025318f5428e06db969593a9210b92c80b17c09c1d'


def database():
    data = gzip.decompress(SOURCE.read_bytes())
    if hashlib.sha256(data).hexdigest() != DIGEST:
        raise ValueError('Unexpected DB-IP Lite data')
    return data


if __name__ == '__main__':
    Path(sys.argv[1]).write_bytes(database())
