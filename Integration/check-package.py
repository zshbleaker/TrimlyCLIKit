#!/usr/bin/env python3
"""Check that the package offers one library product, and only as a dynamic library.

With a second or an automatic product, a consumer could link TrimlyCLIKit
statically and end up with one copy in the app and another in its tool.
"""
import json
from pathlib import Path
import subprocess
import sys

NAME = 'TrimlyCLIKit'


def main():
    package = Path(__file__).resolve().parents[1]
    dump = subprocess.run(['/usr/bin/xcrun', 'swift', 'package', '--package-path', str(package), 'dump-package'],
                          stdout=subprocess.PIPE, check=True).stdout
    # {"name": "TrimlyCLIKit", "type": {"library": ["dynamic"]}, …}; an
    # executable product has {"executable": null}.
    libraries = [(product['name'], product['type']['library'][0])
                 for product in json.loads(dump)['products'] if 'library' in product['type']]
    if libraries != [(NAME, 'dynamic')]:
        found = ', '.join(f'{name} ({linkage})' for name, linkage in libraries) or 'none'
        print(f'FAIL  the only library product must be {NAME} (dynamic); found: {found}')
        return 1
    print(f'ok    one library product: {NAME}, dynamic')
    return 0


if __name__ == '__main__':
    sys.exit(main())
