"""The harness loop (Swift: Agent.swift): stop, retry, deny feedback, caps, wait, ask, empty replies, history."""

import unittest
from unittest import mock

from kestrel.agent import Agent, Config, describe
from kestrel.commands import parse
from kestrel.gate import Element, GateContext
from kestrel.prompt import Rect, Snapshot


class Boom(Exception):
    pass


class ScriptModel:
    """Each step's reply is a string, an exception, or a list of chunks / exceptions / callables."""

    def __init__(self, replies):
        self.replies, self.calls, self.seen = list(replies), 0, []

    def stream(self, system, turns):
        self.seen.append(turns)
        reply = self.replies[self.calls] if self.calls < len(self.replies) else 'done "no more"'
        self.calls += 1
        if isinstance(reply, Exception):
            raise reply
        for chunk in ([reply] if isinstance(reply, str) else reply):
            if isinstance(chunk, Exception):
                raise chunk
            if callable(chunk):
                chunk()
                continue
            yield chunk


class Desk:
    def __init__(self, app="Notes", bundle=None, fail=None, snap_error=None):
        self.app, self.bundle, self.fail, self.snap_error = app, bundle, fail or set(), snap_error
        self.performed, self.snaps = [], 0

    def snapshot(self):
        if self.snap_error:
            raise self.snap_error
        self.snaps += 1
        return Snapshot(f"img{self.snaps}".encode(), 100, 100, Rect(0, 0, 100, 100), self.app, self.bundle,
                        elements=[Element("AXButton", "Send", x=1, y=1, id=7)])

    def gate_context(self, cmd, snap):
        return GateContext(self.app, self.bundle,
                           target=snap.element(cmd.element_id) if cmd.element_id is not None else None)

    def perform(self, cmd, snap):
        if cmd.line in self.fail:
            raise RuntimeError("nothing there")
        self.performed.append(cmd.line)


def make(replies, answer=True, desk=None, **cfg):
    desk = desk or Desk()
    model, events, asked = ScriptModel(replies), [], []

    def confirm(action, reason):
        asked.append((action, reason))
        return answer(action) if callable(answer) else answer

    conf = dict(max_turns=6, max_actions_per_turn=3, settle_seconds=0)
    conf.update(cfg)
    agent = Agent(model, desk, confirm, lambda k, t: events.append((k, t)), Config(**conf))
    return agent, model, desk, events, asked


def contexts(model):
    return [turns[-1]["text"] for turns in model.seen]


@mock.patch("kestrel.agent.time.sleep")
class AgentLoopTests(unittest.TestCase):
    def test_stop_before_run_is_cleared(self, _sleep):
        agent, model, desk, _, _ = make(['done "ok"'])
        agent.stop()
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("done", "ok"))  # run() resets the flag, like Swift

    def test_stop_during_stream(self, _sleep):
        agent, model, desk, _, _ = make([])
        model.replies = [["click 1 1\n", lambda: agent.stop(), "click 2 2\n"]]
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("stopped", "Stopped."))
        self.assertEqual(desk.performed, ["click 1 1"])

    def test_stop_while_confirming(self, _sleep):
        holder = {}

        def answer(action):
            holder["agent"].stop()
            return True

        agent, model, desk, _, _ = make(["press #7\n"], answer=answer)
        holder["agent"] = agent
        out = agent.run("t")
        self.assertEqual(out.kind, "stopped")
        self.assertEqual(desk.performed, [])

    def test_model_error_retried_once(self, sleep):
        agent, model, desk, events, _ = make([Boom("reset"), 'click 1 1\ndone "ok"'])
        out = agent.run("t")
        self.assertEqual(out.kind, "done")
        self.assertEqual(model.calls, 2)
        self.assertIn(("notice", "The model connection dropped; trying once more."), events)
        sleep.assert_any_call(1)

    def test_model_error_twice_fails(self, _sleep):
        agent, model, _, _, _ = make([Boom("down"), Boom("still down")])
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("failed", "still down"))
        self.assertEqual(model.calls, 2)

    def test_no_retry_after_an_action_ran(self, _sleep):
        agent, model, desk, _, _ = make([["click 1 1\n", Boom("cut")]])
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("failed", "cut"))
        self.assertEqual((model.calls, desk.performed), (1, ["click 1 1"]))

    def test_no_retry_after_a_command_was_read(self, _sleep):
        agent, model, _, events, _ = make([['say "hi"\n', Boom("cut")]])
        self.assertEqual(agent.run("t").kind, "failed")
        self.assertEqual(model.calls, 1)
        self.assertIn(("say", "hi"), events)

    def test_deny_ends_step_and_feeds_back(self, _sleep):
        desk = Desk("Terminal", "com.apple.Terminal")
        agent, model, desk, events, _ = make(['type "sudo rm -rf /"\nclick 1 1\n', 'done "ok"'], desk=desk)
        out = agent.run("t")
        self.assertEqual(out.kind, "done")
        self.assertEqual(desk.performed, [])
        second = contexts(model)[1]
        self.assertIn('Feedback: Refused type "sudo rm -rf /": That text is a risky shell command', second)
        self.assertTrue(any(k == "notice" and t.startswith("Blocked:") for k, t in events))

    def test_declined_confirmation_stops(self, _sleep):
        agent, _, desk, events, asked = make(["press #7\n"], answer=False)
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("stopped", "You said no to: Press \u201cSend\u201d in Notes."))
        self.assertEqual(asked[0][1], "\u201cSend\u201d can send, delete, pay, sign in or change settings.")
        self.assertIn(("status", "Waiting for your OK"), events)

    def test_max_actions_per_step(self, _sleep):
        agent, model, desk, _, _ = make(["click 1 1\nclick 2 2\nclick 3 3\nclick 4 4\nclick 5 5\n", 'done "ok"'])
        agent.run("t")
        self.assertEqual(desk.performed, ["click 1 1", "click 2 2", "click 3 3"])
        self.assertIn("Only 3 actions run per step; check the new screenshot.", contexts(model)[1])

    def test_wait_sleeps(self, sleep):
        agent, _, desk, _, _ = make(['wait 250\ndone "ok"'])
        self.assertEqual(agent.run("t").kind, "done")
        sleep.assert_any_call(0.25)
        self.assertEqual(desk.performed, [])

    def test_ask_outcome(self, _sleep):
        agent, _, desk, _, _ = make(['click 1 1\nask "Which file?"\nclick 2 2'])
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("asked", "Which file?"))
        self.assertEqual(desk.performed, ["click 1 1"])

    def test_empty_replies_fail_after_three(self, _sleep):
        agent, model, _, _, _ = make(["", "Sure, I can help!", "```\n```"])
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("failed", "The model kept replying without usable commands."))
        self.assertEqual(model.calls, 3)
        self.assertIn("Your last reply had no usable commands.", contexts(model)[1])
        self.assertIn("Ignored \"Sure, I can help!\": unknown command sure,", contexts(model)[2])

    def test_empty_counter_resets(self, _sleep):
        agent, model, _, _, _ = make(["", "", "click 1 1\n", "", "", 'done "ok"'], max_turns=10)
        self.assertEqual(agent.run("t").kind, "done")
        self.assertEqual(model.calls, 6)

    def test_open_ends_step(self, _sleep):
        agent, model, desk, events, _ = make(['open "Notes"\nclick 1 1\n', 'done "ok"'])
        agent.run("t")
        self.assertEqual(desk.performed, ['open "Notes"'])
        self.assertIn(("action", "Open Notes"), events)
        self.assertIn('Done so far: open "Notes"', contexts(model)[1])

    def test_history_keeps_only_last_image(self, _sleep):
        agent, model, _, _, _ = make(["click 1 1\n"] * 5 + ['done "ok"'], max_turns=10, history_turns=2)
        agent.run("t")
        for turns in model.seen:
            self.assertEqual(turns[-1]["role"], "user")
            self.assertTrue(turns[-1]["jpeg"])
            self.assertTrue(all(not t.get("jpeg") for t in turns[:-1]))
            self.assertLessEqual(len(turns), 5)
            self.assertEqual(turns[0]["role"], "user")
        self.assertEqual(model.seen[-1][-1]["jpeg"], b"img6")
        self.assertEqual(model.seen[3][1], {"role": "model", "text": "click 1 1\n"})

    def test_history_turns_zero_sends_only_current(self, _sleep):
        agent, model, _, _, _ = make(["click 1 1\n", 'done "ok"'], history_turns=0)
        agent.run("t")
        self.assertEqual([len(t) for t in model.seen], [1, 1])

    def test_notes_conversation_and_unknown_element(self, _sleep):
        agent, model, desk, _, _ = make(['note "id 42"\npress #99\n', 'done "ok"'])
        agent.run("send it", conversation=["User: hi", "Kestrel (done): hello"])
        first, second = contexts(model)
        self.assertIn("- User: hi", first)
        self.assertIn("Task: send it", first)
        self.assertIn("Notes: id 42", second)
        self.assertIn("#99 is not in this step's element list.", second)
        self.assertEqual(desk.performed, [])

    def test_perform_failure_and_screen_failure(self, _sleep):
        desk = Desk(fail={"click 1 1"})
        agent, model, desk, _, _ = make(["click 1 1\nclick 2 2\n", 'done "ok"'], desk=desk)
        agent.run("t")
        self.assertEqual(desk.performed, [])
        self.assertIn("click 1 1 failed: nothing there", contexts(model)[1])
        agent, _, _, _, _ = make(['done "x"'], desk=Desk(snap_error=OSError("no permission")))
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("failed", "I couldn't read the screen: no permission"))

    def test_out_of_steps_and_settle(self, sleep):
        agent, _, _, _, _ = make(["click 1 1\n"] * 10, max_turns=2, settle_seconds=0.5)
        out = agent.run("t")
        self.assertEqual((out.kind, out.text), ("out_of_steps", "2"))
        self.assertEqual(sleep.call_args_list.count(mock.call(0.5)), 2)

    def test_reply_without_final_newline(self, _sleep):
        agent, _, desk, _, _ = make([["click 1", " 1\ndo", 'ne "fin', 'ished"']])
        out = agent.run("t")
        self.assertEqual((out.kind, out.text, desk.performed), ("done", "finished", ["click 1 1"]))


class DescribeConfigTests(unittest.TestCase):
    def test_describe_every_verb(self):
        ctx = GateContext("Mail", target=Element("AXButton", "  Send  "))
        plain = GateContext("")
        cases = [
            ("move 1 1", ctx, "Move the pointer"), ("click 1 1", ctx, "Click \u201cSend\u201d in Mail"),
            ("double 1 1", plain, "Double-click a spot"), ("click 1 1 right", plain, "Right-click a spot"),
            ("drag 1 1 2 2", plain, "Drag to a spot"), ("scroll 1 1 0 5", ctx, "Scroll in Mail"),
            ('type "a\nb"', ctx, "Type \u201ca\u23ceb\u201d in Mail"),
            ('type #2 "x"', plain, "Type \u201cx\u201d into a field"), ("press cmd+shift+t", ctx,
                                                                         "Press shift+cmd+t in Mail"),
            ("press #2", plain, "Press a control"), ("focus #2", ctx, "Focus \u201cSend\u201d in Mail"),
            ('open "Notes"', ctx, "Open Notes"), ("wait 300", ctx, "Wait 300 ms"), ('say "hi"', ctx, "hi"),
            ("done", ctx, ""),
        ]
        for line, c, want in cases:
            self.assertEqual(describe(parse(line.replace("\n", "\\n")), c), want, line)
        self.assertEqual(describe(parse('type "' + "a" * 100 + '"'), plain), "Type \u201c" + "a" * 80 + "\u2026\u201d")

    def test_config_bounds_match_swift(self):
        c = Config(max_turns=0, max_actions_per_turn=0, settle_seconds=-1, history_turns=-2)
        self.assertEqual((c.max_turns, c.max_actions_per_turn, c.settle_seconds, c.history_turns), (1, 1, 0.0, 0))
        self.assertEqual(Config(max_turns=999).max_turns, 200)
        self.assertEqual(Config().max_turns, 25)


if __name__ == "__main__":
    unittest.main()
