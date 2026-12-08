"""App Store signing for Wake-Up Light on the team's SHARED Apple Distribution certificate (shared by all the
team's apps; Codemagic installs it from its code signing identities by reference).

For the app's bundle ID this makes sure the bundle ID exists and has an
active App Store profile that includes the shared certificate, creates one if not, and installs it where
`xcode-project use-profiles` looks. Uses the App Store Connect API key the Codemagic integration provides.

  python3 scripts/signing.py           install the profile for the build
  python3 scripts/signing.py --revoke <id>   revoke a certificate (by resource id) after checking it is not the shared one

Shared with the team's other apps; keep the copies in step.
"""
import base64
import json
import os
import pathlib
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(__file__))
from asc_token import token  # noqa: E402

SHARED_CERT = os.environ.get("SHARED_CERT_ID", "RWXVZFD27B")  # Apple Distribution, Codemagic ref deficit_distribution
BUNDLES = [("com.mahblife.wakeuplight", "Wake Up Light")]  # name: letters and spaces only
# Entitlements the profile must carry. A profile made before a capability was granted lacks it, and signing then
# fails; such a profile is deleted and made again.
REQUIRED: list[bytes] = []  # no special entitlements
PROFILE_DIR = pathlib.Path.home() / "Library/MobileDevice/Provisioning Profiles"
API = "https://api.appstoreconnect.apple.com"


def call(method: str, path: str, tok: str, body=None) -> dict:
    req = urllib.request.Request(API + path, method=method, data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
    except urllib.error.HTTPError as e:
        sys.exit(f"{method} {path} -> HTTP {e.code}: {e.read().decode()[:400]}")
    return json.loads(raw) if raw else {}


def bundle_id(identifier: str, name: str, tok: str) -> str:
    found = call("GET", f"/v1/bundleIds?filter[identifier]={identifier}&limit=10", tok)["data"]
    exact = [b for b in found if b["attributes"]["identifier"] == identifier]
    if exact:
        return exact[0]["id"]
    made = call("POST", "/v1/bundleIds", tok, {"data": {"type": "bundleIds", "attributes": {
        "identifier": identifier, "name": name, "platform": "IOS"}}})
    print(f"created bundle ID {identifier}")
    return made["data"]["id"]


def profile_for(bid: str, identifier: str, name: str, tok: str) -> dict:
    profiles = call("GET", f"/v1/bundleIds/{bid}/profiles?limit=50", tok)["data"]
    for p in profiles:
        a = p["attributes"]
        if a.get("profileType") != "IOS_APP_STORE":
            continue
        if a.get("profileState") != "ACTIVE":
            # Apple invalidates profiles when the App ID's capabilities change; a leftover one blocks a new
            # profile with the same name (HTTP 409), so clear it out.
            print(f"{identifier}: deleting {a.get('profileState')} profile {p['id']} ({a.get('name')})")
            call("DELETE", f"/v1/profiles/{p['id']}", tok)
            continue
        certs = [c["id"] for c in call("GET", f"/v1/profiles/{p['id']}/certificates", tok)["data"]]
        if SHARED_CERT in certs:
            content = base64.b64decode(a["profileContent"])
            missing = [e.decode() for e in REQUIRED if e not in content]
            if missing:
                print(f"{identifier}: profile {p['id']} lacks {', '.join(missing)}; deleting it to make a new one")
                call("DELETE", f"/v1/profiles/{p['id']}", tok)
                continue
            print(f"{identifier}: using profile {p['id']} ({a.get('name')})")
            return p
    made = call("POST", "/v1/profiles", tok, {"data": {
        "type": "profiles",
        "attributes": {"name": f"{name} App Store shared", "profileType": "IOS_APP_STORE"},
        "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": bid}},
            "certificates": {"data": [{"type": "certificates", "id": SHARED_CERT}]},
        },
    }})
    print(f"{identifier}: created profile {made['data']['id']} on the shared certificate")
    content = base64.b64decode(made["data"]["attributes"]["profileContent"])
    missing = [e.decode() for e in REQUIRED if e not in content]
    if missing:
        sys.exit(f"{identifier}: Apple issued profile {made['data']['id']} without {', '.join(missing)}; "
                 "turn the capability on for the App ID (Identifiers > Capabilities) and rebuild")
    return made["data"]


def install() -> None:
    tok = token()
    PROFILE_DIR.mkdir(parents=True, exist_ok=True)
    for identifier, name in BUNDLES:
        p = profile_for(bundle_id(identifier, name, tok), identifier, name, tok)
        content = base64.b64decode(p["attributes"]["profileContent"])
        path = PROFILE_DIR / f"{p['attributes'].get('uuid') or p['id']}.mobileprovision"
        path.write_bytes(content)
        print(f"  installed {path.name}")


def revoke(cert_id: str) -> None:
    if cert_id == SHARED_CERT:
        sys.exit("refusing to revoke the shared certificate")
    tok = token()
    c = call("GET", f"/v1/certificates/{cert_id}", tok)["data"]["attributes"]
    print(f"revoking {cert_id}: {c.get('name')} {c.get('certificateType')} expires {c.get('expirationDate')}")
    call("DELETE", f"/v1/certificates/{cert_id}", tok)
    print("revoked")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--revoke":
        revoke(sys.argv[2])
    else:
        install()
