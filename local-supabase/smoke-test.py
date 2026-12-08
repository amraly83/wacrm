import json
import secrets
import sys
import urllib.error
import urllib.request

BASE = "http://localhost:54321"

def post(path, payload):
    req = urllib.request.Request(
        BASE + path,
        data=json.dumps(payload).encode(),
        headers={"content-type": "application/json", "apikey": "x"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")

def get(path, token):
    req = urllib.request.Request(
        BASE + path,
        headers={"authorization": f"Bearer {token}", "apikey": "x"},
    )
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")

def preflight(path, method, headers):
    req = urllib.request.Request(
        BASE + path,
        headers={
            "origin": "http://localhost:3000",
            "access-control-request-method": method,
            "access-control-request-headers": headers,
        },
        method="OPTIONS",
    )
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, r.headers.get("access-control-allow-origin")
    except urllib.error.HTTPError as e:
        return e.code, e.headers.get("access-control-allow-origin")


# A browser cannot sign up without this: GoTrue answers OPTIONS itself with
# a bare 204 and no allow-origin, so the proxy has to supply the CORS
# headers. Without them supabase-js reports "Failed to fetch".
st, origin = preflight(
    "/auth/v1/signup", "POST", "authorization,x-client-info,apikey,content-type"
)
print("preflight:", st, origin)
if st != 204 or not origin:
    print("  missing CORS headers: the proxy is not answering preflight")
    sys.exit(1)

email = f"e2e-{secrets.token_hex(4)}@test.local"
st, body = post("/auth/v1/signup", {"email": email, "password": "password123"})
print("signup:", st)
token = body.get("access_token")
if not token:
    print("  no token:", json.dumps(body)[:200])
    sys.exit(1)

st, rows = get("/rest/v1/profiles?select=id,email,account_role", token)
print("profiles:", st, json.dumps(rows)[:200])

st, accts = get("/rest/v1/accounts?select=id,name", token)
print("accounts:", st, json.dumps(accts)[:200])
