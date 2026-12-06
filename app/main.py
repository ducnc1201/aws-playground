"""Tiny demo service.

GET /         -> JSON with pod name and version
GET /healthz  -> "ok" (liveness/readiness)
GET /s3       -> lists S3_BUCKET using whatever AWS credentials the pod has (Pod Identity demo)
"""
import json
import os
import socket
from http.server import BaseHTTPRequestHandler, HTTPServer

VERSION = os.environ.get("APP_VERSION", "dev")
BUCKET = os.environ.get("S3_BUCKET", "")


def list_bucket():
    import boto3  # imported lazily so / and /healthz never depend on AWS

    s3 = boto3.client("s3")
    resp = s3.list_objects_v2(Bucket=BUCKET)
    return [o["Key"] for o in resp.get("Contents", [])]


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/healthz":
            return self._send(200, "ok", "text/plain")
        if self.path == "/s3":
            if not BUCKET:
                return self._send(400, json.dumps({"error": "S3_BUCKET not set"}))
            try:
                return self._send(200, json.dumps({"bucket": BUCKET, "keys": list_bucket()}))
            except Exception as exc:  # show the AWS error: it is the lesson
                return self._send(500, json.dumps({"error": type(exc).__name__, "detail": str(exc)}))
        if self.path == "/":
            return self._send(200, json.dumps({"pod": socket.gethostname(), "version": VERSION}))
        return self._send(404, json.dumps({"error": "not found"}))


if __name__ == "__main__":
    HTTPServer(("", 8080), Handler).serve_forever()
