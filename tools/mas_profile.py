#!/usr/bin/env python3
"""Fetch or create the Mac App Store provisioning profile for the
Planet Render 360 bundle id, matched to the Apple Distribution
certificate in the local keychain.

Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (the .p8 file).
Optional: MAS_BUNDLE_ID (default com.petrituononen.planetrender360).

Usage:
  mas_profile.py <output.provisionprofile>
      Prints the output path on stdout; progress goes to stderr.
  mas_profile.py --ensure-version LOOKS_UP
      Ensures a macOS App Store version exists for the bundle id and
      prints its id. LOOKS_UP is the marketing version, e.g. 1.0.3.
"""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
BUNDLE_ID = os.environ.get("MAS_BUNDLE_ID", "com.petrituononen.planetrender360")


def log(msg):
    print(msg, file=sys.stderr)


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw_es256(der):
    # OpenSSL returns a DER ECDSA-Sig-Value; JOSE ES256 wants raw R||S.
    assert der[0] == 0x30
    i = 1
    seq_len = der[i]
    i += 1
    if seq_len & 0x80:
        i += seq_len & 0x7F
    parts = []
    for _ in range(2):
        assert der[i] == 0x02
        ln = der[i + 1]
        i += 2
        value = der[i:i + ln].lstrip(b"\x00") or b"\x00"
        i += ln
        parts.append(value.rjust(32, b"\x00"))
    return parts[0] + parts[1]


def mint_jwt(key_id, issuer, key_path):
    now = int(time.time())
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {"iss": issuer, "iat": now, "exp": now + 1200,
               "aud": "appstoreconnect-v1"}
    signing = ".".join([
        b64url(json.dumps(header, separators=(",", ":")).encode()),
        b64url(json.dumps(payload, separators=(",", ":")).encode()),
    ])
    der = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", key_path],
        input=signing.encode(), capture_output=True, check=True).stdout
    return signing + "." + b64url(der_to_raw_es256(der))


def request(method, path, token, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(
        API + path, data=data, method=method,
        headers={"Authorization": "Bearer " + token,
                 "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as err:
        detail = err.read().decode(errors="replace")
        raise SystemExit(f"ASC API {method} {path} failed with HTTP "
                         f"{err.code}: {detail}")


def token():
    return mint_jwt(os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"],
                    os.environ["ASC_KEY_PATH"])


def local_identity_name():
    out = subprocess.run(
        ["security", "find-identity", "-v", "-p", "codesigning"],
        capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        if "Apple Distribution:" in line:
            return line.split('"')[1]
    raise SystemExit("No Apple Distribution identity in the keychain; "
                     "create one in Xcode for this team first.")


def fingerprint_sha1(data, inform="PEM"):
    cmd = ["openssl", "x509", "-fingerprint", "-sha1", "-noout"]
    if inform != "PEM":
        cmd[2:2] = ["-inform", inform]
    out = subprocess.run(
        cmd, input=data, capture_output=True, check=True).stdout.decode()
    return out.strip().split("=", 1)[1].replace(":", "").upper()


def local_fingerprint(name):
    pem = subprocess.run(["security", "find-certificate", "-c", name, "-p"],
                         capture_output=True, check=True).stdout
    return fingerprint_sha1(pem)


def macos_bundle_id(tok):
    q = urllib.parse.urlencode(
        {"filter[identifier]": BUNDLE_ID, "filter[platform]": "MAC_OS",
         "limit": 10})
    data = request("GET", f"/bundleIds?{q}", tok).get("data", [])
    if data:
        return data[0]["id"]
    created = request("POST", "/bundleIds", tok, {"data": {
        "type": "bundleIds",
        "attributes": {"identifier": BUNDLE_ID,
                       "name": "Planet Render 360",
                       "platform": "MAC_OS"}}})
    log(f"Created MAC_OS bundle id for {BUNDLE_ID}")
    return created["data"]["id"]


def matching_certificate_id(tok):
    name = local_identity_name()
    want = local_fingerprint(name)
    # MAC_APP_STORE is a profile type, not a certificate type: the ASC
    # API rejects it here. An "Apple Distribution" identity from Xcode
    # may register as either MAC_APP_DISTRIBUTION or DISTRIBUTION, so
    # check both (as fastlane does for MAC_APP_STORE profiles) and
    # match by SHA1 fingerprint.
    for cert_type in ("MAC_APP_DISTRIBUTION", "DISTRIBUTION"):
        q = urllib.parse.urlencode(
            {"filter[certificateType]": cert_type, "limit": 200})
        for cert in request("GET", f"/certificates?{q}", tok).get("data", []):
            content = cert["attributes"].get("certificateContent")
            if content and fingerprint_sha1(
                    base64.b64decode(content), inform="DER") == want:
                return cert["id"]
    raise SystemExit(
        f"No MAC_APP_DISTRIBUTION/DISTRIBUTION certificate in App "
        f"Store Connect matches the keychain identity '{name}' "
        f"(SHA1 {want}); create that certificate in Xcode or the "
        "developer portal first.")


def fetch_or_create_profile(out_path):
    tok = token()
    bundle = macos_bundle_id(tok)
    cert_id = matching_certificate_id(tok)
    # /v1/profiles does not accept filter[bundleId] and omits
    # relationships unless included; fetch MAC_APP_STORE profiles with
    # bundleId and certificates included, then match both locally.
    q = urllib.parse.urlencode(
        {"filter[profileType]": "MAC_APP_STORE",
         "include": "bundleId,certificates", "limit": 200})
    profiles = request("GET", f"/profiles?{q}", tok).get("data", [])

    def usable(profile):
        attrs = profile["attributes"]
        rels = profile.get("relationships", {})
        bundle_rel = rels.get("bundleId", {}).get("data") or {}
        certs_rel = rels.get("certificates", {}).get("data") or []
        return (attrs.get("profileState") == "ACTIVE"
                and attrs.get("profileContent")
                and bundle_rel.get("id") == bundle
                and any(r["id"] == cert_id for r in certs_rel))

    profile = next((p for p in profiles if usable(p)), None)
    if profile is None:
        profile = request("POST", "/profiles", tok, {"data": {
            "type": "profiles",
            "attributes": {"name": "PlanetRender360 Mac App Store",
                           "profileType": "MAC_APP_STORE"},
            "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": bundle}},
                "certificates": {"data": [
                    {"type": "certificates", "id": cert_id}]}}}})["data"]
        log(f"Created profile {profile['id']}")
    else:
        log(f"Reusing profile {profile['id']}")
    content = base64.b64decode(profile["attributes"]["profileContent"])
    directory = os.path.dirname(os.path.abspath(out_path))
    os.makedirs(directory, exist_ok=True)
    with open(out_path, "wb") as fh:
        fh.write(content)
    print(out_path)


TERMINAL_VERSION_STATES = {
    "READY_FOR_SALE",
    "READY_FOR_DISTRIBUTION",
    "REMOVED_FROM_SALE",
    "DEVELOPER_REMOVED_FROM_SALE",
    "REPLACED_WITH_NEW_VERSION",
}


def ensure_version(version):
    tok = token()
    q = urllib.parse.urlencode({"filter[bundleId]": BUNDLE_ID, "limit": 10})
    apps = request("GET", f"/apps?{q}", tok).get("data", [])
    if not apps:
        raise SystemExit(
            f"No App Store Connect app record for {BUNDLE_ID}; create "
            "the app record first.")
    app_id = apps[0]["id"]
    q = urllib.parse.urlencode({"filter[platform]": "MAC_OS", "limit": 200})
    versions = request(
        "GET", f"/apps/{app_id}/appStoreVersions?{q}", tok).get("data", [])
    for existing in versions:
        if existing.get("attributes", {}).get("versionString") == version:
            print(existing["id"])
            return
    # App Store Connect allows only one editable/in-progress version per
    # platform and rejects POST /appStoreVersions with 409 while another
    # exists. Reuse it so the build upload can still proceed.
    for existing in versions:
        attrs = existing.get("attributes", {})
        state = attrs.get("appVersionState") or attrs.get("appStoreState") or ""
        if state and state not in TERMINAL_VERSION_STATES:
            log(f"Reusing existing macOS version {attrs.get('versionString')} "
                f"({existing['id']}, state={state}) instead of creating "
                f"{version}")
            print(existing["id"])
            return
    created = request("POST", "/appStoreVersions", tok, {"data": {
        "type": "appStoreVersions",
        "attributes": {"platform": "MAC_OS", "versionString": version},
        "relationships": {
            "app": {"data": {"type": "apps", "id": app_id}}}}})
    log(f"Created macOS version {version} ({created['data']['id']})")
    print(created["data"]["id"])


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "--ensure-version":
        ensure_version(sys.argv[2])
    elif len(sys.argv) == 2:
        fetch_or_create_profile(sys.argv[1])
    else:
        raise SystemExit(__doc__)
