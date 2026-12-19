#!/usr/bin/env python3
"""Upload a signed .aab to a Google Play track via the Developer API.

Service-account auth only (no third-party action): mint an RS256 JWT
with openssl, exchange it for an access token, then run one edit --
insert, upload bundle, update track, commit. A failed upload aborts
the edit so no half-finished release is left behind.

Usage (CI sets the JSON through the environment):
    GOOGLE_PLAY_SERVICE_ACCOUNT_JSON='...' tools/play_upload.py \
        --aab ../build/android/PlanetRender360.aab --track internal \
        --release-name "Planet Render 1.0.2 (3)"
The service account needs the Android Publisher API enabled and app
release permission for this package in Play Console.
"""
import argparse
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

_PACKAGE = 'com.petrituononen.planetrender360'
_SCOPE = 'https://www.googleapis.com/auth/androidpublisher'
_API = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications'
_UPLOAD = 'https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications'


class PlayError(Exception):
    def __init__(self, method, url, status, payload):
        super().__init__(f'{method} {url} -> {status}: {payload}')
        self.method = method
        self.url = url
        self.status = status
        self.payload = payload


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode()


def sign_rs256(data, pem_text):
    """RSASSA-PKCS1-v1_5 + SHA-256 signature, via openssl (no deps)."""
    with tempfile.NamedTemporaryFile('w', suffix='.pem', delete=False) as key_file:
        key_file.write(pem_text)
        key_path = key_file.name
    try:
        os.chmod(key_path, 0o600)
        result = subprocess.run(
            ['openssl', 'dgst', '-sha256', '-sign', key_path],
            input=data, capture_output=True, check=False)
    finally:
        os.unlink(key_path)
    if result.returncode != 0:
        raise PlayError('sign', 'openssl', result.returncode,
                        result.stderr.decode(errors='replace').strip())
    return result.stdout


def build_assertion(service_account, now):
    header = {'alg': 'RS256', 'typ': 'JWT'}
    claims = {
        'iss': service_account['client_email'],
        'scope': _SCOPE,
        'aud': service_account.get('token_uri', 'https://oauth2.googleapis.com/token'),
        'iat': now,
        'exp': now + 3600,
    }
    signing_input = '.'.join(
        b64url(json.dumps(part, separators=(',', ':')).encode())
        for part in (header, claims))
    signature = sign_rs256(signing_input.encode(), service_account['private_key'])
    return f'{signing_input}.{b64url(signature)}'


def http_transport(method, url, headers, body):
    request = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=600) as response:
            raw = response.read()
            return response.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as error:
        raw = error.read().decode(errors='replace')
        try:
            payload = json.loads(raw)
        except ValueError:
            payload = raw[:500]
        raise PlayError(method, url, error.code, payload) from error
    except urllib.error.URLError as error:
        raise PlayError(method, url, 0, str(error.reason)) from error


def access_token(service_account, transport, now):
    form = urllib.parse.urlencode({
        'grant_type': 'urn:ietf:params:oauth:grant-type:jwt-bearer',
        'assertion': build_assertion(service_account, now),
    }).encode()
    _status, payload = transport(
        'POST', service_account.get('token_uri', 'https://oauth2.googleapis.com/token'),
        {'Content-Type': 'application/x-www-form-urlencoded'}, form)
    if 'access_token' not in payload:
        raise PlayError('POST', 'oauth2 token', 200, payload)
    return payload['access_token']


def upload_aab(service_account, aab, package, track, release_name,
               status='completed', transport=http_transport, now=None):
    """One Play edit: upload `aab` and release it on `track`. Returns versionCode."""
    now = int(time.time()) if now is None else now
    auth = {'Authorization': f'Bearer {access_token(service_account, transport, now)}'}
    base = f'{_API}/{package}'
    _status, edit = transport('POST', f'{base}/edits',
                               {**auth, 'Content-Type': 'application/json'}, b'{}')
    edit_id = edit.get('id')
    if not edit_id:
        raise PlayError('POST', f'{base}/edits', 200, edit)
    try:
        _status, bundle = transport(
            'POST', f'{_UPLOAD}/{package}/edits/{edit_id}/bundles?uploadType=media',
            {**auth, 'Content-Type': 'application/octet-stream'}, aab)
        version_code = int(bundle['versionCode'])
        track_body = json.dumps({
            'track': track,
            'releases': [{'name': release_name, 'versionCodes': [version_code],
                          'status': status}],
        }).encode()
        transport('PATCH', f'{base}/edits/{edit_id}/tracks/{track}',
                  {**auth, 'Content-Type': 'application/json'}, track_body)
        transport('POST', f'{base}/edits/{edit_id}:commit',
                  {**auth, 'Content-Type': 'application/json'}, b'{}')
    except Exception:
        try:
            transport('DELETE', f'{base}/edits/{edit_id}', auth, b'')
        except Exception:
            pass  # best effort: the edit expires on its own if abort fails
        raise
    return version_code


def load_service_account(path=None):
    """From GOOGLE_PLAY_SERVICE_ACCOUNT_JSON, else from a key file."""
    raw = os.environ.get('GOOGLE_PLAY_SERVICE_ACCOUNT_JSON', '')
    if raw.strip():
        return json.loads(raw)
    if path:
        return json.loads(Path(path).read_text())
    raise SystemExit('set GOOGLE_PLAY_SERVICE_ACCOUNT_JSON or pass --service-account FILE')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--aab', required=True, help='signed .aab to upload')
    parser.add_argument('--package', default=_PACKAGE)
    parser.add_argument('--track', default='internal')
    parser.add_argument('--release-name', default=None)
    parser.add_argument('--status', choices=('draft', 'completed'), default='completed')
    parser.add_argument('--service-account', default=None, help='service account JSON file')
    args = parser.parse_args(argv)
    aab_path = Path(args.aab)
    if not aab_path.is_file():
        parser.error(f'aab not found: {aab_path}')
    try:
        service_account = load_service_account(args.service_account)
        release_name = args.release_name or aab_path.stem
        version_code = upload_aab(
            service_account, aab_path.read_bytes(), package=args.package,
            track=args.track, release_name=release_name, status=args.status)
    except PlayError as error:
        print(f'play_upload: {error}', file=sys.stderr)
        return 1
    except (KeyError, ValueError) as error:
        print(f'play_upload: bad service account: {error}', file=sys.stderr)
        return 2
    print(f'Uploaded versionCode {version_code} to the {args.track} track '
          f'(edit committed, status {args.status})')
    return 0


if __name__ == '__main__':
    sys.exit(main())
