"""Optional APK verification only. Ordinary Flutter builds do not use this script."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('verify',), nargs='?', default='verify')
    parser.add_argument('--apk', type=Path, default=ROOT / 'build/app/outputs/flutter-apk/app-release.apk')
    args = parser.parse_args()
    ca = re.search(r"factoryCa = '([^']+)'", (ROOT / 'lib/factory_ca.dart').read_text('utf-8')).group(1)
    required = [ca, 'https://172.16.4.104:3444', 'https://ecad.giulianovars.ru/gn-mobile', '/v2/session']
    forbidden = ['gn_api.php', '/sqltran', '172.16.4.104:3000', 'https://172.16.4.104:3443']
    legacy = ROOT / 'lib/warehouse_photo_config.local.dart'
    if legacy.exists():
        match = re.search(r'warehousePhotoToken\s*=\s*("(?:\\.|[^"\\])*")', legacy.read_text('utf-8-sig'))
        if match:
            forbidden.append(json.loads(match.group(1).replace(r'\$', '$')))
    with zipfile.ZipFile(args.apk) as archive:
        libraries = [n for n in archive.namelist() if n.startswith('lib/') and n.endswith('/libapp.so')]
        if not libraries:
            libraries = [n for n in archive.namelist() if n.endswith('/kernel_blob.bin')]
        if not libraries:
            raise SystemExit('No Dart libraries or debug kernel in APK.')
        for name in libraries:
            data = archive.read(name)
            if not all(v.encode() in data for v in required) or any(v and v.encode() in data for v in forbidden):
                raise SystemExit(f'Configuration mismatch in {name}. Do not install this APK.')
    print(f'Factory API configuration verified in {len(libraries)} Dart artifacts. No secrets printed.')
    print('APK:', args.apk.resolve())
    print('SHA-256:', hashlib.sha256(args.apk.read_bytes()).hexdigest())


if __name__ == '__main__':
    main()
