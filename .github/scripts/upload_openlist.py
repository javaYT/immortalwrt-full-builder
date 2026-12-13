#!/usr/bin/env python3
"""Upload firmware artifacts to OpenList (multipart for >10MB) and prune old files."""

import json
import math
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

USER_AGENT = "Mozilla/5.0 (compatible; OpenListUploader/1.0)"
CHUNK_SIZE = 10 * 1024 * 1024  # 10 MB keeps every request well below Cloudflare's 100 MB limit
MAX_RETRIES = 5


def api_request(base_url, method, path, data=None, headers=None, timeout=60):
    """Send an HTTP request to OpenList without exposing base_url in error output."""
    url = f"{base_url.rstrip('/')}{path}"
    req_headers = {"User-Agent": USER_AGENT}
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, data=data, method=method, headers=req_headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        try:
            return json.loads(body)
        except json.JSONDecodeError as parse_err:
            raise RuntimeError(f"HTTP {exc.code} on {path}: {body[:200]}") from parse_err
    except urllib.error.URLError as exc:
        raise RuntimeError(f"Network error on {path}: {exc.reason}") from exc


def login(base_url, username, password):
    """Authenticate against OpenList and return the JWT token."""
    res = api_request(
        base_url,
        "POST",
        "/api/auth/login",
        data=json.dumps({"username": username, "password": password}).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    if res.get("code") != 200 or not (res.get("data") or {}).get("token"):
        raise RuntimeError(f"OpenList login failed: code={res.get('code')} msg={res.get('message')}")
    return res["data"]["token"]


def upload_small_file(base_url, token, local_path, remote_name):
    """Upload a small file directly via /api/fs/put."""
    size = os.path.getsize(local_path)
    with open(local_path, "rb") as fh:
        payload = fh.read()
    res = api_request(
        base_url,
        "PUT",
        "/api/fs/put",
        data=payload,
        headers={
            "Authorization": token,
            "File-Path": urllib.parse.quote(f"/{remote_name}", safe=""),
            "Overwrite": "true",
            "Content-Type": "application/octet-stream",
            "Content-Length": str(size),
        },
        timeout=300,
    )
    if res.get("code") != 200:
        raise RuntimeError(f"Direct upload failed for {remote_name}: {res.get('message')}")


def _uploaded_chunk_set(received_ranges):
    done = set()
    for start, end in received_ranges or []:
        done.update(range(start, end + 1))
    return done


def _upload_chunk_with_retry(base_url, token, upload_id, idx, total, chunk):
    for attempt in range(1, MAX_RETRIES + 1):
        try:
            res = api_request(
                base_url,
                "PUT",
                "/api/fs/multipart/chunk",
                data=chunk,
                headers={
                    "Authorization": token,
                    "X-Upload-Id": upload_id,
                    "X-Chunk-Index": str(idx),
                    "Content-Type": "application/octet-stream",
                    "Content-Length": str(len(chunk)),
                },
                timeout=180,
            )
            code = res.get("code")
            if code == 200:
                return res
            if code not in (409, 429) and attempt == MAX_RETRIES:
                raise RuntimeError(f"Chunk {idx + 1}/{total} failed: code={code} msg={res.get('message')}")
        except RuntimeError as exc:
            if attempt == MAX_RETRIES:
                raise RuntimeError(f"Chunk {idx + 1}/{total} failed after {MAX_RETRIES} retries: {exc}") from exc
        time.sleep(min(2 * attempt, 10))
    raise RuntimeError(f"Chunk {idx + 1}/{total} failed unexpectedly")


def _wait_multipart_completion(base_url, token, upload_id, remote_name):
    deadline = time.time() + 900
    while time.time() < deadline:
        time.sleep(3)
        res = api_request(
            base_url,
            "GET",
            f"/api/fs/multipart/status?upload_id={urllib.parse.quote(upload_id)}",
            headers={"Authorization": token},
            timeout=60,
        )
        code = res.get("code")
        if code == 404:
            return
        if code != 200:
            raise RuntimeError(f"Status poll failed for {remote_name}: {res.get('message')}")
        data = res.get("data") or {}
        state = data.get("state", "")
        if state == "completed":
            return
        if state.startswith("failed"):
            raise RuntimeError(f"Backend transfer failed for {remote_name}: {data.get('error') or state}")
    raise RuntimeError(f"Timed out waiting for backend completion of {remote_name}")


def upload_multipart_file(base_url, token, local_path, remote_name):
    """Upload a large file (>10 MB) using OpenList's chunked multipart API."""
    size = os.path.getsize(local_path)
    init_res = api_request(
        base_url,
        "POST",
        "/api/fs/multipart/init",
        data=b"",
        headers={
            "Authorization": token,
            "File-Path": urllib.parse.quote(f"/{remote_name}", safe=""),
            "X-File-Size": str(size),
            "X-Chunk-Size": str(CHUNK_SIZE),
            "Content-Type": "application/octet-stream",
            "Overwrite": "true",
            "Content-Length": "0",
        },
        timeout=60,
    )
    if init_res.get("code") != 200:
        raise RuntimeError(f"Multipart init failed for {remote_name}: {init_res.get('message')}")
    session = init_res.get("data")
    if not session:
        upload_small_file(base_url, token, local_path, remote_name)
        return
    if session.get("state") == "completed":
        return

    upload_id = session["upload_id"]
    chunk_size = int(session.get("chunk_size") or CHUNK_SIZE)
    total_chunks = int(session.get("total_chunks") or math.ceil(size / chunk_size))
    done_chunks = _uploaded_chunk_set(session.get("received"))

    with open(local_path, "rb") as fh:
        for idx in range(total_chunks):
            if idx in done_chunks:
                continue
            fh.seek(idx * chunk_size)
            chunk = fh.read(chunk_size)
            _upload_chunk_with_retry(base_url, token, upload_id, idx, total_chunks, chunk)
            print(f"    uploaded chunk {idx + 1}/{total_chunks} ({len(chunk) / (1024 * 1024):.1f} MB)")

    try:
        comp_res = api_request(
            base_url,
            "POST",
            "/api/fs/multipart/complete",
            data=b"",
            headers={
                "Authorization": token,
                "X-Upload-Id": upload_id,
                "Content-Length": "0",
            },
            timeout=300,
        )
    except RuntimeError as exc:
        if "HTTP " in str(exc) or "Network error" in str(exc) or "timed out" in str(exc).lower():
            comp_res = None
        else:
            raise
    if comp_res is not None:
        if comp_res.get("code") != 200:
            raise RuntimeError(f"Multipart complete failed for {remote_name}: {comp_res.get('message')}")
        if (comp_res.get("data") or {}).get("state") == "completed":
            return
    _wait_multipart_completion(base_url, token, upload_id, remote_name)


def cleanup_old_files(base_url, token, keep_names):
    """Delete any files or directories in user's root folder not in keep_names."""
    res = api_request(
        base_url,
        "POST",
        "/api/fs/list",
        data=json.dumps({"path": "/", "password": "", "page": 1, "per_page": 0, "refresh": True}).encode("utf-8"),
        headers={"Authorization": token, "Content-Type": "application/json"},
        timeout=60,
    )
    if res.get("code") != 200:
        raise RuntimeError(f"List remote directory failed: {res.get('message')}")
    items = (res.get("data") or {}).get("content") or []
    old_names = [item["name"] for item in items if item.get("name") and item["name"] not in keep_names]
    if not old_names:
        print("--> 远程目录无历史旧文件需要清理。")
        return
    print(f"--> 正在清理 {len(old_names)} 个旧文件: {', '.join(old_names)}")
    rm_res = api_request(
        base_url,
        "POST",
        "/api/fs/remove",
        data=json.dumps({"dir": "/", "names": old_names}).encode("utf-8"),
        headers={"Authorization": token, "Content-Type": "application/json"},
        timeout=60,
    )
    if rm_res.get("code") != 200:
        raise RuntimeError(f"Remove old files failed: {rm_res.get('message')}")
    print("--> 旧文件清理完成。")


def main():
    firmware_dir = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("FIRMWARE_PATH", "")
    base_url = os.environ.get("OPENLIST_URL", "").strip()
    username = os.environ.get("OPENLIST_USER", "").strip()
    password = os.environ.get("OPENLIST_PASS", "")

    if not base_url or not username or not password:
        print("[ERROR] Missing OPENLIST_URL / OPENLIST_USER / OPENLIST_PASS secrets.", file=sys.stderr)
        return 1
    if not firmware_dir or not os.path.isdir(firmware_dir):
        print(f"[ERROR] Firmware directory not found: {firmware_dir}", file=sys.stderr)
        return 1

    files = sorted(
        f for f in os.listdir(firmware_dir)
        if os.path.isfile(os.path.join(firmware_dir, f))
    )
    if not files:
        print(f"[ERROR] No firmware files found in {firmware_dir}", file=sys.stderr)
        return 1

    token = login(base_url, username, password)
    print(f"--> OpenList 登录成功，准备上传 {len(files)} 个文件...")

    uploaded = set()
    for fname in files:
        fpath = os.path.join(firmware_dir, fname)
        size = os.path.getsize(fpath)
        print(f"--> 正在上传: {fname} ({size / (1024 * 1024):.2f} MB)")
        if size <= CHUNK_SIZE:
            upload_small_file(base_url, token, fpath, fname)
        else:
            upload_multipart_file(base_url, token, fpath, fname)
        uploaded.add(fname)
        print(f"--> 上传完成: {fname}")

    cleanup_old_files(base_url, token, uploaded)
    return 0


if __name__ == "__main__":
    sys.exit(main())
