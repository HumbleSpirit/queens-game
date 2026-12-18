"""SSO via OAuth2 / OpenID Connect (Google, Microsoft) — desktop flow.

Implements the standard authorization-code flow with PKCE and a loopback
redirect (http://127.0.0.1:<port>/callback), which is the flow Google and
Microsoft recommend for installed/desktop apps.  Only the stdlib is used.

Honest status: this is a working skeleton, not a turnkey login.  To use it
for real you must register your own OAuth client with the provider and
provide its client id (and, for Microsoft, tenant) via environment:

    QUEENS_GOOGLE_CLIENT_ID=...apps.googleusercontent.com
    QUEENS_MICROSOFT_CLIENT_ID=...
    QUEENS_MICROSOFT_TENANT=common        (optional)

Desktop clients from Google need no client secret with PKCE.  Before
shipping you should also verify the id_token signature against the
provider JWKS (or send it to the backend and verify there — recommended);
here we only decode the payload to read sub/name for the local profile.
"""
from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
import threading
import urllib.parse
import urllib.request
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer

PROVIDERS = {
    "google": {
        "auth_url": "https://accounts.google.com/o/oauth2/v2/auth",
        "token_url": "https://oauth2.googleapis.com/token",
        "client_id_env": "QUEENS_GOOGLE_CLIENT_ID",
        "scope": "openid profile email",
    },
    "microsoft": {
        # {tenant} is filled from QUEENS_MICROSOFT_TENANT (default "common").
        "auth_url": "https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize",
        "token_url": "https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token",
        "client_id_env": "QUEENS_MICROSOFT_CLIENT_ID",
        "scope": "openid profile email",
    },
}


class SSOError(RuntimeError):
    pass


def provider_config(name: str) -> dict:
    if name not in PROVIDERS:
        raise SSOError(f"unknown provider {name!r}")
    cfg = dict(PROVIDERS[name])
    tenant = os.environ.get("QUEENS_MICROSOFT_TENANT", "common")
    cfg["auth_url"] = cfg["auth_url"].format(tenant=tenant)
    cfg["token_url"] = cfg["token_url"].format(tenant=tenant)
    cfg["client_id"] = os.environ.get(cfg["client_id_env"], "")
    return cfg


def is_configured(name: str) -> bool:
    return bool(provider_config(name)["client_id"])


def _b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def decode_id_token_payload(id_token: str) -> dict:
    """Decode (NOT verify) the JWT payload. Verify before trusting in prod."""
    parts = id_token.split(".")
    if len(parts) != 3:
        raise SSOError("malformed id_token")
    payload = parts[1] + "=" * (-len(parts[1]) % 4)
    return json.loads(base64.urlsafe_b64decode(payload))


def login(name: str, timeout: float = 180.0) -> dict:
    """Run the browser login; returns {subject, display_name, tokens}."""
    cfg = provider_config(name)
    if not cfg["client_id"]:
        raise SSOError(
            f"{cfg['client_id_env']} is not set. Register an OAuth desktop "
            f"client with {name} and export its client id first "
            f"(see README, 'SSO setup').")

    verifier = _b64url(secrets.token_bytes(32))
    challenge = _b64url(hashlib.sha256(verifier.encode()).digest())
    state = secrets.token_urlsafe(16)
    result: dict = {}

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):  # noqa: N802 - stdlib name
            query = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            result.update({k: v[0] for k, v in query.items()})
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"<h2>Queens: login received, "
                             b"you can close this tab.</h2>")

        def log_message(self, *args):  # keep the console clean
            pass

    server = HTTPServer(("127.0.0.1", 0), Handler)  # ephemeral loopback port
    port = server.server_address[1]
    redirect_uri = f"http://127.0.0.1:{port}/callback"
    params = {
        "client_id": cfg["client_id"],
        "response_type": "code",
        "redirect_uri": redirect_uri,
        "scope": cfg["scope"],
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    }
    thread = threading.Thread(target=server.handle_request, daemon=True)
    thread.start()
    webbrowser.open(cfg["auth_url"] + "?" + urllib.parse.urlencode(params))
    thread.join(timeout)
    server.server_close()
    if result.get("state") != state or "code" not in result:
        raise SSOError(f"login failed or timed out: {result.get('error', 'no code')}")

    body = urllib.parse.urlencode({
        "client_id": cfg["client_id"],
        "grant_type": "authorization_code",
        "code": result["code"],
        "redirect_uri": redirect_uri,
        "code_verifier": verifier,
    }).encode()
    req = urllib.request.Request(
        cfg["token_url"], data=body,
        headers={"Content-Type": "application/x-www-form-urlencoded"})
    with urllib.request.urlopen(req, timeout=30) as resp:  # noqa: S310
        tokens = json.loads(resp.read())
    claims = decode_id_token_payload(tokens["id_token"])
    return {
        "subject": claims.get("sub", ""),
        "display_name": claims.get("name") or claims.get("email") or "",
        "tokens": {k: tokens.get(k) for k in
                   ("access_token", "id_token", "refresh_token", "expires_in")},
    }
