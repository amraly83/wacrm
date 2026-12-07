import base64, json, urllib.request

req = urllib.request.Request(
    "http://localhost:54321/auth/v1/signup",
    data=json.dumps({"email": "jwtcheck@test.local", "password": "password123"}).encode(),
    headers={"content-type": "application/json", "apikey": "x"},
    method="POST",
)
with urllib.request.urlopen(req) as r:
    body = json.loads(r.read())

tok = body.get("access_token", "")
print("token segments:", len(tok.split(".")))
payload = tok.split(".")[1]
payload += "=" * (-len(payload) % 4)
claims = json.loads(base64.urlsafe_b64decode(payload))
print(json.dumps(claims, indent=2))
