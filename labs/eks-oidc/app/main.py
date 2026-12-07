"""Demo service: a small web UI that shows how credentials work, with no static secrets.

UI
  GET  /                -> the interactive page (JSON {pod, version} if the client does not accept HTML)
  GET  /static/*        -> app.js / app.css
API used by the page
  GET  /api/info        -> pod metadata, how the pod got its AWS credentials, and the deploy "receipt"
  POST /api/action/<n>  -> run one AWS call as this pod and report allowed / denied (needs X-Requested-With)
Plain endpoints (kept for curl)
  GET  /healthz         -> "ok" (liveness/readiness)
  GET  /s3              -> lists keys in S3_BUCKET using whatever AWS credentials the pod has
  GET  /s3/<key>        -> returns the content of that object (first MAX_BYTES bytes) as text/plain

Database (phase 7, only when DB_HOST is set): PostgreSQL on RDS with IAM database authentication. The app has
no database password. It signs a 15 minute login token with its pod role (rds-db:connect) and uses it as the
password over TLS. `python main.py init-db` is the one-shot Job that creates the IAM-enabled users and the table.

The page never shows secret values: not the Pod Identity token, not the temporary keys, not the database token.
"""
import functools
import json
import os
import re
import socket
import ssl
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

VERSION = os.environ.get("APP_VERSION", "dev")
BUCKET = os.environ.get("S3_BUCKET", "")
POD_NAMESPACE = os.environ.get("POD_NAMESPACE", "")
POD_SERVICE_ACCOUNT = os.environ.get("POD_SERVICE_ACCOUNT", "")
NODE_NAME = os.environ.get("NODE_NAME", "")
# Written by the deploy-app workflow as a ConfigMap (decoded OIDC claims, never the token itself).
DEPLOY_INFO_PATH = os.environ.get("DEPLOY_INFO_PATH", "/etc/deploy-info/info.json")

MAX_BYTES = 1024 * 1024  # never stream more than 1 MiB from S3 through this demo
MAX_DISPLAY = 16 * 1024  # the page shows at most this much of an object
MAX_BODY = 4096          # request body limit for POST /api/action/*
STATE_BUCKET_PREFIX = "aws-playground-tfstate-"  # another bucket in the account, used for the "blast radius" demo
# "28000" and "28P01" are PostgreSQL's SQLSTATEs for a refused login (invalid authorization / bad password).
DENIED_CODES = {"AccessDenied", "AccessDeniedException", "UnauthorizedOperation", "403", "28000", "28P01"}

# Demo database. Empty DB_HOST means the RDS demo is not deployed.
DB_HOST = os.environ.get("DB_HOST", "")
DB_PORT = int(os.environ.get("DB_PORT") or 5432)
DB_NAME = os.environ.get("DB_NAME", "demo")
DB_USER = os.environ.get("DB_USER", "app_iam")             # allowed by the pod role's rds-db:connect policy
DB_OTHER_USER = os.environ.get("DB_OTHER_USER", "other_iam")  # IAM-enabled, but NOT allowed by that policy
DB_SECRET_ARN = os.environ.get("DB_SECRET_ARN", "")        # init-db only: the RDS-managed admin secret
RDS_CA_BUNDLE = os.environ.get("RDS_CA_BUNDLE", os.path.join(os.path.dirname(os.path.abspath(__file__)), "rds-global-bundle.pem"))
DB_CONNECT_TIMEOUT = 8
IDENT_RE = re.compile(r"^[a-z_][a-z0-9_]{0,62}$")  # database identifiers we interpolate into SQL

HERE = os.path.dirname(os.path.abspath(__file__))
STATIC = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/static/app.js": ("app.js", "application/javascript; charset=utf-8"),
    "/static/app.css": ("app.css", "text/css; charset=utf-8"),
}


def _load_static():
    files = {}
    for url, (name, ctype) in STATIC.items():
        try:
            with open(os.path.join(HERE, "static", name), "rb") as fh:
                files[url] = (fh.read(), ctype)
        except OSError:
            pass
    return files


STATIC_FILES = _load_static()


@functools.lru_cache(maxsize=1)
def _session():
    import boto3  # imported lazily so / and /healthz never depend on AWS

    return boto3.session.Session()


def _client(name, region=None):
    return _session().client(name, region_name=region)


def list_bucket():
    resp = _client("s3").list_objects_v2(Bucket=BUCKET)
    return [o["Key"] for o in resp.get("Contents", [])]


def read_object(key):
    resp = _client("s3").get_object(Bucket=BUCKET, Key=key, Range=f"bytes=0-{MAX_BYTES - 1}")
    return resp["Body"].read()


# --------------------------------------------------------------------------- info


def credential_source():
    """Which mechanism supplies this pod's AWS credentials. Names and paths only, never values."""
    env = os.environ
    token_file = env.get("AWS_CONTAINER_AUTHORIZATION_TOKEN_FILE", "")
    info = {
        "container_credentials_uri": env.get("AWS_CONTAINER_CREDENTIALS_FULL_URI"),
        "container_token_file": token_file or None,
        "container_token_file_exists": bool(token_file) and os.path.exists(token_file),
        "irsa_token_file": env.get("AWS_WEB_IDENTITY_TOKEN_FILE"),
        "static_keys_in_env": "AWS_ACCESS_KEY_ID" in env or "AWS_SECRET_ACCESS_KEY" in env,
        "sdk_provider": None,
    }
    try:
        creds = _session().get_credentials()
        info["sdk_provider"] = creds.method if creds else None
    except Exception as exc:  # no boto3, or the provider failed: report it, do not crash the page
        info["sdk_provider_error"] = type(exc).__name__
    return info


def deploy_info():
    try:
        with open(DEPLOY_INFO_PATH, "rb") as fh:
            return json.loads(fh.read(65536))
    except (OSError, ValueError):
        return None


def info():
    return {
        "pod": socket.gethostname(),
        "node": NODE_NAME,
        "namespace": POD_NAMESPACE,
        "service_account": POD_SERVICE_ACCOUNT,
        "version": VERSION,
        "bucket": BUCKET,
        "credentials": credential_source(),
        "deploy": deploy_info(),
        "database": {
            "configured": bool(DB_HOST),
            "host": DB_HOST,
            "port": DB_PORT,
            "name": DB_NAME,
            "app_user": DB_USER,
            "other_user": DB_OTHER_USER,
        },
    }


# --------------------------------------------------------------------------- database


class NotConfigured(Exception):
    """The deployment has no database (DB_HOST is empty)."""


def _db_region(host):
    """The token must be signed for the database's own Region, which is part of its endpoint name."""
    m = re.search(r"\.([a-z]{2}(?:-[a-z]+)+-\d)\.rds\.amazonaws\.com$", host or "")
    return (m.group(1) if m else None) or os.environ.get("AWS_REGION") or os.environ.get("AWS_DEFAULT_REGION")


def db_token(user):
    """A SigV4-presigned URL, valid 15 minutes, that PostgreSQL accepts as the password for `user`.
    Signing is purely local (no AWS call). IAM is consulted later, by RDS, when the token is used."""
    if not DB_HOST:
        raise NotConfigured("DB_HOST is not set")
    return _client("rds", _db_region(DB_HOST)).generate_db_auth_token(DBHostname=DB_HOST, Port=DB_PORT, DBUsername=user)


def db_connect(user, password, host=None):
    """TLS-verified PostgreSQL connection (pure-Python pg8000). The RDS CA bundle is baked into the image."""
    import pg8000.native

    ctx = ssl.create_default_context(cafile=RDS_CA_BUNDLE)  # verifies the chain AND that the host name matches
    return pg8000.native.Connection(
        user, host=host or DB_HOST, port=DB_PORT, database=DB_NAME, password=password,
        ssl_context=ctx, timeout=DB_CONNECT_TIMEOUT,
    )


def _error_info(exc):
    """(code, message) for a boto error, a PostgreSQL error (pg8000 passes a dict of fields), or anything else."""
    err = getattr(exc, "response", {}).get("Error", {})
    if err:
        return err.get("Code") or type(exc).__name__, err.get("Message") or str(exc)
    if exc.args and isinstance(exc.args[0], dict):  # pg8000.exceptions.DatabaseError
        fields = exc.args[0]
        return fields.get("C") or type(exc).__name__, fields.get("M") or str(exc)
    return type(exc).__name__, str(exc)


# ------------------------------------------------------------------------ actions
# Each action returns the data to show. Errors are raised and classified in run_action().


def act_whoami(_body):
    ident = _client("sts").get_caller_identity()
    arn = ident["Arn"]
    out = {"Account": ident["Account"], "Arn": arn, "UserId": ident["UserId"]}
    parts = arn.split(":", 5)[-1].split("/")  # assumed-role/<role>/<session>
    if len(parts) >= 3 and parts[0] == "assumed-role":
        out["role"], out["session"] = parts[1], parts[2]
    return out


def act_list(_body):
    resp = _client("s3").list_objects_v2(Bucket=BUCKET)
    return {"bucket": BUCKET, "objects": [{"key": o["Key"], "size": o["Size"]} for o in resp.get("Contents", [])]}


def act_read(body):
    key = body.get("key") or "hello.txt"
    if not isinstance(key, str) or len(key) > 1024:
        raise ValueError("bad key")
    data = read_object(key)
    return {
        "bucket": BUCKET,
        "key": key,
        "content": data[:MAX_DISPLAY].decode("utf-8", errors="replace"),
        "truncated": len(data) > MAX_DISPLAY,
    }


def act_list_buckets(_body):
    names = [b["Name"] for b in _client("s3").list_buckets().get("Buckets", [])]
    return {"buckets": names}


def act_put(_body):
    _client("s3").put_object(Bucket=BUCKET, Key="written-by-the-demo.txt", Body=b"the pod should not be able to write\n")
    return {"wrote": "written-by-the-demo.txt"}


def act_other_bucket(_body):
    account = _client("sts").get_caller_identity()["Account"]
    bucket = STATE_BUCKET_PREFIX + account
    resp = _client("s3").list_objects_v2(Bucket=bucket, MaxKeys=1)
    return {"bucket": bucket, "objects": [o["Key"] for o in resp.get("Contents", [])]}


def act_db_token(_body):
    """Sign a login token and describe it. The signature and the session token are NOT returned."""
    token = db_token(DB_USER)
    base, _, query = token.partition("?")
    q = {k: v[0] for k, v in parse_qs(query).items()}
    credential = q.get("X-Amz-Credential", "")
    return {
        "endpoint": base,
        "database_user": q.get("DBUser"),
        "action": q.get("Action"),
        "algorithm": q.get("X-Amz-Algorithm"),
        "signed_at": q.get("X-Amz-Date"),
        "valid_seconds": int(q["X-Amz-Expires"]) if q.get("X-Amz-Expires", "").isdigit() else None,
        "credential_scope": credential.split("/", 1)[1] if "/" in credential else None,  # date/region/service, no key id
        "token_length_chars": len(token),
        "hidden": ["X-Amz-Signature", "X-Amz-Security-Token", "access key id"],
    }


def act_db_query(_body):
    conn = db_connect(DB_USER, db_token(DB_USER))
    try:
        row = conn.run(
            "SELECT current_user, current_database(), version(), "
            "(SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()), "
            "pg_has_role(current_user, 'rds_iam', 'member'), CAST(inet_server_addr() AS text)"
        )[0]
    finally:
        conn.close()
    return {
        "connected_as": row[0],
        "database": row[1],
        "server": row[2].split(" on ")[0],
        "tls": row[3],
        "member_of_rds_iam": row[4],
        "server_ip": row[5],
        "password_used": "no: the password was the signed token",
    }


def act_db_write(_body):
    conn = db_connect(DB_USER, db_token(DB_USER))
    try:
        new_id = conn.run("INSERT INTO visits (pod) VALUES (:pod) RETURNING id", pod=socket.gethostname())[0][0]
        rows = conn.run("SELECT id, pod, CAST(at AS text) FROM visits ORDER BY id DESC LIMIT 5")
        total = conn.run("SELECT count(*) FROM visits")[0][0]
    finally:
        conn.close()
    return {
        "inserted_id": new_id,
        "by_pod": socket.gethostname(),
        "total_rows": total,
        "latest": [{"id": r[0], "pod": r[1], "at": r[2]} for r in rows],
    }


def act_db_other_user(_body):
    # Signing succeeds for ANY user name: the check happens when RDS asks IAM about rds-db:connect.
    conn = db_connect(DB_OTHER_USER, db_token(DB_OTHER_USER))
    conn.close()
    return {"connected_as": DB_OTHER_USER}


def act_db_password(_body):
    conn = db_connect(DB_USER, "a-password-guess")
    conn.close()
    return {"connected_as": DB_USER}


# name -> (function, the API call it makes, what the role's policy says should happen)
ACTIONS = {
    "whoami": (act_whoami, "sts:GetCallerIdentity", "allowed"),
    "list": (act_list, "s3:ListBucket on the demo bucket", "allowed"),
    "read": (act_read, "s3:GetObject on the demo bucket", "allowed"),
    "list-buckets": (act_list_buckets, "s3:ListAllMyBuckets", "denied"),
    "put": (act_put, "s3:PutObject on the demo bucket", "denied"),
    "other-bucket": (act_other_bucket, "s3:ListBucket on the Terraform state bucket", "denied"),
    "db-token": (act_db_token, "sign an RDS IAM login token (local, no AWS call)", "allowed"),
    "db-query": (act_db_query, "PostgreSQL login as app_iam with the token (rds-db:connect)", "allowed"),
    "db-write": (act_db_write, "INSERT and SELECT on demo.visits as app_iam", "allowed"),
    "db-other-user": (act_db_other_user, "PostgreSQL login as other_iam with a token (rds-db:connect)", "denied"),
    "db-password": (act_db_password, "PostgreSQL login as app_iam with a guessed password", "denied"),
}


NEEDS_BUCKET = {"list", "read", "put"}
NEEDS_DB = {"db-token", "db-query", "db-write", "db-other-user", "db-password"}


def run_action(name, body):
    fn, call, expect = ACTIONS[name]
    started = time.monotonic()
    result = {"action": name, "call": call, "expect": expect}
    if name in NEEDS_BUCKET and not BUCKET:
        result.update(outcome="error", error="S3_BUCKET not set", message="Set the S3_BUCKET env var (deploy-app does this).")
        return result
    if name in NEEDS_DB and not DB_HOST:
        result.update(outcome="error", error="DB_HOST not set", message=(
            "No demo database. Set the repo variable ENABLE_RDS_DEMO=true, re-run terraform-apply, then deploy-app."))
        return result
    try:
        result.update(outcome="allowed", data=fn(body))
    except Exception as exc:
        code, message = _error_info(exc)
        result.update(outcome="denied" if code in DENIED_CODES else "error", error=code, message=message)
    result["ms"] = round((time.monotonic() - started) * 1000)
    return result


# ------------------------------------------------------------------------ init-db (one-shot Job)


def init_db():
    """Create the IAM-enabled database users and the demo table, as the RDS admin. Idempotent.
    The admin password comes from the RDS-managed secret via this Job's own Pod Identity role and is never printed."""
    for ident in (DB_USER, DB_OTHER_USER, DB_NAME):
        if not IDENT_RE.match(ident):
            print(f"refusing unsafe identifier {ident!r}", file=sys.stderr)
            return 2
    if not (DB_HOST and DB_SECRET_ARN):
        print("DB_HOST and DB_SECRET_ARN are required", file=sys.stderr)
        return 2
    secret = json.loads(_client("secretsmanager", DB_SECRET_ARN.split(":")[3]).get_secret_value(SecretId=DB_SECRET_ARN)["SecretString"])
    print(f"read the admin secret (user {secret['username']}); connecting to {DB_HOST} over TLS")
    conn = db_connect(secret["username"], secret["password"])
    try:
        for user in (DB_USER, DB_OTHER_USER):
            if not conn.run("SELECT 1 FROM pg_roles WHERE rolname = :r", r=user):
                conn.run(f'CREATE ROLE "{user}" LOGIN')  # no password at all
            conn.run(f'GRANT rds_iam TO "{user}"')  # from now on this user can only log in with an IAM token
            conn.run(f'GRANT CONNECT ON DATABASE "{DB_NAME}" TO "{user}"')
            print(f"user {user}: IAM authentication only")
        conn.run(
            "CREATE TABLE IF NOT EXISTS visits ("
            "id bigserial PRIMARY KEY, pod text NOT NULL, at timestamptz NOT NULL DEFAULT now())"
        )
        conn.run(f'GRANT SELECT, INSERT ON visits TO "{DB_USER}"')
        conn.run(f'GRANT USAGE ON SEQUENCE visits_id_seq TO "{DB_USER}"')
        print(f"table visits ready: {DB_USER} may SELECT and INSERT; {DB_OTHER_USER} has no table rights")
    finally:
        conn.close()
    print("init-db done")
    return 0


# ------------------------------------------------------------------------ server


class Handler(BaseHTTPRequestHandler):
    # Drop connections that send nothing (browsers open idle "preconnect" sockets) so they cannot pin a thread.
    timeout = 15

    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "no-store")
        if ctype.startswith("text/html"):
            # Everything the page loads comes from this origin; no inline script, no framing.
            self.send_header("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _aws_error(self, exc):
        """Show the AWS error: it is the lesson. Map the common ones to sensible status codes."""
        code = getattr(exc, "response", {}).get("Error", {}).get("Code", type(exc).__name__)
        status = {"NoSuchKey": 404, "NoSuchBucket": 404, "AccessDenied": 403, "InvalidRange": 200}.get(code, 500)
        if code == "InvalidRange":  # empty object: a Range request on 0 bytes is not satisfiable
            return self._send(200, b"", "text/plain; charset=utf-8")
        return self._send(status, json.dumps({"error": code, "detail": str(exc)}))

    def do_GET(self):
        path = urlsplit(self.path).path

        if path == "/healthz":
            return self._send(200, "ok", "text/plain")

        if path == "/api/info":
            return self._send(200, json.dumps(info()))

        if path == "/" and "text/html" not in self.headers.get("Accept", ""):
            return self._send(200, json.dumps({"pod": socket.gethostname(), "version": VERSION}))

        if path in STATIC_FILES:
            body, ctype = STATIC_FILES[path]
            return self._send(200, body, ctype)

        if path == "/s3":
            if not BUCKET:
                return self._send(400, json.dumps({"error": "S3_BUCKET not set"}))
            try:
                return self._send(200, json.dumps({"bucket": BUCKET, "keys": list_bucket()}))
            except Exception as exc:
                return self._aws_error(exc)

        if path.startswith("/s3/"):
            if not BUCKET:
                return self._send(400, json.dumps({"error": "S3_BUCKET not set"}))
            key = unquote(path[len("/s3/"):])
            if not key:
                return self._send(400, json.dumps({"error": "missing object key"}))
            try:
                return self._send(200, read_object(key), "text/plain; charset=utf-8")
            except Exception as exc:
                return self._aws_error(exc)

        return self._send(404, json.dumps({"error": "not found"}))

    def do_POST(self):
        path = urlsplit(self.path).path
        if not path.startswith("/api/action/"):
            return self._send(404, json.dumps({"error": "not found"}))
        # A custom header cannot be sent cross-origin without a CORS preflight, which this server
        # never grants, so a random web page cannot make your browser trigger these calls.
        if self.headers.get("X-Requested-With") != "demo":
            return self._send(403, json.dumps({"error": "missing X-Requested-With header"}))
        name = path[len("/api/action/"):]
        if name not in ACTIONS:
            return self._send(404, json.dumps({"error": "unknown action"}))
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = -1
        if not 0 <= length <= MAX_BODY:
            return self._send(413, json.dumps({"error": "body too large"}))
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self._send(400, json.dumps({"error": "invalid JSON"}))
        if not isinstance(body, dict):
            return self._send(400, json.dumps({"error": "body must be a JSON object"}))
        return self._send(200, json.dumps(run_action(name, body)))


if __name__ == "__main__":
    if sys.argv[1:] == ["init-db"]:
        sys.exit(init_db())
    ThreadingHTTPServer(("", 8080), Handler).serve_forever()
