"""Minimal client for a local llama.cpp server (llama-server), stdlib only.

Privacy: it talks to loopback addresses only (127.0.0.0/8, ::1, localhost);
any other host is refused. Prompts contain this repository's own files.
"""

import ipaddress
import json
import time
import urllib.error
import urllib.parse
import urllib.request


class ClientError(Exception):
    pass


def check_local(base_url):
    u = urllib.parse.urlparse(base_url)
    if u.scheme != "http" or not u.hostname:
        raise ClientError(f"base URL must be http://<loopback>:<port>, got {base_url!r}")
    host = u.hostname
    if host == "localhost":
        return
    try:
        if ipaddress.ip_address(host).is_loopback:
            return
    except ValueError:
        pass
    raise ClientError(f"refusing non-local server {host!r}: the eval only talks to a local llama.cpp")


class LlamaClient:
    def __init__(self, base_url, model=None, timeout=600.0):
        check_local(base_url)
        self.base = base_url.rstrip("/")
        self.model = model
        self.timeout = timeout

    def _request(self, method, path, body=None):
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(self.base + path, data=data, method=method,
                                     headers={"Content-Type": "application/json"})
        # No proxies: a configured HTTP proxy must never see the prompts.
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with opener.open(req, timeout=self.timeout) as r:
                return json.loads(r.read().decode())
        except urllib.error.HTTPError as e:
            raise ClientError(f"{method} {path}: HTTP {e.code}: {e.read()[:300]!r}") from None
        except (urllib.error.URLError, OSError, TimeoutError) as e:
            raise ClientError(f"{method} {path}: {e}") from None

    def props(self):
        """Server properties (n_ctx etc.); {} when the server doesn't offer them."""
        try:
            return self._request("GET", "/props")
        except ClientError:
            return {}

    def n_ctx(self):
        p = self.props()
        settings = p.get("default_generation_settings") or {}
        return settings.get("n_ctx") or p.get("n_ctx")

    def count_tokens(self, text):
        try:
            return len(self._request("POST", "/tokenize", {"content": text})["tokens"])
        except (ClientError, KeyError, TypeError):
            return int(len(text) / 3.5) + 1     # rough fallback

    def chat(self, messages, tools=None, think=None, max_tokens=8192, temperature=0.2):
        body = {"messages": messages, "max_tokens": max_tokens, "temperature": temperature,
                "stream": False}
        if self.model:
            body["model"] = self.model
        if tools:
            body["tools"] = tools
        if think is not None:
            body["chat_template_kwargs"] = {"enable_thinking": bool(think)}
        t0 = time.monotonic()
        r = self._request("POST", "/v1/chat/completions", body)
        r["_latency"] = time.monotonic() - t0
        return r
