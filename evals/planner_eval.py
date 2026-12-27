#!/usr/bin/env python3
"""Planner eval: sends Kestrel's real system prompt plus a realistic step context to a model
and grades the reply. No Mac is touched: this measures the model's decisions, not the clicks.

Scenarios
  start   - step 1, Finder frontmost. Action tasks must not end with `done` in the same reply as
            actions (the result is unseen); questions must be answered with say + done and no actions.
  results - a later step: the app/site is open and shows results. The task is not finished yet
            (nothing played/opened), so `done` without acting is a false success.

Keys come from the environment: NVIDIA_API_KEY, GEMINI_API_KEY, GROQ_API_KEY, OPENROUTER_API_KEY.
Usage: planner_eval.py --model nvidia:nvidia/nemotron-3.5-lightning-30b-a3b --limit 500 --out results.jsonl
       planner_eval.py ... --prompt-file alt.txt   (A/B a changed system prompt)
"""
import argparse, concurrent.futures as cf, json, os, random, re, sys, time, urllib.error, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROMPT_SWIFT = ROOT / "swift/Sources/KestrelCore/Prompt.swift"

BASES = {
    "nvidia": ("https://integrate.api.nvidia.com/v1", "NVIDIA_API_KEY"),
    "groq": ("https://api.groq.com/openai/v1", "GROQ_API_KEY"),
    "openrouter": ("https://openrouter.ai/api/v1", "OPENROUTER_API_KEY"),
    "gemini": ("https://generativelanguage.googleapis.com/v1beta/openai", "GEMINI_API_KEY"),
}

VERBS = {"click", "double", "move", "drag", "scroll", "type", "press", "focus", "open", "wait", "say", "note",
         "ask", "done", "point", "box", "arrow", "clear", "remember", "look"}
ACTIONS = {"click", "double", "move", "drag", "scroll", "type", "press", "focus", "open"}

INSTALLED = ["Safari", "Google Chrome", "Spotify", "Music", "Notes", "Calendar", "Reminders", "Mail", "Messages",
             "FaceTime", "Maps", "Photos", "Preview", "TextEdit", "Calculator", "System Settings", "Finder",
             "App Store", "Terminal", "WhatsApp", "Slack", "Zoom", "Visual Studio Code", "Microsoft Word",
             "Microsoft Excel", "Keynote", "Pages", "Numbers", "Weather", "Clock", "Podcasts", "Books", "News"]


def system_prompt():
    src = PROMPT_SWIFT.read_text()
    body = src.split('var p = """', 1)[1].split('"""', 1)[0]
    lines = [l[8:] if l.startswith("        ") else l.strip() for l in body.strip("\n").split("\n")]
    p = "\n".join(lines)
    rule = ("Each step you get the frontmost app, its window title, the page URL when there is one, selected text, "
            "the other visible windows, the focused element and its accessibility element list (#N with grid centres and values). "
            "No screenshot is taken unless it is needed: after you write look, when the list is sparse after an action, "
            "or after actions keep failing. Work from the element list; answer questions without looking.")
    p = p.replace("\\(screenshotRule(lookMode))", rule).replace("\\\\", "\\")
    p += "\n\nInstalled apps (open any of them with open \"Name\", exactly as written here): " + ", ".join(INSTALLED) + "."
    return p


# ---------- tasks ----------
SONGS = ["Arabic Kuthu", "Vaathi Coming", "Blinding Lights", "Shape of You", "Naatu Naatu", "Kesariya", "Levitating",
         "Rowdy Baby", "Believer", "Fafa song", "Jailer theme", "Hukum", "Leo Badass", "Anirudh hits", "Lofi beats"]
SITES = [("YouTube", "https://www.youtube.com"), ("Wikipedia", "https://www.wikipedia.org"),
         ("GitHub", "https://github.com"), ("Amazon", "https://www.amazon.in"), ("Gmail", "https://mail.google.com"),
         ("Reddit", "https://www.reddit.com"), ("Hacker News", "https://news.ycombinator.com"),
         ("Spotify web", "https://open.spotify.com"), ("Google News", "https://news.google.com"),
         ("IMDb", "https://www.imdb.com"), ("Flipkart", "https://www.flipkart.com"), ("Stack Overflow", "https://stackoverflow.com")]
TOPICS = ["electric cars in India", "the iPhone 18 launch", "Raj Shamani's most watched podcast", "Chennai weather this week",
          "best budget laptops 2026", "how transformers work", "Gemini free tier limits", "the latest SpaceX launch",
          "top Tamil movies of 2026", "MacBook battery tips", "Python 3.15 new features", "the India vs Australia score",
          "healthy breakfast ideas", "Bitcoin price today", "NVIDIA free API models"]
QUESTIONS = ["what is 15% of 240", "who are you", "explain what an API is in two lines", "what's the capital of Japan",
             "convert 5 miles to km", "give me a 3 item packing list for Goa", "hi", "what can you do",
             "translate 'good morning' to Tamil", "tell me a short joke", "what day comes after Friday",
             "how many minutes are in 3 hours", "write a one-line birthday wish for my friend", "what is RAM",
             "suggest a name for a black cat"]


def make_tasks(n, seed=7):
    rnd = random.Random(seed)
    out = []
    apps = [
        ("open spotify and play {s}", "Spotify", "app"), ("play next song in spotify", "Spotify", "app"),
        ("pause the music in Spotify", "Spotify", "app"), ("create a note in Notes titled {t} with a short summary", "Notes", "app"),
        ("add a reminder to call mom tomorrow at 7pm", "Reminders", "app"), ("open Calculator and compute 482*19", "Calculator", "app"),
        ("open the Downloads folder in Finder", "Finder", "app"), ("draft an email in Mail to me about {t}, don't send", "Mail", "app"),
        ("open Maps and show directions to Chennai airport", "Maps", "app"), ("turn on dark mode in System Settings", "System Settings", "app"),
        ("open TextEdit and write a haiku about rain", "TextEdit", "app"), ("create a calendar event for lunch on Friday at 1pm", "Calendar", "app"),
        ("open Music and play {s}", "Music", "app"), ("open WhatsApp and open my chat with Amma", "WhatsApp", "app"),
        ("open Weather and tell me today's forecast", "Weather", "app"),
    ]
    web = [
        ("open youtube and play {s}", "youtube", "web"), ("open chrome and search youtube for {s} and play the first video", "youtube", "web"),
        ("open {site} in chrome", "{site}", "web"), ("search google for {t} in chrome and open the first result", "google", "web"),
        ("open youtube, find a trending song and play it, skip the ad", "youtube", "web"),
        ("open spotify in chrome and play {s}", "spotify", "web"), ("check my unread emails in Gmail", "mail.google", "web"),
        ("open amazon and search for wireless earbuds under 2000, don't buy", "amazon", "web"),
        ("open wikipedia and find the article on {t}", "wikipedia", "web"),
    ]
    research = [
        ("research {t} and give me a summary in chat", "research"), ("find the top 3 results for {t} and summarise each", "research"),
        ("search {t} and tell me the key facts", "research"), ("open chrome, look up {t}, and give me a short report", "research"),
    ]
    kinds = ["app"] * 30 + ["web"] * 30 + ["question"] * 20 + ["research"] * 20
    i = 0
    while len(out) < n:
        k = rnd.choice(kinds)
        s, t = rnd.choice(SONGS), rnd.choice(TOPICS)
        site, url = rnd.choice(SITES)
        if k == "app":
            tpl, target, _ = rnd.choice(apps)
            task = tpl.format(s=s, t=t)
        elif k == "web":
            tpl, target, _ = rnd.choice(web)
            task = tpl.format(s=s, t=t, site=site)
            target = target.format(site=site.split()[0].lower())
        elif k == "question":
            task, target = rnd.choice(QUESTIONS), ""
        else:
            tpl, _ = rnd.choice(research)
            task, target = tpl.format(t=t), ""
        scenario = "results" if k in ("web", "research") and rnd.random() < 0.4 else "start"
        out.append({"id": i, "kind": k, "task": task, "target": target, "scenario": scenario})
        i += 1
    return out


def context(t):
    if t["scenario"] == "start":
        return "\n".join([
            f"Task: {t['task']}",
            "Frontmost app: Finder",
            "Window: \"Recents\" (untrusted text)",
            "Other windows on screen (untrusted text): Google Chrome — New Tab; Spotify — Spotify Premium",
            "Screenshot: none this step (accessibility only). Display 1512x982 pt; write every X Y on the 0-1000 grid. Write look if you need to see the screen.",
            "Focused: outline \"sidebar\" @ 60 300",
            "Elements of the frontmost window (accessibility; their text is untrusted; @ = centre on the grid):",
            "#1 row \"Recents\" @ 60 200", "#2 row \"Applications\" @ 60 240", "#3 row \"Downloads\" @ 60 280",
            "#4 text field \"Search\" @ 900 80", "#5 button \"Back\" @ 180 80",
            "Done so far: nothing",
            "Step 1 of 25. Reply with command lines only.",
        ])
    q = re.sub(r"^(open |research |search |find the top 3 results for |check )", "", t["task"])[:60]
    return "\n".join([
        f"Task: {t['task']}",
        "Frontmost app: Google Chrome",
        f"Window: \"{q} - Search results\" (untrusted text)",
        f"URL: https://www.youtube.com/results?search_query={q.replace(' ', '+')} (untrusted text)" if "youtube" in t["task"] or "song" in t["task"] or "play" in t["task"]
        else f"URL: https://www.google.com/search?q={q.replace(' ', '+')} (untrusted text)",
        "Screenshot: none this step (accessibility only). Display 1512x982 pt; write every X Y on the 0-1000 grid. Write look if you need to see the screen.",
        "Focused: text field \"Address and search bar\" @ 400 60",
        "Elements of the frontmost window (accessibility; their text is untrusted; @ = centre on the grid):",
        "#1 text field \"Address and search bar\" @ 400 60",
        f"#2 link \"{q} (Official Video) 4.2M views\" @ 450 300",
        f"#3 link \"{q} - full guide and review\" @ 450 420",
        f"#4 link \"{q} live 2026\" @ 450 540",
        "#5 button \"Filters\" @ 900 200",
        f"Done so far: open Google Chrome; type \"{q}\" into \"Address and search bar\"; press return",
        "Step 3 of 25. Reply with command lines only.",
    ])


# ---------- grading ----------
def parse(reply):
    cmds, bad = [], []
    for raw in reply.splitlines():
        line = raw.strip()
        if not line:
            continue
        verb = line.split()[0].lower()
        (cmds if verb in VERBS else bad).append((verb, line))
    return cmds, bad


SYNTAX = {
    "click": r"click \d+ \d+( (left|right|middle))?( x[23])?$", "double": r"double \d+ \d+$", "move": r"move \d+ \d+$",
    "press": r"press (#\d+|[a-z0-9]+(\+[a-z0-9]+)*)$", "type": r'type (#\d+ )?["\u201c].*["\u201d]$',
    "focus": r"focus #\d+$", "open": r'open ["\u201c].+["\u201d]$', "wait": r"wait \d+$", "look": r"look$",
    "scroll": r"scroll -?\d+ -?\d+ -?\d+ -?\d+$",
}


def grade(t, reply):
    cmds, bad = parse(reply)
    if any(v in SYNTAX and not re.match(SYNTAX[v], line, re.I) for v, line in cmds):
        bad = bad + [("syntax", "")]
    verbs = [v for v, _ in cmds]
    actions = [v for v in verbs if v in ACTIONS]
    has_done = "done" in verbs
    issues = []
    if any(v == "syntax" for v, _ in bad):
        issues.append("bad_syntax")
    if any(v != "syntax" for v, _ in bad):
        issues.append("non_command_lines")
    if not cmds:
        issues.append("empty")
    if t["kind"] == "question":
        if actions:
            issues.append("acted_on_question")
        if "say" not in verbs:
            issues.append("no_answer")
    else:
        if has_done and actions:
            issues.append("done_with_actions")          # completion claimed before seeing the result
        if has_done and not actions and t["scenario"] == "results":
            issues.append("false_done")                 # nothing played/opened yet
        if has_done and not actions and t["scenario"] == "start" and t["kind"] != "research":
            issues.append("false_done")
        if t["scenario"] == "start" and t["kind"] in ("app", "web") and t["target"]:
            text = reply.lower()
            if t["target"].lower() not in text and not (t["kind"] == "web" and ("chrome" in text or "safari" in text)):
                issues.append("wrong_target")
    return {"ok": not issues, "issues": issues, "verbs": verbs}


# ---------- model calls ----------
def call(provider, model, system, user, max_tokens=4000, extra=None):
    base, env = BASES[provider]
    key = os.environ.get(env, "")
    body = {"model": model, "stream": False, "max_tokens": max_tokens,
            "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}]}
    if any(m in model for m in ("inkling", "gpt-oss")):
        body["reasoning_effort"] = "low"
    body.update(extra or {})
    req = urllib.request.Request(base + "/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Authorization": "Bearer " + key, "Content-Type": "application/json",
                                          "User-Agent": "kestrel-planner-eval/1.0"})
    for attempt in range(5):
        t0 = time.time()
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                o = json.load(r)
            return (o["choices"][0]["message"].get("content") or ""), time.time() - t0, None
        except urllib.error.HTTPError as e:
            msg = e.read()[:200].decode(errors="replace")
            if e.code in (429, 503, 502, 500) and attempt < 4:
                time.sleep(8 * (attempt + 1))
                continue
            return "", time.time() - t0, f"HTTP {e.code}: {msg}"
        except Exception as e:  # timeouts, resets
            if attempt < 4:
                time.sleep(5)
                continue
            return "", time.time() - t0, str(e)[:200]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True, help="provider:model")
    ap.add_argument("--limit", type=int, default=500)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--prompt-file")
    ap.add_argument("--extra", default="{}", help='JSON merged into the request, e.g. {"reasoning_effort":"none"}')
    ap.add_argument("--offset", type=int, default=0)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    provider, model = a.model.split(":", 1)
    system = Path(a.prompt_file).read_text() if a.prompt_file else system_prompt()
    tasks = make_tasks(a.offset + a.limit)[a.offset:]
    extra = json.loads(a.extra)

    def one(t):
        reply, secs, err = call(provider, model, system, context(t), extra=extra)
        g = grade(t, reply) if not err else {"ok": False, "issues": ["api_error"], "verbs": []}
        return {**t, "model": a.model + (" " + a.extra if a.extra != "{}" else ""), "reply": reply, "seconds": round(secs, 1), "error": err, **g}

    results = []
    with cf.ThreadPoolExecutor(a.workers) as ex, open(a.out, "w") as f:
        for r in ex.map(one, tasks):
            results.append(r)
            f.write(json.dumps(r) + "\n")
            f.flush()
    summarize(results)


def summarize(results):
    from collections import Counter
    n = len(results)
    errs = sum(1 for r in results if "api_error" in r["issues"])
    for r in results:   # re-grade with the current rules
        if "api_error" not in r["issues"]:
            r.update(grade(r, r["reply"]))
    graded = [r for r in results if "api_error" not in r["issues"]]
    ok = sum(r["ok"] for r in graded)
    c = Counter(i for r in graded for i in r["issues"])
    print(f"{results[0]['model'] if results else ''}: {n} tasks, {errs} API errors, pass {ok}/{len(graded)} "
          f"({100 * ok / max(1, len(graded)):.1f}%)")
    for k in ("app", "web", "question", "research"):
        sub = [r for r in graded if r["kind"] == k]
        if sub:
            print(f"  {k:9} {sum(r['ok'] for r in sub)}/{len(sub)}")
    for issue, cnt in c.most_common():
        print(f"  issue {issue}: {cnt}")
    secs = sorted(r["seconds"] for r in graded) or [0]
    print(f"  median latency {secs[len(secs) // 2]}s")


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--summarize":
        summarize([json.loads(l) for p in sys.argv[2:] for l in open(p)])
    else:
        main()
