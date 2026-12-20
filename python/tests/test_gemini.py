"""Gemini helpers and the REST client (Swift: Gemini.swift). HTTP goes to a local server only."""

import base64
import json
import socket
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

from kestrel import gemini
from kestrel.gemini import (GeminiClient, GeminiError, error_message, model_ids, redact, request_body,
                            texts_from_sse_line, valid_model)

KEY = "AIzaSyD-test-key-0123456789abcdef"


def sse(obj):
    return "data: " + json.dumps(obj)


class SSETests(unittest.TestCase):
    def test_ignored_lines(self):
        for line in ("", "event: message", ": keep-alive", "data:", "data: [DONE]", "   ", "id: 4"):
            self.assertEqual(texts_from_sse_line(line), [], line)

    def test_text_parts(self):
        obj = {"candidates": [{"content": {"parts": [{"text": "a"}, {"inlineData": {}}, {"text": "b", "thought": False},
                                                     {"text": 5}, "junk"]}},
                              {"content": {"parts": [{"text": "c"}]}, "finishReason": "STOP"}]}
        self.assertEqual(texts_from_sse_line(sse(obj)), ["a", "b", "c"])
        self.assertEqual(texts_from_sse_line("data:" + json.dumps(obj) + "\r\n"), ["a", "b", "c"])
        self.assertEqual(texts_from_sse_line(sse({"candidates": [{}]})), [])
        self.assertEqual(texts_from_sse_line(sse({"usageMetadata": {"totalTokenCount": 3}})), [])

    def test_unreadable_chunks_raise_gemini_error(self):
        for line in ("data: {not json", "data: [1, 2]", 'data: "text"', "data: 42", "data: null"):
            with self.assertRaises(GeminiError, msg=line) as cm:
                texts_from_sse_line(line)
            self.assertEqual(str(cm.exception), "Gemini error: unreadable stream chunk")

    def test_error_objects(self):
        with self.assertRaises(GeminiError) as cm:
            texts_from_sse_line(sse({"error": {"code": 400, "message": "API key not valid"}}))
        self.assertEqual(str(cm.exception), "Gemini error: API key not valid")
        with self.assertRaises(GeminiError) as cm:
            texts_from_sse_line(sse({"error": {"code": 500}}))
        self.assertEqual(str(cm.exception), "Gemini error: unknown error")
        # An "error" that is not an object is ignored, as in Swift.
        self.assertEqual(texts_from_sse_line(sse({"error": "x", "candidates": []})), [])

    def test_block_reason(self):
        with self.assertRaises(GeminiError) as cm:
            texts_from_sse_line(sse({"promptFeedback": {"blockReason": "PROHIBITED_CONTENT"}}))
        self.assertEqual(str(cm.exception), "Gemini blocked the request (PROHIBITED_CONTENT).")
        self.assertEqual(texts_from_sse_line(sse({"promptFeedback": {"safetyRatings": []}})), [])

    def test_finish_reason_safety(self):
        for reason in ("SAFETY", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"):
            obj = {"candidates": [{"content": {"parts": [{"text": "x"}]}, "finishReason": reason}]}
            with self.assertRaises(GeminiError, msg=reason) as cm:
                texts_from_sse_line(sse(obj))
            self.assertIn(reason, str(cm.exception))
        for reason in ("STOP", "MAX_TOKENS", "RECITATION"):
            obj = {"candidates": [{"content": {"parts": [{"text": "x"}]}, "finishReason": reason}]}
            self.assertEqual(texts_from_sse_line(sse(obj)), ["x"])


class HelperTests(unittest.TestCase):
    def test_error_message_forms(self):
        self.assertEqual(error_message(b'{"error": {"message": "quota"}}'), "quota")
        self.assertEqual(error_message(b'[{"error": {"code": 404, "message": "no model"}}]'), "no model")
        for data in (b"[]", b"<html>", b"", b'{"error": "flat"}', b'{"error": {"message": 3}}', b'{"ok": 1}',
                     b"[1]", None):
            self.assertIsNone(error_message(data), data)

    def test_model_ids(self):
        data = {"models": [
            {"name": "models/gemini-2.5-pro", "supportedGenerationMethods": ["streamGenerateContent"]},
            {"name": "gemini-1.5-flash", "supportedGenerationMethods": ["generateContent", "countTokens"]},
            {"name": "models/embedding-001", "supportedGenerationMethods": ["embedContent"]},
            {"name": "models/gemma-3", "supportedGenerationMethods": ["generateContent"]},
            {"name": "models/gemini-x", "supportedGenerationMethods": "generateContent"},
            {"supportedGenerationMethods": ["generateContent"]}, "junk",
            {"name": "models/gemini-2.0-flash", "supportedGenerationMethods": ["generateContent"]},
        ]}
        self.assertEqual(model_ids(data), ["gemini-1.5-flash", "gemini-2.0-flash", "gemini-2.5-pro"])
        self.assertEqual(model_ids({}), [])
        self.assertEqual(model_ids({"models": None}), [])
        self.assertEqual(model_ids([]), [])

    def test_redact(self):
        self.assertEqual(redact("key=my-secret-key here", "my-secret-key"), "key=[redacted] here")
        self.assertEqual(redact("short abc", "abc"), "short abc")
        self.assertEqual(redact(f"x {KEY} y"), "x [redacted] y")
        self.assertEqual(redact("AIzaShort"), "AIzaShort")
        self.assertEqual(redact("plain"), "plain")

    def test_valid_model(self):
        for name in ("gemini-2.5-flash", "gemini-2.0-flash-exp", "a", "m" * 100, "tunedModels.x_y"):
            self.assertTrue(valid_model(name), name)
        for name in ("", "m" * 101, "gemini\n", "gemini 2", "gemini/flash", "gémini", "x?key=1", "a:b", None):
            self.assertFalse(valid_model(name), repr(name))

    def test_request_body(self):
        turns = [{"role": "user", "text": "first"}, {"role": "model", "text": "click 1 1"},
                 {"role": "user", "text": "now", "jpeg": b"\xff\xd8"}, {"role": "user", "text": "no img", "jpeg": None}]
        body = json.loads(request_body("SYS", turns, temperature=0.5, max_tokens=99))
        self.assertEqual(body["systemInstruction"], {"parts": [{"text": "SYS"}]})
        self.assertEqual([c["role"] for c in body["contents"]], ["user", "model", "user", "user"])
        self.assertEqual(body["contents"][0]["parts"], [{"text": "first"}])
        self.assertEqual(len(body["contents"][1]["parts"]), 1)
        img = body["contents"][2]["parts"][1]["inlineData"]
        self.assertEqual((img["mimeType"], base64.b64decode(img["data"])), ("image/jpeg", b"\xff\xd8"))
        self.assertEqual(body["contents"][3]["parts"], [{"text": "no img"}])
        self.assertEqual(body["generationConfig"], {"temperature": 0.5, "maxOutputTokens": 99})


class FakeServer:
    """A local HTTP server; `routes` maps a path prefix to (status, body bytes, content type)."""

    def __init__(self, routes):
        self.requests = []
        outer = self

        class H(BaseHTTPRequestHandler):
            def handle_any(self):
                n = int(self.headers.get("Content-Length") or 0)
                outer.requests.append((self.command, self.path, self.headers, self.rfile.read(n)))
                for prefix, (status, body, ctype) in routes.items():
                    if self.path.startswith(prefix):
                        self.send_response(status)
                        self.send_header("Content-Type", ctype)
                        self.send_header("Content-Length", str(len(body)))
                        self.end_headers()
                        self.wfile.write(body)
                        return
                self.send_response(404)
                self.end_headers()

            do_GET = do_POST = handle_any

            def log_message(self, *a):
                pass

        self.srv = HTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.srv.server_address[1]}/v1beta"

    def __enter__(self):
        self.old, gemini.BASE = gemini.BASE, self.base
        return self

    def __exit__(self, *exc):
        gemini.BASE = self.old
        self.srv.shutdown()
        self.srv.server_close()


class ClientTests(unittest.TestCase):
    def test_bad_model_rejected(self):
        with self.assertRaises(GeminiError):
            GeminiClient(KEY, "gemini/../x")

    def test_http_error_is_redacted(self):
        body = json.dumps({"error": {"code": 400, "message": f"API key {KEY} not valid"}}).encode()
        with FakeServer({"/v1beta/models/": (400, body, "application/json")}):
            with self.assertRaises(GeminiError) as cm:
                list(GeminiClient(KEY).stream("s", [{"role": "user", "text": "t"}]))
        self.assertEqual(str(cm.exception), "Gemini answered HTTP 400: API key [redacted] not valid")

    def test_stream_error_chunk_raises(self):
        body = ("data: " + json.dumps({"candidates": [{"content": {"parts": [{"text": "click 1 1\n"}]}}]}) +
                "\n\ndata: " + json.dumps({"error": {"message": "overloaded"}}) + "\n\n").encode()
        with FakeServer({"/v1beta/models/": (200, body, "text/event-stream")}):
            got = []
            with self.assertRaises(GeminiError):
                for t in GeminiClient(KEY).stream("s", [{"role": "user", "text": "t"}]):
                    got.append(t)
        self.assertEqual(got, ["click 1 1\n"])

    def test_transcribe(self):
        reply = {"candidates": [{"content": {"parts": [{"text": "plan", "thought": True}, {"text": " open notes \n"}]}}]}
        with FakeServer({f"/v1beta/models/{gemini.DEFAULT_MODEL}:generateContent": (200, json.dumps(reply).encode(),
                                                                             "application/json")}) as srv:
            text = GeminiClient(KEY).transcribe(b"RIFFwav", "Tamil")
        self.assertEqual(text, "open notes")
        method, path, headers, raw = srv.requests[0]
        self.assertEqual((method, headers["x-goog-api-key"]), ("POST", KEY))
        sent = json.loads(raw)
        self.assertIn("The speaker may use Tamil.", sent["contents"][0]["parts"][0]["text"])
        self.assertEqual(base64.b64decode(sent["contents"][0]["parts"][1]["inlineData"]["data"]), b"RIFFwav")
        self.assertEqual(sent["generationConfig"], {"temperature": 0})

    def test_transcribe_empty_reply(self):
        with FakeServer({"/v1beta/models/": (200, b'{"candidates": []}', "application/json")}):
            self.assertEqual(GeminiClient(KEY).transcribe(b"x"), "")

    def test_list_models(self):
        data = {"models": [{"name": "models/gemini-2.5-flash", "supportedGenerationMethods": ["generateContent"]}]}
        with FakeServer({"/v1beta/models?pageSize=200": (200, json.dumps(data).encode(), "application/json")}) as srv:
            self.assertEqual(GeminiClient(KEY).list_models(), ["gemini-2.5-flash"])
        self.assertEqual(srv.requests[0][2]["x-goog-api-key"], KEY)
        with FakeServer({"/v1beta/models": (403, b'[{"error": {"message": "denied"}}]', "application/json")}):
            with self.assertRaises(GeminiError) as cm:
                GeminiClient(KEY).list_models()
        self.assertEqual(str(cm.exception), "HTTP 403: denied")

    def test_unreachable_server(self):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        old, gemini.BASE = gemini.BASE, f"http://127.0.0.1:{port}/v1beta"
        try:
            with self.assertRaises(GeminiError) as cm:
                list(GeminiClient(KEY, timeout=5).stream("s", [{"role": "user", "text": "t"}]))
        finally:
            gemini.BASE = old
        self.assertTrue(str(cm.exception).startswith("Couldn't reach Gemini:"))
        self.assertNotIn(KEY, str(cm.exception))


if __name__ == "__main__":
    unittest.main()
