#!/usr/bin/env python3
"""
Harborline Platform — DigitalOcean Spaces S3 Object Storage Provisioner & Manager
Implements zero-dependency AWS SigV4 signed REST requests using pure Python 3 stdlib.
Manages bucket creation, public/private bucket policy, lifecycle rules, and CORS configuration.
"""

import argparse
import datetime
import hashlib
import hmac
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request


def sign(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()


def get_signature_key(key: str, date_stamp: str, region_name: str, service_name: str) -> bytes:
    k_date = sign(("AWS4" + key).encode("utf-8"), date_stamp)
    k_region = sign(k_date, region_name)
    k_service = sign(k_region, service_name)
    return sign(k_service, "aws4_request")


class SpacesClient:
    def __init__(self, key: str, secret: str, region: str = "nyc3", bucket: str = "harborline-media-staging", dry_run: bool = False):
        self.key = key
        self.secret = secret
        self.region = region
        self.bucket = bucket
        self.dry_run = dry_run
        self.host = f"{bucket}.{region}.digitaloceanspaces.com"
        self.endpoint = f"https://{self.host}"

    def _request(
        self,
        method: str,
        path: str = "/",
        query: str = "",
        payload: bytes = b"",
        extra_headers: dict | None = None,
        timeout: int = 60,
    ) -> tuple[int, str]:
        if self.dry_run:
            print(f"[DRY RUN] {method} {self.endpoint}{path}{'?' + query if query else ''}")
            return 200, ""

        now = datetime.datetime.now(datetime.timezone.utc)
        amz_date = now.strftime("%Y%m%dT%H%M%SZ")
        date_stamp = now.strftime("%Y%m%d")

        payload_hash = hashlib.sha256(payload).hexdigest()

        headers = {
            "host": self.host,
            "x-amz-date": amz_date,
            "x-amz-content-sha256": payload_hash,
        }
        if extra_headers:
            for k, v in extra_headers.items():
                headers[k.lower()] = v

        canonical_headers = "".join(f"{k}:{headers[k].strip()}\n" for k in sorted(headers.keys()))
        signed_headers = ";".join(sorted(headers.keys()))

        canonical_query = ""
        if query:
            parts = []
            for param in query.split("&"):
                if "=" in param:
                    k, v = param.split("=", 1)
                    parts.append(f"{urllib.parse.quote(k, safe='')}={urllib.parse.quote(v, safe='')}")
                else:
                    parts.append(f"{urllib.parse.quote(param, safe='')}=")
            parts.sort()
            canonical_query = "&".join(parts)

        canonical_request = f"{method}\n{path}\n{canonical_query}\n{canonical_headers}\n{signed_headers}\n{payload_hash}"
        algorithm = "AWS4-HMAC-SHA256"
        credential_scope = f"{date_stamp}/{self.region}/s3/aws4_request"
        string_to_sign = f"{algorithm}\n{amz_date}\n{credential_scope}\n{hashlib.sha256(canonical_request.encode('utf-8')).hexdigest()}"

        signing_key = get_signature_key(self.secret, date_stamp, self.region, "s3")
        signature = hmac.new(signing_key, string_to_sign.encode("utf-8"), hashlib.sha256).hexdigest()

        auth_header = f"{algorithm} Credential={self.key}/{credential_scope}, SignedHeaders={signed_headers}, Signature={signature}"
        headers["Authorization"] = auth_header

        url = f"{self.endpoint}{path}"
        if query:
            url += f"?{query}"

        req = urllib.request.Request(
            url,
            data=payload if method in ["PUT", "POST"] else None,
            headers=headers,
            method=method,
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.status, resp.read().decode("utf-8")
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8")

    def head_object_size(self, key: str) -> int | None:
        if self.dry_run:
            print(f"[DRY RUN] HEAD {self.endpoint}/{key.lstrip('/')}")
            return None
        path = "/" + key.lstrip("/")
        now = datetime.datetime.now(datetime.timezone.utc)
        amz_date = now.strftime("%Y%m%dT%H%M%SZ")
        date_stamp = now.strftime("%Y%m%d")
        payload_hash = hashlib.sha256(b"").hexdigest()
        headers = {
            "host": self.host,
            "x-amz-date": amz_date,
            "x-amz-content-sha256": payload_hash,
        }
        canonical_headers = "".join(f"{k}:{headers[k].strip()}\n" for k in sorted(headers.keys()))
        signed_headers = ";".join(sorted(headers.keys()))
        canonical_request = f"HEAD\n{path}\n\n{canonical_headers}\n{signed_headers}\n{payload_hash}"
        credential_scope = f"{date_stamp}/{self.region}/s3/aws4_request"
        string_to_sign = (
            f"AWS4-HMAC-SHA256\n{amz_date}\n{credential_scope}\n"
            f"{hashlib.sha256(canonical_request.encode('utf-8')).hexdigest()}"
        )
        signing_key = get_signature_key(self.secret, date_stamp, self.region, "s3")
        signature = hmac.new(signing_key, string_to_sign.encode("utf-8"), hashlib.sha256).hexdigest()
        headers["Authorization"] = (
            f"AWS4-HMAC-SHA256 Credential={self.key}/{credential_scope}, "
            f"SignedHeaders={signed_headers}, Signature={signature}"
        )
        req = urllib.request.Request(f"{self.endpoint}{path}", headers=headers, method="HEAD")
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                cl = resp.headers.get("Content-Length")
                return int(cl) if cl is not None else None
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            return None

    def check_bucket(self) -> tuple[bool, str]:
        status, body = self._request("HEAD")
        if status in [200, 301, 307]:
            return True, "Bucket exists and is accessible."
        elif status == 404:
            return False, "Bucket does not exist."
        elif status == 403:
            # 403 on root HEAD can happen if credentials lack list or root read, but exists
            return True, "Bucket exists (access restricted)."
        return False, f"Unexpected HTTP status {status}: {body}"

    def create_bucket(self) -> tuple[bool, str]:
        xml_payload = (
            f'<CreateBucketConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
            f'<LocationConstraint>{self.region}</LocationConstraint>'
            f'</CreateBucketConfiguration>'
        ).encode("utf-8")
        status, body = self._request("PUT", payload=xml_payload)
        if status in [200, 204]:
            return True, f"Bucket '{self.bucket}' created successfully in {self.region}."
        if "BucketAlreadyOwnedByYou" in body or status == 409:
            return True, f"Bucket '{self.bucket}' already owned by account."
        return False, f"Failed to create bucket (HTTP {status}): {body}"

    def configure_policy(self) -> tuple[bool, str]:
        policy = json.dumps({
            "Version": "2012-10-17",
            "Statement": [
                {
                    "Sid": "AllowPublicDownloadUnderPublicPrefix",
                    "Effect": "Allow",
                    "Principal": "*",
                    "Action": ["s3:GetObject"],
                    "Resource": [f"arn:aws:s3:::{self.bucket}/public/*"],
                }
            ]
        }).encode("utf-8")
        status, body = self._request("PUT", path="/", query="policy", payload=policy, extra_headers={"content-type": "application/json"})
        if status in [200, 204]:
            return True, "Bucket policy applied (private default, public /public/* read)."
        return False, f"Failed to apply bucket policy (HTTP {status}): {body}"

    def configure_lifecycle(self) -> tuple[bool, str]:
        lifecycle = (
            b"<LifecycleConfiguration>"
            b"  <Rule>"
            b"    <ID>PurgeTemporaryUploads</ID>"
            b"    <Prefix>temp/</Prefix>"
            b"    <Status>Enabled</Status>"
            b"    <Expiration>"
            b"      <Days>1</Days>"
            b"    </Expiration>"
            b"  </Rule>"
            b"  <Rule>"
            b"    <ID>AbortIncompleteMultipartUploads</ID>"
            b"    <Prefix></Prefix>"
            b"    <Status>Enabled</Status>"
            b"    <AbortIncompleteMultipartUpload>"
            b"      <DaysAfterInitiation>7</DaysAfterInitiation>"
            b"    </AbortIncompleteMultipartUpload>"
            b"  </Rule>"
            b"</LifecycleConfiguration>"
        )
        status, body = self._request("PUT", path="/", query="lifecycle", payload=lifecycle, extra_headers={"content-type": "application/xml"})
        if status in [200, 204]:
            return True, "Lifecycle rules applied (1-day temp/ purge & 7-day multipart abort)."
        return False, f"Failed to apply lifecycle rules (HTTP {status}): {body}"

    def configure_cors(self) -> tuple[bool, str]:
        cors = (
            b"<CORSConfiguration>"
            b"  <CORSRule>"
            b"    <AllowedOrigin>https://harborline.social</AllowedOrigin>"
            b"    <AllowedOrigin>https://*.harborline.social</AllowedOrigin>"
            b"    <AllowedOrigin>http://localhost:4200</AllowedOrigin>"
            b"    <AllowedOrigin>http://localhost:8080</AllowedOrigin>"
            b"    <AllowedMethod>GET</AllowedMethod>"
            b"    <AllowedMethod>PUT</AllowedMethod>"
            b"    <AllowedMethod>HEAD</AllowedMethod>"
            b"    <AllowedHeader>*</AllowedHeader>"
            b"    <ExposeHeader>ETag</ExposeHeader>"
            b"    <ExposeHeader>Content-Length</ExposeHeader>"
            b"    <ExposeHeader>Content-Type</ExposeHeader>"
            b"    <MaxAgeSeconds>3600</MaxAgeSeconds>"
            b"  </CORSRule>"
            b"</CORSConfiguration>"
        )
        status, body = self._request("PUT", path="/", query="cors", payload=cors, extra_headers={"content-type": "application/xml"})
        if status in [200, 204]:
            return True, "CORS rules applied (allowed origins: https://*.harborline.social, localhost)."
        return False, f"Failed to apply CORS rules (HTTP {status}): {body}"

    def put_public_object(self, key: str, payload: bytes, content_type: str = "audio/mpeg", timeout: int = 60) -> tuple[bool, str]:
        path = "/" + key.lstrip("/")
        status, body = self._request(
            "PUT",
            path,
            payload=payload,
            extra_headers={"Content-Type": content_type, "x-amz-acl": "public-read"},
            timeout=timeout,
        )
        if 200 <= status < 300:
            return True, f"Uploaded {key} ({len(payload)} bytes)"
        return False, f"Failed to upload {key}: HTTP {status} {body}"


def main():
    parser = argparse.ArgumentParser(description="Alldare DigitalOcean Spaces S3 Provisioning Utility")
    parser.add_argument("--bucket", default=os.getenv("DO_SPACES_BUCKET", "harborline-media-staging"), help="Spaces bucket name")
    parser.add_argument("--region", default=os.getenv("DO_SPACES_REGION", "nyc3"), help="DigitalOcean Spaces region")
    parser.add_argument("--key", default=os.getenv("DO_SPACES_KEY", os.getenv("SPACES_KEY", "")), help="Spaces Access Key")
    parser.add_argument("--secret", default=os.getenv("DO_SPACES_SECRET", os.getenv("SPACES_SECRET", "")), help="Spaces Secret Key")
    parser.add_argument("--action", default="all", choices=["check", "create", "policy", "lifecycle", "cors", "seed-dai", "seed-large-media", "all"], help="Action to perform")
    parser.add_argument("--sample-mp3", default="", help="Path to sample.mp3 for seed-dai / seed-large-media actions")
    parser.add_argument("--large-multiplier", type=int, default=10350, help="Repeat count of sample.mp3 for seed-large-media (default 10350 -> ~150 MiB)")
    parser.add_argument("--dry-run", action="store_true", help="Simulate requests without network execution")
    parser.add_argument("--json", action="store_true", help="Output JSON results")
    args = parser.parse_args()

    if not args.key or not args.secret:
        if not args.dry_run:
            print("ERROR: DO_SPACES_KEY and DO_SPACES_SECRET are required.", file=sys.stderr)
            sys.exit(1)

    client = SpacesClient(
        key=args.key,
        secret=args.secret,
        region=args.region,
        bucket=args.bucket,
        dry_run=args.dry_run,
    )

    results = {}

    if args.action in ["check", "all"]:
        exists, msg = client.check_bucket()
        results["check"] = {"exists": exists, "message": msg}
        if not args.json:
            status_symbol = "✓" if exists else "○"
            print(f"{status_symbol} Bucket check: {msg}")

        if not exists and args.action == "all":
            ok, create_msg = client.create_bucket()
            results["create"] = {"success": ok, "message": create_msg}
            if not args.json:
                print(f"{'✓' if ok else '✗'} Create bucket: {create_msg}")
            if not ok:
                if args.json:
                    print(json.dumps(results, indent=2))
                sys.exit(1)

    if args.action in ["create"]:
        ok, msg = client.create_bucket()
        results["create"] = {"success": ok, "message": msg}
        if not args.json:
            print(f"{'✓' if ok else '✗'} Create bucket: {msg}")
        if not ok:
            sys.exit(1)

    if args.action in ["policy", "all"]:
        ok, msg = client.configure_policy()
        results["policy"] = {"success": ok, "message": msg}
        if not args.json:
            print(f"{'✓' if ok else '✗'} Policy: {msg}")

    if args.action in ["lifecycle", "all"]:
        ok, msg = client.configure_lifecycle()
        results["lifecycle"] = {"success": ok, "message": msg}
        if not args.json:
            print(f"{'✓' if ok else '✗'} Lifecycle: {msg}")

    if args.action in ["cors", "all"]:
        ok, msg = client.configure_cors()
        results["cors"] = {"success": ok, "message": msg}
        if not args.json:
            print(f"{'✓' if ok else '✗'} CORS: {msg}")

    if args.action == "seed-dai":
        sample_path = args.sample_mp3 or os.path.join(
            os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
            "tests",
            "load",
            "fixtures",
            "sample.mp3",
        )
        if not os.path.isfile(sample_path):
            print(f"ERROR: sample MP3 not found: {sample_path}", file=sys.stderr)
            sys.exit(1)
        with open(sample_path, "rb") as f:
            base_bytes = f.read()
        seed_results = []
        for obj_key, mult in [("public/dai-test-ad.mp3", 3), ("public/dai-test-episode.mp3", 4)]:
            ok, msg = client.put_public_object(obj_key, base_bytes * mult, "audio/mpeg")
            seed_results.append({"key": obj_key, "success": ok, "message": msg})
            if not args.json:
                print(f"{'✓' if ok else '✗'} DAI fixture: {msg}")
        bench_key = "public/load-benchmark.mp3"
        bench_mult = max(1, (2 * 1024 * 1024 + len(base_bytes) - 1) // len(base_bytes))
        bench_expected = len(base_bytes) * bench_mult
        if client.head_object_size(bench_key) == bench_expected:
            bench_ok, bench_msg = True, f"Already present with exact size ({bench_expected} bytes); skipping upload."
        else:
            bench_ok, bench_msg = client.put_public_object(bench_key, base_bytes * bench_mult, "audio/mpeg")
        seed_results.append({"key": bench_key, "success": bench_ok, "message": bench_msg})
        if not args.json:
            print(f"{'✓' if bench_ok else '✗'} Load benchmark fixture: {bench_msg}")
        results["seed-dai"] = seed_results

    if args.action == "seed-large-media":
        sample_path = args.sample_mp3 or os.path.join(
            os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
            "tests",
            "load",
            "fixtures",
            "sample.mp3",
        )
        if not os.path.isfile(sample_path):
            print(f"ERROR: sample MP3 not found: {sample_path}", file=sys.stderr)
            sys.exit(1)
        if args.large_multiplier < 1:
            print("ERROR: --large-multiplier must be >= 1", file=sys.stderr)
            sys.exit(1)
        with open(sample_path, "rb") as f:
            base_bytes = f.read()
        expected_size = len(base_bytes) * args.large_multiplier
        obj_key = "public/large-test-episode.mp3"
        existing_size = client.head_object_size(obj_key)
        if existing_size == expected_size:
            msg = f"Already present with exact size ({expected_size} bytes); skipping upload."
            results["seed-large-media"] = {"key": obj_key, "skipped": True, "size": expected_size, "success": True, "message": msg}
            if not args.json:
                print(f"✓ Large media fixture ({obj_key}): {msg}")
        else:
            ok, msg = client.put_public_object(obj_key, base_bytes * args.large_multiplier, "audio/mpeg", timeout=300)
            results["seed-large-media"] = {"key": obj_key, "skipped": False, "size": expected_size, "success": ok, "message": msg}
            if not args.json:
                print(f"{'✓' if ok else '✗'} Large media fixture: {msg}")
            if not ok:
                sys.exit(1)

    if args.json:
        print(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
