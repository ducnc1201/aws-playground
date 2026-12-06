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

The page never shows secret values: not the Pod Identity token, not the temporary keys.
"""
import functools
import json
import os
import socket
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlsplit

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
DENIED_CODES = {"AccessDenied", "AccessDeniedException", "UnauthorizedOperation", "403"}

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


def _client(name):
    return _session().client(name)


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
    }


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


# name -> (function, the AWS API call it makes, what the role's policy says should happen)
ACTIONS = {
    "whoami": (act_whoami, "sts:GetCallerIdentity", "allowed"),
    "list": (act_list, "s3:ListBucket on the demo bucket", "allowed"),
    "read": (act_read, "s3:GetObject on the demo bucket", "allowed"),
    "list-buckets": (act_list_buckets, "s3:ListAllMyBuckets", "denied"),
    "put": (act_put, "s3:PutObject on the demo bucket", "denied"),
    "other-bucket": (act_other_bucket, "s3:ListBucket on the Terraform state bucket", "denied"),
}


NEEDS_BUCKET = {"list", "read", "put"}


def run_action(name, body):
    fn, call, expect = ACTIONS[name]
    started = time.monotonic()
    result = {"action": name, "call": call, "expect": expect}
    if name in NEEDS_BUCKET and not BUCKET:
        result.update(outcome="error", error="S3_BUCKET not set", message="Set the S3_BUCKET env var (deploy-app does this).")
        return result
    try:
        result.update(outcome="allowed", data=fn(body))
    except Exception as exc:
        err = getattr(exc, "response", {}).get("Error", {})
        code = err.get("Code") or type(exc).__name__
        result.update(
            outcome="denied" if code in DENIED_CODES else "error",
            error=code,
            message=err.get("Message") or str(exc),
        )
    result["ms"] = round((time.monotonic() - started) * 1000)
    return result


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
    ThreadingHTTPServer(("", 8080), Handler).serve_forever()
