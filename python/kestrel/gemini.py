"""Gemini REST client (standard library only): streaming planner replies and audio transcription."""

from __future__ import annotations

import base64
import json
import re
import urllib.error
import urllib.request
from typing import Iterator

BASE = "https://generativelanguage.googleapis.com/v1beta"
DEFAULT_MODEL = "gemini-3-flash-preview"
_MODEL_RE = re.compile(r"[A-Za-z0-9._-]{1,100}")
_KEY_RE = re.compile(r"AIza[0-9A-Za-z_\-]{20,}")


class GeminiError(Exception):
    pass


def valid_model(name: str) -> bool:
    return isinstance(name, str) and _MODEL_RE.fullmatch(name) is not None


def redact(text: str, key: str = "") -> str:
    if key and len(key) >= 8:
        text = text.replace(key, "[redacted]")
    return _KEY_RE.sub("[redacted]", text)


def request_body(system: str, turns: list[dict], temperature: float = 0.2, max_tokens: int = 8192) -> bytes:
    """turns: [{"role": "user"|"model", "text": str, "jpeg": bytes|None}]"""
    contents = []
    for t in turns:
        parts = [{"text": t["text"]}]
        if t.get("jpeg"):
            parts.append({"inlineData": {"mimeType": "image/jpeg", "data": base64.b64encode(t["jpeg"]).decode()}})
        contents.append({"role": t["role"], "parts": parts})
    body = {
        "systemInstruction": {"parts": [{"text": system}]},
        "contents": contents,
        "generationConfig": {"temperature": temperature, "maxOutputTokens": max_tokens},
    }
    return json.dumps(body).encode()


def texts_from_sse_line(line: str) -> list[str]:
    line = line.strip(" \t\r\n")
    if not line.startswith("data:"):
        return []
    payload = line[5:].strip(" \t")
    if not payload or payload == "[DONE]":
        return []
    try:
        obj = json.loads(payload)
    except ValueError:
        obj = None
    if not isinstance(obj, dict):
        raise GeminiError("Gemini error: unreadable stream chunk")
    err = obj.get("error")
    if isinstance(err, dict):
        msg = err.get("message")
        raise GeminiError(f"Gemini error: {msg if isinstance(msg, str) else 'unknown error'}")
    fb = obj.get("promptFeedback")
    reason = fb.get("blockReason") if isinstance(fb, dict) else None
    if isinstance(reason, str):
        raise GeminiError(f"Gemini blocked the request ({reason}).")
    out = []
    cands = obj.get("candidates")
    for cand in cands if isinstance(cands, list) else []:
        if not isinstance(cand, dict):
            continue
        content = cand.get("content")
        parts = content.get("parts") if isinstance(content, dict) else None
        for part in parts if isinstance(parts, list) else []:
            if not isinstance(part, dict) or part.get("thought") is True:
                continue
            if isinstance(part.get("text"), str):
                out.append(part["text"])
        reason = cand.get("finishReason")
        if reason in ("SAFETY", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"):
            raise GeminiError(f"Gemini blocked the request ({reason}).")
    return out


def error_message(data: bytes) -> str | None:
    try:
        obj = json.loads(data)
    except (ValueError, TypeError):
        return None
    if isinstance(obj, list) and obj:
        obj = obj[0]
    if isinstance(obj, dict) and isinstance(obj.get("error"), dict):
        msg = obj["error"].get("message")
        return msg if isinstance(msg, str) else None
    return None


class GeminiClient:
    def __init__(self, api_key: str, model: str = DEFAULT_MODEL, timeout: float = 90):
        if not valid_model(model):
            raise GeminiError("The Gemini model name isn't valid.")
        self.key, self.model, self.timeout = api_key, model, timeout

    def _post(self, url: str, body: bytes):
        req = urllib.request.Request(url, data=body, method="POST",
                                     headers={"Content-Type": "application/json", "x-goog-api-key": self.key})
        try:
            return urllib.request.urlopen(req, timeout=self.timeout)
        except urllib.error.HTTPError as e:
            msg = error_message(e.read(64_000)) or e.reason
            raise GeminiError(redact(f"Gemini answered HTTP {e.code}: {msg}", self.key)) from None
        except urllib.error.URLError as e:
            raise GeminiError(redact(f"Couldn't reach Gemini: {e.reason}", self.key)) from None

    def stream(self, system: str, turns: list[dict]) -> Iterator[str]:
        url = f"{BASE}/models/{self.model}:streamGenerateContent?alt=sse"
        with self._post(url, request_body(system, turns)) as resp:
            for raw in resp:
                yield from texts_from_sse_line(raw.decode("utf-8", "replace"))

    def transcribe(self, wav: bytes, language_hint: str = "") -> str:
        prompt = "Transcribe this speech exactly. Reply with the transcript only, no quotes or notes."
        if language_hint:
            prompt += f" The speaker may use {language_hint}."
        body = json.dumps({
            "contents": [{"role": "user", "parts": [
                {"text": prompt},
                {"inlineData": {"mimeType": "audio/wav", "data": base64.b64encode(wav).decode()}},
            ]}],
            "generationConfig": {"temperature": 0},
        }).encode()
        with self._post(f"{BASE}/models/{self.model}:generateContent", body) as resp:
            obj = json.loads(resp.read())
        parts = ((obj.get("candidates") or [{}])[0].get("content") or {}).get("parts") or []
        return "".join(p.get("text", "") for p in parts if not p.get("thought")).strip()

    def list_models(self) -> list[str]:
        req = urllib.request.Request(f"{BASE}/models?pageSize=200", headers={"x-goog-api-key": self.key})
        try:
            with urllib.request.urlopen(req, timeout=20) as resp:
                data = json.loads(resp.read())
        except urllib.error.HTTPError as e:
            raise GeminiError(redact(f"HTTP {e.code}: {error_message(e.read()) or e.reason}", self.key)) from None
        return model_ids(data)


def model_ids(data: dict) -> list[str]:
    out = []
    models = data.get("models") if isinstance(data, dict) else None
    for m in models if isinstance(models, list) else []:
        if not isinstance(m, dict):
            continue
        methods, name = m.get("supportedGenerationMethods"), m.get("name")
        if not isinstance(methods, list) or not isinstance(name, str):
            continue
        mid = name[7:] if name.startswith("models/") else name
        if mid.startswith("gemini") and ("generateContent" in methods or "streamGenerateContent" in methods):
            out.append(mid)
    return sorted(out)
