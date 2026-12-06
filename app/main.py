"""Tiny demo service.

GET /            -> JSON with pod name and version
GET /healthz     -> "ok" (liveness/readiness)
GET /s3          -> lists keys in S3_BUCKET using whatever AWS credentials the pod has (Pod Identity demo)
GET /s3/<key>    -> returns the content of that object (first MAX_BYTES bytes) as text/plain
"""
import json
import os
import socket
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import unquote, urlsplit

VERSION = os.environ.get("APP_VERSION", "dev")
BUCKET = os.environ.get("S3_BUCKET", "")
MAX_BYTES = 1024 * 1024  # never stream more than 1 MiB from S3 through this demo


def list_bucket():
    import boto3  # imported lazily so / and /healthz never depend on AWS

    s3 = boto3.client("s3")
    resp = s3.list_objects_v2(Bucket=BUCKET)
    return [o["Key"] for o in resp.get("Contents", [])]


def read_object(key):
    import boto3

    s3 = boto3.client("s3")
    resp = s3.get_object(Bucket=BUCKET, Key=key, Range=f"bytes=0-{MAX_BYTES - 1}")
    return resp["Body"].read()


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("X-Content-Type-Options", "nosniff")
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

        if path == "/":
            return self._send(200, json.dumps({"pod": socket.gethostname(), "version": VERSION}))

        return self._send(404, json.dumps({"error": "not found"}))


if __name__ == "__main__":
    HTTPServer(("", 8080), Handler).serve_forever()
