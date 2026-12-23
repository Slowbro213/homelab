#!/usr/bin/env python3
"""Writes the Dedup demo's secrets into Vault, at secret/dedup/app. Prints none of them.

  vault_secrets.py init        make the random ones and the Vault token, once
  vault_secrets.py token       make a new Vault token, if the old one ran out
  vault_secrets.py set NAME    set one value, typed in or piped in
  vault_secrets.py bucket      type in the bucket's access key, which opens the lab
  vault_secrets.py list        show which ones are set

Reads VAULT_ROOT_TOKEN from .env in the repository's root, and reaches Vault over Tailscale.
"""
import getpass
import json
import pathlib
import secrets
import sys
import urllib.error
import urllib.request

VAULT = "https://vault-vault-tailscale.tail27527e.ts.net/v1/"
PATH = "secret/data/dedup/app"
STORE = "https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com"
BUCKET = "dedup-demo"

RANDOM = [
    "postgres_password", "platform_db_password", "registry_db_password", "neo4j_password",
    "nats_operator_password", "nats_service_password", "qdrant_api_key", "graph_auth_token",
    "registry_service_token", "fetch_lease_token", "api_key_pepper", "session_encryption_key",
    "email_index_pepper", "network_pepper",
]
GIVEN = [
    "azure_endpoint", "azure_key", "turnstile_site_key", "turnstile_secret_key",
    "store_endpoint", "store_bucket", "store_access_key", "store_secret_key",
]


def root_token():
    env = pathlib.Path(__file__).resolve().parents[2] / ".env"
    for line in env.read_text().splitlines():
        if line.startswith("VAULT_ROOT_TOKEN="):
            return line.split("=", 1)[1].strip("\"'")
    sys.exit("VAULT_ROOT_TOKEN is not in .env")


def call(method, path, body=None):
    request = urllib.request.Request(VAULT + path, method=method, data=json.dumps(body).encode() if body is not None else None)
    request.add_header("X-Vault-Token", root_token())
    with urllib.request.urlopen(request, timeout=20) as response:
        raw = response.read()
    return json.loads(raw) if raw else {}


def read():
    try:
        data = call("GET", PATH)["data"]
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return {}, 0
        raise
    return data["data"] or {}, data["metadata"]["version"]


def write(changes):
    values, version = read()
    # The version makes two writers fail instead of losing one's change.
    call("POST", PATH, {"options": {"cas": version}, "data": values | changes})
    print("Saved:", ", ".join(sorted(changes)))


def vault_token():
    return call("POST", "auth/token/create/dedup", {"display_name": "dedup"})["auth"]["client_token"]


def value(name):
    text = getpass.getpass(f"{name}: ") if sys.stdin.isatty() else sys.stdin.read()
    text = text.strip()
    if not text:
        sys.exit(f"{name} is empty; nothing was saved")
    return text


def main(command="", *names):
    if command == "init":
        if read()[1]:
            sys.exit("The secrets exist already; nothing was changed")
        # A letter first, because NATS reads a password of digits as a number.
        write({name: "d" + secrets.token_hex(24) for name in RANDOM} | {name: "" for name in GIVEN} | {"vault_token": vault_token()})
    elif command == "token":
        write({"vault_token": vault_token()})
    elif command == "set" and len(names) == 1 and names[0] in RANDOM + GIVEN:
        write({names[0]: value(names[0])})
    elif command == "bucket":
        write({"store_access_key": value("store_access_key"), "store_secret_key": value("store_secret_key"),
               "store_endpoint": STORE, "store_bucket": BUCKET})
    elif command == "list":
        values, _ = read()
        for name in sorted(values):
            print(f"{'set  ' if values[name] else 'empty'} {name}")
    else:
        sys.exit(__doc__)


main(*sys.argv[1:])
