#!/usr/bin/env python3
"""Check the Play upload tool's edit flow against a fake transport.

The JWT signing uses a real throwaway RSA key (openssl), so the
signature a service-account token exchange would receive is verified
for real; every Google endpoint is faked. Run: python3 tests/play_upload_test.py
"""
import base64
import json
import subprocess
import sys
import tempfile
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'tools'))
import play_upload


def b64url_decode(segment):
    return base64.urlsafe_b64decode(segment + '=' * (-len(segment) % 4))


class FakeTransport:
    def __init__(self, fail_bundles=False):
        self.calls = []
        self.assertion = None
        self.track_body = None
        self.fail_bundles = fail_bundles

    def __call__(self, method, url, headers, body):
        self.calls.append((method, url, headers, body))
        if 'oauth2.googleapis.com/token' in url:
            form = urllib.parse.parse_qs(body.decode())
            assert form['grant_type'] == ['urn:ietf:params:oauth:grant-type:jwt-bearer']
            self.assertion = form['assertion'][0]
            return 200, {'access_token': 'test-token'}
        assert headers.get('Authorization') == 'Bearer test-token', headers
        if method == 'POST' and url.endswith('/edits'):
            return 200, {'id': 'edit-1'}
        if '/bundles' in url:
            if self.fail_bundles:
                raise play_upload.PlayError('POST', url, 500, {'error': 'boom'})
            return 200, {'versionCode': 7}
        if '/tracks/' in url:
            self.track_body = json.loads(body)
            return 200, {}
        if url.endswith(':commit'):
            return 200, {}
        if method == 'DELETE':
            return 204, {}
        raise AssertionError(f'unexpected request {method} {url}')


def sequence(calls):
    names = []
    for method, url, _headers, _body in calls:
        if 'oauth2.googleapis.com/token' in url:
            names.append('token')
        elif '/bundles' in url:
            names.append('bundles')
        elif '/tracks/' in url:
            names.append('tracks')
        elif url.endswith(':commit'):
            names.append('commit')
        elif method == 'DELETE':
            names.append('abort')
        elif url.endswith('/edits'):
            names.append('edits')
    return names


def main():
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        key = tmp / 'key.pem'
        subprocess.run(
            ['openssl', 'genpkey', '-algorithm', 'RSA',
             '-pkeyopt', 'rsa_keygen_bits:2048', '-out', str(key)],
            check=True, capture_output=True)
        pub = tmp / 'pub.pem'
        subprocess.run(['openssl', 'rsa', '-in', str(key), '-pubout', '-out', str(pub)],
                       check=True, capture_output=True)
        service_account = {
            'client_email': 'ci@example.iam.gserviceaccount.com',
            'private_key': key.read_text(),
            'token_uri': 'https://oauth2.googleapis.com/token',
        }
        aab = b'fake-aab-bytes'
        transport = FakeTransport()
        code = play_upload.upload_aab(
            service_account, aab, package='com.example.app', track='internal',
            release_name='Planet Render 1.0.2 (3)', status='completed',
            transport=transport, now=1_700_000_000)
        assert code == 7, code
        assert sequence(transport.calls) == ['token', 'edits', 'bundles', 'tracks', 'commit'], \
            sequence(transport.calls)
        bundle_body = [body for _m, url, _h, body in transport.calls if '/bundles' in url][0]
        assert bundle_body == aab
        release = transport.track_body['releases'][0]
        assert release == {'name': 'Planet Render 1.0.2 (3)', 'versionCodes': [7],
                           'status': 'completed'}, release
        assert transport.track_body['track'] == 'internal'

        # The exchanged JWT is genuinely RS256-signed by the SA key.
        header_b64, payload_b64, signature_b64 = transport.assertion.split('.')
        header = json.loads(b64url_decode(header_b64))
        claims = json.loads(b64url_decode(payload_b64))
        assert header == {'alg': 'RS256', 'typ': 'JWT'}, header
        assert claims['iss'] == 'ci@example.iam.gserviceaccount.com'
        assert claims['aud'] == 'https://oauth2.googleapis.com/token'
        assert claims['scope'] == 'https://www.googleapis.com/auth/androidpublisher'
        assert claims['exp'] - claims['iat'] == 3600
        data = tmp / 'data.bin'
        data.write_bytes(f'{header_b64}.{payload_b64}'.encode())
        signature = tmp / 'sig.bin'
        signature.write_bytes(b64url_decode(signature_b64))
        verified = subprocess.run(
            ['openssl', 'dgst', '-sha256', '-verify', str(pub), '-signature', str(signature), str(data)],
            capture_output=True, text=True)
        assert verified.returncode == 0 and 'Verified OK' in verified.stdout, verified.stdout

        # A failed bundle upload aborts the edit instead of committing it.
        failing = FakeTransport(fail_bundles=True)
        try:
            play_upload.upload_aab(
                service_account, aab, package='com.example.app', track='internal',
                release_name='x', status='draft', transport=failing, now=1_700_000_000)
            raise AssertionError('bundle failure should propagate')
        except play_upload.PlayError:
            pass
        assert sequence(failing.calls) == ['token', 'edits', 'bundles', 'abort'], \
            sequence(failing.calls)

    print('PLAY UPLOAD OK: JWT RS256 verified, edit flow order, abort on failure')


if __name__ == '__main__':
    main()
