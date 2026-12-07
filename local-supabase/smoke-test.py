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
