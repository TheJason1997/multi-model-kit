#!/bin/sh
set -eu

repo=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)
python3 -I -B - "$repo/bin/byok-review" <<'PY'
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import pty
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread


command = sys.argv[1]
if not os.access(command, os.X_OK):
    sys.exit("FAIL: byok-review is missing or not executable")
key = "test-key-not-real-0000"
model = "fake-review-model"
requests = []
reply = "Review: a serious issue with a concrete failure path."


class FakeAPI(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        requests.append((self.path, self.headers, body))
        if self.path.startswith("/denied/"):
            auth = self.headers["Authorization"]
            self.send_response(401, auth)
            self.end_headers()
            self.wfile.write(json.dumps({"error": [auth, key[:12], key[-9:]]}).encode())
            return
        if self.path.startswith("/redirect/"):
            self.send_response(307)
            self.send_header("Location", "/v1/chat/completions")
            self.end_headers()
            return
        if self.path.startswith("/echo/"):
            response = {"choices": [{"message": {"content": f"{reply} {key}"}}]}
        elif self.path == "/v1/chat/completions":
            response = {"choices": [{"message": {"content": reply}}]}
        elif self.path == "/v1/messages":
            response = {"content": [{"type": "text", "text": reply}]}
        else:
            response = {"candidates": [{"content": {"parts": [{"text": reply}]}}]}
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(response).encode())


with TemporaryDirectory() as tmp, HTTPServer(("127.0.0.1", 0), FakeAPI) as server:
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{server.server_port}"
    config = Path(tmp, "multi-model-kit", "config.json")
    config.parent.mkdir()
    diff = Path(tmp, "selected changes.diff")
    env = {**os.environ, "HOME": tmp, "XDG_CONFIG_HOME": tmp, "BYOK_TEST_KEY": key}
    original = (
        "+message = 'review this café change'\n"
        "+example = 'sk-test-FAKEFAKEFAKEFAKE'\n"
        "+-----BEGIN OPENSSH PRIVATE KEY-----\n"
        "+FAKE-PRIVATE-BODY\n"
        "+-----END OPENSSH PRIVATE KEY-----\n"
        "+after = 'keep this line'\n"
    )
    diff.write_text(original, encoding="utf-8")

    def connection(protocol, path=""):
        return dict(protocol=protocol, baseUrl=base + path, model=model, keyEnv="BYOK_TEST_KEY")

    config.write_text(json.dumps({"connections": {
        "openai": connection("openai-compatible", "/v1"),
        "anthropic": connection("anthropic"),
        "gemini": connection("gemini", "/v1beta"),
        "denied": connection("openai-compatible", "/denied"),
        "echo": connection("openai-compatible", "/echo"),
        "redirect": connection("openai-compatible", "/redirect"),
    }}), encoding="utf-8")

    def run(name, *flags, missing=False, terminal=None, timeout=10):
        call_env = env.copy()
        if missing:
            del call_env["BYOK_TEST_KEY"]
        result = subprocess.run(
            [command, name, str(diff), *flags], env=call_env,
            stdin=terminal if terminal is not None else subprocess.DEVNULL,
            capture_output=True, text=True, timeout=timeout,
        )
        assert key not in result.stdout + result.stderr
        return result

    result = run("openai", "--yes", missing=True)
    assert result.returncode != 0 and "BYOK_TEST_KEY" in result.stderr and not requests, result
    print("ok - missing key names the environment variable and sends nothing")

    result = run("openai")
    assert result.returncode == 2 and not requests, result
    print("ok - noninteractive consent requires --yes")

    for provider, path, header, auth in [
        ("openai", "/v1/chat/completions", "Authorization", "Bearer " + key),
        ("anthropic", "/v1/messages", "x-api-key", key),
        ("gemini", f"/v1beta/models/{model}:generateContent", "x-goog-api-key", key),
    ]:
        result = run(provider, "--yes")
        assert result.returncode == 0 and result.stdout.strip() == reply, result
        actual_path, headers, raw = requests.pop()
        assert not requests and actual_path == path and headers[header] == auth
        assert headers["Content-Type"] == "application/json"
        body = json.loads(raw)
        if provider == "gemini":
            prompt = body["contents"][0]["parts"][0]["text"]
        else:
            assert body["model"] == model and body["messages"][0]["role"] == "user"
            prompt = body["messages"][0]["content"]
        if provider == "anthropic":
            assert headers["anthropic-version"] and body["max_tokens"] > 0
        assert "只读审查" in prompt and "review this café change" in prompt and "keep this line" in prompt
        assert all(value not in prompt for value in ("FAKEFAKE", "FAKE-PRIVATE-BODY", "PRIVATE KEY"))
        assert re.search(r"剔除[^\n]*\b2\b", result.stderr), result.stderr
        assert str(len(raw)) in result.stderr and "127.0.0.1" in result.stderr and model in result.stderr
        assert "计费方：环境变量 BYOK_TEST_KEY 对应的账户" in result.stderr
        print(f"ok - {provider} sends one correctly authenticated, redacted request and prints the review")

    master, slave = pty.openpty()
    try:
        os.write(master, b"n\n")
        result = run("openai", terminal=slave)
        assert result.returncode == 2 and not requests, result
        assert "review this café change" in result.stderr and "FAKE-PRIVATE-BODY" not in result.stderr
        os.write(master, b"y\n")
        result = run("openai", terminal=slave)
        assert result.returncode == 0 and len(requests) == 1, result
        requests.clear()
    finally:
        os.close(master)
        os.close(slave)
    print("ok - interactive preview shows the redacted diff and honors the answer")

    result = run("denied", "--yes")
    assert len(requests) == 1 and result.returncode != 0 and "401" in result.stderr, result
    assert not result.stdout and key[:12] not in result.stderr and key[-9:] not in result.stderr
    requests.clear()
    print("ok - HTTP errors omit reflected keys and key fragments")

    result = run("echo", "--yes")
    assert len(requests) == 1 and result.returncode == 0 and reply in result.stdout, result
    requests.clear()
    print("ok - a reflected key is removed from successful output")

    result = run("redirect", "--yes")
    assert len(requests) == 1 and result.returncode != 0 and "307" in result.stderr, result
    requests.clear()
    print("ok - redirects cannot forward the diff or credential")

    diff.write_text(
        '+export DEMO_TOKEN="FAKE-TOKEN-VALUE"\n'
        '-PASSWORD: "FAKE-PASSWORD-VALUE"\n'
        "+note = 'test-key-not-real-0000'\n"
        "+-----BEGIN PRIVATE KEY-----\n+FAKE-UNTERMINATED-PRIVATE-BODY\n",
        encoding="utf-8",
    )
    result = run("openai", "--yes")
    assert result.returncode == 0 and len(requests) == 1, result
    raw = requests.pop()[2].decode()
    assert key not in raw and "FAKE-" not in raw and "PRIVATE KEY" not in raw, raw
    assert re.search(r"剔除[^\n]*\b4\b", result.stderr), result.stderr
    print("ok - scans assignments, the configured key and unterminated private blocks")

    def check_redacted(label, changed_lines, count, preserved="", timeout=10):
        unchanged = "+keep this line\n+" + "A" * 39 + "\n" + preserved
        diff.write_text(changed_lines + "\n" + unchanged, encoding="utf-8")
        result = run("openai", "--yes", timeout=timeout)
        assert result.returncode == 0 and len(requests) == 1, result
        body = json.loads(requests.pop()[2])
        prompt = body["messages"][0]["content"]
        assert prompt.split("\n\n", 1)[1] == "[REDACTED]\n" * count + unchanged, label
        assert re.search(rf"剔除[^\n]*\b{count}\b", result.stderr), result.stderr
        print(f"ok - redacts {label}")

    check_redacted(
        "a PGP private key block",
        "+-----BEGIN PGP PRIVATE KEY BLOCK-----\n+FAKE-PGP-PRIVATE-BODY\n+-----END PGP PRIVATE KEY BLOCK-----",
        1,
    )
    check_redacted(
        "bare base64 private key lines without a BEGIN marker",
        "-FAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE\n"
        "+FAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE+/==\n"
        " FAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE",
        3,
    )
    check_redacted("a base64-encoded PEM value", "+  tls.key: LS0tLS1CRUdJTiFAKEFAKE", 1)
    for label, changed_line in [
        ("camel-case assignment", '+apiKey: "FAKE-EXAMPLE"'),
        ("quoted camel-case assignment", '+  "apiKey": "FAKE-EXAMPLE",'),
        ("const key assignment", '+const API_KEY = "FAKE-EXAMPLE";'),
        ("API key header", "+x-api-key: FAKE-EXAMPLE"),
        ("Bearer auth header", "+Authorization: Bearer FAKE-EXAMPLE"),
        ("a camel-case access token", '+accessToken: "FAKE-ACCESS-VALUE"'),
        ("an inline camel-case client secret", '+const clientSecret = "FAKE-CLIENT-VALUE";'),
        ("an unquoted camel-case database password", "+dbPassword: FAKE-DATABASE-VALUE"),
        ("an inline password argument", '+connect(host, password="FAKE-ARGUMENT-VALUE")'),
        ("a secret_key_base assignment", "+secret_key_base: FAKE-BASE-VALUE"),
        ("a short line-start password", "+PASSWORD=hunter2"),
        ("a short exported API token", "+export API_TOKEN=abc123"),
        ("a short line-start password with punctuation", "+password: s3cr3t!"),
        ("a short indented quoted token", "+  token: 'Ab3$9xQ'"),
        ("an inline Bearer auth header", '+send("Authorization: Bearer FAKE-BEARER-VALUE")'),
        ("an inline quoted Basic auth header", '+const headers = {"Authorization": "Basic RkFLRTpGQUtF"};'),
        ("an npm registry auth token", "+//registry.example.test/:_authToken=FAKE-REGISTRY-VALUE"),
        ("a URL with credentials", "+url = 'https://fake-user:fake-pass@example.test/path'"),
        ("a Stripe key", "+value = 'sk_live_FAKEFAKEFAKE'"),
        ("a GitLab key", "+value = 'glpat-FAKEFAKEFAKE'"),
        ("a Hugging Face key", "+value = 'hf_FAKEFAKEFAKE'"),
        ("an npm key", "+value = 'npm_FAKEFAKEFAKE'"),
        ("an xAI key", "+value = 'xai-FAKEFAKEFAKE'"),
        ("a JWT", "+value = 'eyJFAKEHEADER.eyJFAKEPAYLOAD.FAKESIGNATURE'"),
    ]:
        check_redacted(label, changed_line, 1)
    check_redacted(
        "credentials while preserving keyEnv, counters, placeholders and auth prose",
        '+const value = {clientSecret: "FAKE-CLIENT-VALUE"}',
        1,
        '+"keyEnv": "REVIEW_API_KEY",\n+tokens: 3\n+token=""\n+PASSWORD=\n'
        '+connect(host, password="short")\n'
        '+dbPassword: ${DATABASE_PASSWORD}\n+secret_key_base: "<replace-me>"\n'
        '+The docs explain Basic authentication.\n',
    )
    check_redacted(
        "a short credential beside a 200 KB hyphenated line within four seconds",
        "+PASSWORD=hunter2",
        1,
        "+" + "a-" * 100_000 + " https://example.test/path\n",
        timeout=4,
    )
    server.shutdown()

print("all byok-review tests passed")
PY
