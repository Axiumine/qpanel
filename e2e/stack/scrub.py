#!/usr/bin/env python3
"""Takes every secret out of what a failed run uploads: service logs, test results, Playwright traces.

    python3 -I e2e/stack/scrub.py <secrets.txt> <folder>

Two kinds of secret. The ones up.sh made are listed in secrets.txt. The ones the app made during the run (access tokens,
the refresh cookie and its signature) are found by the places they appear in, then removed wherever else they are. It
ends with a second look at every file and fails if one is left, and the workflow then uploads nothing.
"""

import base64
import json
import pathlib
import re
import sys
import urllib.parse
import zipfile

MARK = b'***'

# Where a secret of the app shows itself in a log or in the JSON lines of a trace. Each has one group: the secret.
FOUND_IN = [
    re.compile(rb'\\?"accessToken\\?"\s*:\s*\\?"([^"\\]+)'),
    # A session token as qpanel-common writes it, `access:<uuid>` or `refresh:<uuid>`, in a header, a cookie or a URL.
    re.compile(rb'((?:access|refresh)(?::|%3[Aa])[0-9a-fA-F-]{36})'),
    re.compile(rb'refresh_token(?:\.sig)?=([^;\s"\\]{8,})'),
    # The token of the mailed link that confirms a new email address.
    re.compile(rb'confirm-email\?token=([A-Za-z0-9_-]{20,})'),
    re.compile(rb'"name"\s*:\s*"(?:__Host-)?refresh_token(?:\.sig)?"\s*,\s*"value"\s*:\s*"([^"]+)"'),
    re.compile(rb'"name"\s*:\s*"(?:[Aa]uthorization|[Cc]ookie|[Ss]et-[Cc]ookie)"\s*,\s*"value"\s*:\s*"((?:[^"\\]|\\.){8,})"'),
]


def spellings(value: str) -> set[bytes]:
    """One secret, as it may be written: as it is, inside JSON, inside a URL, in base64."""
    return {
        value.encode(),
        json.dumps(value)[1:-1].encode(),
        urllib.parse.quote(value, safe='').encode(),
        base64.b64encode(value.encode()),
    }


def files(folder: pathlib.Path):
    for path in sorted(folder.rglob('*')):
        # A link could point anywhere on the runner: it is never followed and never uploaded.
        if path.is_symlink():
            path.unlink()
        elif path.is_file():
            yield path


def contents(path: pathlib.Path):
    """Everything of one file that would be uploaded: its bytes, and for a zip the name of each member too."""
    if path.suffix == '.zip':
        with zipfile.ZipFile(path) as archive:
            for info in archive.infolist():
                yield info.filename.encode()
                yield archive.read(info)
    else:
        yield path.read_bytes()


def redact(data: bytes, secrets: list[bytes]) -> bytes:
    for secret in secrets:
        data = data.replace(secret, MARK)
    return data


def rewrite(path: pathlib.Path, secrets: list[bytes]) -> None:
    if path.suffix != '.zip':
        path.write_bytes(redact(path.read_bytes(), secrets))
        return
    clean = path.with_suffix('.zip.clean')
    with zipfile.ZipFile(path) as archive, zipfile.ZipFile(clean, 'w', zipfile.ZIP_DEFLATED) as target:
        for info in archive.infolist():
            name = redact(info.filename.encode(), secrets).decode()
            target.writestr(name, redact(archive.read(info), secrets))
    clean.replace(path)


def main(secrets_file: str, folder_name: str) -> int:
    folder = pathlib.Path(folder_name)
    secrets: set[bytes] = set()
    for line in pathlib.Path(secrets_file).read_text().splitlines():
        if line:
            secrets |= spellings(line)

    for path in files(folder):
        for data in contents(path):
            for pattern in FOUND_IN:
                for match in pattern.finditer(data):
                    value = match.group(1)
                    if value != MARK:
                        secrets.add(value)

    # The longest first: a secret that holds another one is removed whole.
    ordered = sorted(secrets, key=len, reverse=True)
    for path in files(folder):
        rewrite(path, ordered)

    left = sum(1 for path in files(folder) for data in contents(path) for secret in ordered if secret in data)
    # A file's own name is not rewritten: one that holds a secret stops the upload.
    left += sum(1 for path in files(folder) for secret in ordered if secret in str(path.relative_to(folder)).encode())
    if left:
        print(f'scrub: {left} secret(s) are still there', file=sys.stderr)
        return 1
    print(f'scrub: {len(ordered)} spellings of secrets removed from {folder}')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1], sys.argv[2]))
