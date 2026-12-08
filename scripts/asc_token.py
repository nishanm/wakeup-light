"""App Store Connect API token (ES256 JWT) from the key Codemagic's "Deficit ASC" integration puts in
APP_STORE_CONNECT_ISSUER_ID / APP_STORE_CONNECT_KEY_IDENTIFIER / APP_STORE_CONNECT_PRIVATE_KEY.
Never prints the key. Shared with the team's other apps."""
import os
import sys
import time

import jwt  # pyjwt[crypto], installed by the workflow

def load_key(raw: str) -> str:
    """The key as PEM text, whichever form the environment holds it in (never printed)."""
    if raw.startswith("@file:"):
        with open(os.path.expanduser(raw[6:]), encoding="utf-8") as f:
            raw = f.read()
    elif raw.startswith("@env:"):
        raw = os.environ.get(raw[5:], "")
    raw = raw.strip().replace("\\n", "\n")  # escaped newlines -> real ones
    if "BEGIN" not in raw:
        import base64
        try:
            raw = base64.b64decode(raw).decode("utf-8")
        except Exception:
            pass
    if "BEGIN" in raw and "\n" not in raw:  # one line: rebuild the PEM line breaks
        body = raw.split("-----")[2].strip().replace(" ", "")
        raw = ("-----BEGIN PRIVATE KEY-----\n" + "\n".join(body[i:i + 64] for i in range(0, len(body), 64))
               + "\n-----END PRIVATE KEY-----")
    print("key form:", "pem" if raw.startswith("-----BEGIN") else "unknown", f"({len(raw)} chars)")
    return raw


def token() -> str:
    issuer, key_id, key = (os.environ.get(k) for k in
                           ("APP_STORE_CONNECT_ISSUER_ID", "APP_STORE_CONNECT_KEY_IDENTIFIER", "APP_STORE_CONNECT_PRIVATE_KEY"))
    missing = [n for n, v in (("issuer", issuer), ("key id", key_id), ("private key", key)) if not v]
    if missing:
        sys.exit(f"App Store Connect credentials not in the environment: {', '.join(missing)}")
    now = int(time.time())
    return jwt.encode({"iss": issuer, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
                      load_key(key), algorithm="ES256", headers={"kid": key_id, "typ": "JWT"})
