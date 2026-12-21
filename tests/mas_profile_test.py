#!/usr/bin/env python3
"""Check the Mac App Store profile tool's certificate lookup.

The ASC API rejects MAC_APP_STORE as a certificate type: the valid
app-certificate types are MAC_APP_DISTRIBUTION and DISTRIBUTION
(MAC_APP_STORE is the *profile* type), so matching_certificate_id must
query those and match the keychain identity by SHA1 fingerprint.
Run: python3 tests/mas_profile_test.py
"""
import base64
import sys
import tempfile
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'tools'))
import mas_profile


def cert(cid, content):
    return {'id': cid, 'attributes': {'certificateContent': content}}


def cert_request(by_type, calls):
    def request(method, path, tok, body=None):
        query = urllib.parse.parse_qs(urllib.parse.urlparse(path).query)
        ctype = query['filter[certificateType]'][0]
        calls.append((method, path, ctype))
        return {'data': by_type.get(ctype, [])}
    return request


def main():
    mas_profile.local_identity_name = lambda: 'Apple Distribution: Test (TEAMID)'
    mas_profile.local_fingerprint = lambda name: 'AA'
    der_right = b'DER_RIGHT'
    der_wrong = b'DER_WRONG'
    b64_right = base64.b64encode(der_right).decode()
    b64_wrong = base64.b64encode(der_wrong).decode()
    seen_informs = []

    def fake_fingerprint(data, inform='PEM'):
        seen_informs.append(inform)
        return 'AA' if data == der_right else 'BB'

    mas_profile.fingerprint_sha1 = fake_fingerprint

    # A DISTRIBUTION certificate matches when MAC_APP_DISTRIBUTION has
    # none (Xcode-created Apple Distribution identities may be either).
    calls = []
    mas_profile.request = cert_request({
        'MAC_APP_DISTRIBUTION': [cert('wrong', b64_wrong)],
        'DISTRIBUTION': [cert('right', b64_right)],
    }, calls)
    assert mas_profile.matching_certificate_id('tok') == 'right'
    queried = [ctype for _method, _path, ctype in calls]
    assert queried == ['MAC_APP_DISTRIBUTION', 'DISTRIBUTION'], queried
    assert 'MAC_APP_STORE' not in queried, queried
    assert seen_informs and all(inf == 'DER' for inf in seen_informs), seen_informs

    # A MAC_APP_DISTRIBUTION match returns without the second query.
    calls = []
    mas_profile.request = cert_request({
        'MAC_APP_DISTRIBUTION': [cert('mac-cert', b64_right)],
    }, calls)
    assert mas_profile.matching_certificate_id('tok') == 'mac-cert'
    assert len(calls) == 1, calls

    # No match anywhere still fails, naming the valid types.
    mas_profile.request = cert_request({}, [])
    try:
        mas_profile.matching_certificate_id('tok')
        raise AssertionError('no-match should raise SystemExit')
    except SystemExit as err:
        assert 'MAC_APP_DISTRIBUTION' in str(err), err

    # The profile lookup keeps MAC_APP_STORE (valid profileType), includes
    # bundleId and certificates, avoids invalid filter[bundleId], and
    # skips profiles belonging to a different bundle id.
    profile_calls = []

    def profile_request(method, path, tok, body=None):
        profile_calls.append((method, path, body))
        return {'data': [
            {
                'id': 'profile-wrong-bundle',
                'attributes': {
                    'profileState': 'ACTIVE',
                    'profileContent': base64.b64encode(b'wrong').decode(),
                },
                'relationships': {
                    'bundleId': {'data': {'id': 'bundle-other'}},
                    'certificates': {'data': [{'id': 'cert-1'}]},
                },
            },
            {
                'id': 'profile-1',
                'attributes': {
                    'profileState': 'ACTIVE',
                    'profileContent': base64.b64encode(b'profile-bytes').decode(),
                },
                'relationships': {
                    'bundleId': {'data': {'id': 'bundle-1'}},
                    'certificates': {'data': [{'id': 'cert-1'}]},
                },
            },
        ]}

    mas_profile.token = lambda: 'tok'
    mas_profile.macos_bundle_id = lambda tok: 'bundle-1'
    mas_profile.matching_certificate_id = lambda tok: 'cert-1'
    mas_profile.request = profile_request
    with tempfile.TemporaryDirectory() as directory:
        out = str(Path(directory) / 'PlanetRender360.provisionprofile')
        mas_profile.fetch_or_create_profile(out)
        assert Path(out).read_bytes() == b'profile-bytes'
    assert len(profile_calls) == 1, profile_calls
    query = urllib.parse.parse_qs(
        urllib.parse.urlparse(profile_calls[0][1]).query)
    assert query['filter[profileType]'] == ['MAC_APP_STORE'], query
    assert 'filter[bundleId]' not in query, query
    assert set(query['include'][0].split(',')) == {'bundleId', 'certificates'}, query

    # Creating a missing App Store version omits read-only appStoreState.
    version_calls = []

    def version_request(existing):
        def request(method, path, tok, body=None):
            version_calls.append((method, path, body))
            if path.startswith('/apps?'):
                return {'data': [{'id': 'app-1'}]}
            if '/appStoreVersions?' in path:
                return {'data': existing}
            return {'data': {'id': 'ver-1'}}
        return request

    mas_profile.request = version_request([])
    mas_profile.ensure_version('1.0.4')
    post_method, post_path, post_body = version_calls[-1]
    assert (post_method, post_path) == ('POST', '/appStoreVersions'), (post_method, post_path)
    attrs = post_body['data']['attributes']
    assert 'appStoreState' not in attrs, attrs
    assert attrs['platform'] == 'MAC_OS' and attrs['versionString'] == '1.0.4', attrs
    get_query = urllib.parse.parse_qs(
        urllib.parse.urlparse(version_calls[1][1]).query)
    assert get_query['filter[platform]'] == ['MAC_OS'], get_query
    assert 'filter[versionString]' not in get_query, get_query

    # An exact matching version is reused without posting.
    version_calls.clear()
    mas_profile.request = version_request([
        {'id': 'ver-match', 'attributes': {'versionString': '1.0.4', 'appStoreState': 'PREPARE_FOR_SUBMISSION'}},
    ])
    mas_profile.ensure_version('1.0.4')
    assert all(m == 'GET' for m, _p, _b in version_calls), version_calls

    # Another active macOS version prevents POST /appStoreVersions (ASC 409);
    # reuse it instead of failing the upload.
    version_calls.clear()
    mas_profile.request = version_request([
        {'id': 'ver-released', 'attributes': {'versionString': '1.0.2', 'appVersionState': 'READY_FOR_DISTRIBUTION'}},
        {'id': 'ver-active', 'attributes': {'versionString': '1.0.3', 'appVersionState': 'PREPARE_FOR_SUBMISSION'}},
    ])
    mas_profile.ensure_version('1.0.4')
    assert all(m == 'GET' for m, _p, _b in version_calls), version_calls

    # When only terminal versions exist, create the requested version.
    version_calls.clear()
    mas_profile.request = version_request([
        {'id': 'ver-released', 'attributes': {'versionString': '1.0.3', 'appStoreState': 'READY_FOR_SALE'}},
    ])
    mas_profile.ensure_version('1.0.4')
    assert version_calls[-1][:2] == ('POST', '/appStoreVersions'), version_calls

    print('MAS PROFILE OK: certificate types, DER decode, profile include/filter, version create/reuse')


if __name__ == '__main__':
    main()
