"""Exercise recording, counting and exporting with made-up movements. None of them says how a hand moves."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import json
import signal
import subprocess
import sys
import tempfile
import time
import unittest

import run

DISPLAYS = [dict(builtin=True, frame=[0, 0, 1512, 982], scale=2), dict(builtin=False, frame=[1512, -200, 2560, 1440], scale=2)]


def zigzag(strokes, length=60, seconds=0.1, x=100):
    """Straight strokes back and forth, with a point every 4 pt or less."""
    steps = max(2, int(length // 4) + 1)
    points = [[x, 300, 50]]
    for stroke in range(strokes):
        for _ in range(steps):
            last = points[-1]
            points.append([last[0] + (-1) ** stroke * length / steps, 300, last[2] + seconds / steps])
    return points


def line(operation, points, device="mouse"):
    return json.dumps(dict(device=device, operation=operation, movement=dict(points=points, began=0, shakes={}, displays=DISPLAYS)))


class Recordings(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def file(self, *lines):
        path = self.folder / "trials.jsonl"
        path.write_text("".join(line + "\n" for line in lines))
        return path

    def output(self, *lines, candidates=()):
        with redirect_stdout(StringIO()) as text:
            run.show(run.load([self.file(*lines)]), candidates)
        return text.getvalue()


class Recording(Recordings):
    def setUp(self):
        super().setUp()
        self.path = self.folder / "exercise.jsonl"
        subprocess.run([run.application(), "exercise", self.path], check=True)

    def test_every_trial_is_kept_once_and_judged_like_the_product(self):
        trials = run.load([self.path])
        first = [trial for trial in trials if trial["device"] == "trackpad"]
        self.assertEqual((len(first), sum(trial["kind"] == "call" for trial in first)), (run.TRIALS, run.CALLS))
        # Stopped half way, with one trial made again.
        self.assertEqual([trial["operation"] for trial in trials if trial["device"] == "mouse"],
                         [trial["operation"] for trial in first[:7]])
        self.assertEqual({trial["operation"] for trial in trials} | {run.DAILY}, set(run.OPERATIONS))
        for trial in trials:
            self.assertEqual(trial["began"], 3)
            self.assertEqual(len(trial["shakes"]), 3 if trial["kind"] == "call" else 0)
        run.verify(trials)

    def test_a_recording_that_lost_points_is_noticed(self):
        trials = run.load([self.path])
        call = next(trial for trial in trials if trial["kind"] == "call")
        del call["path"][10]
        with self.assertRaisesRegex(SystemExit, call["id"]):
            run.verify(trials)


    def test_the_observer_leaves_with_its_caller(self):
        process = subprocess.Popen([run.application(), "observe"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
        process.stdin.close()
        self.assertEqual(process.wait(timeout=20), 0)

    def test_daily_drags_survive_control_c(self):
        observer = self.folder / "Fake.app/Contents/MacOS/observer"
        observer.parent.mkdir(parents=True)
        # Reports one drag, and leaves like the real one.
        drag = json.dumps(dict(points=zigzag(8), began=0, shakes=dict(standard=71, high=55, highest=54), displays=DISPLAYS))
        observer.write_text(f"#!/bin/sh\necho '{drag}'\ncat\n")
        observer.chmod(0o755)
        script = f"""
import argparse, signal, sys
from pathlib import Path
# scripts/test.sh runs this in the background, where the shell has Control+C ignored.
signal.signal(signal.SIGINT, signal.default_int_handler)
sys.path.insert(0, {str(run.HERE.resolve())!r})
import run
run.application = lambda: Path({str(observer)!r})
run.RESULTS = Path({str(self.folder)!r})
run.daily(argparse.Namespace(device="trackpad"))
"""
        process = subprocess.Popen([sys.executable, "-B", "-c", script], stdout=subprocess.PIPE, text=True)
        try:
            while not any(path.read_text() for path in self.folder.glob("daily-*.jsonl")):
                self.assertIsNone(process.poll())
                time.sleep(0.05)
            process.send_signal(signal.SIGINT)
            text, _ = process.communicate(timeout=60)
        finally:
            process.kill()
            process.wait()
            process.stdout.close()
        self.assertEqual(process.returncode, 0)
        self.assertIn("| トラックパッド | 内蔵 1512×982（2 倍） | 標準 | 1/1（21〜100%） |", text)


class Judging(unittest.TestCase):
    def answers(self, path, *candidates):
        settings, (results,) = run.judge([path], candidates)
        return [(run.shook(result), run.margins(result, setting)) for result, setting in zip(results, settings)]

    def test_margins_tell_how_far_the_answer_is_from_changing(self):
        # Four reversals of 24 pt, the first and the last 0.6 seconds apart.
        shook, margin = self.answers(zigzag(5, length=24, seconds=0.2))[0]
        self.assertTrue(shook)
        self.assertEqual((margin["reversals"], margin["length"]), (0, 0))
        self.assertAlmostEqual(margin["window"], 0.3, delta=0.002)

        shook, margin = self.answers(zigzag(5, length=23.5, seconds=0.2))[0]
        self.assertFalse(shook)
        self.assertEqual((margin["reversals"], margin["length"], margin["window"]), (-4, -1, None))

        shook, margin = self.answers(zigzag(5, length=40, seconds=0.32))[0]
        self.assertFalse(shook)
        self.assertEqual((margin["reversals"], margin["length"]), (-1, None))
        self.assertAlmostEqual(margin["window"], -0.06, delta=0.002)

    def test_a_straight_drag_cannot_become_a_shake(self):
        for shook, margin in self.answers([[x, 300, x / 1000] for x in range(500)]):
            self.assertFalse(shook)
            self.assertEqual((margin["length"], margin["window"]), (None, None))

    def test_candidates_replace_only_the_thresholds(self):
        path = zigzag(4, length=30)
        answers = self.answers(path, run.candidate("3,24,0.9"), run.candidate("最高=5,20,1.1"))
        self.assertEqual([shook for shook, _ in answers], [False, True, True, True, False])


class Reporting(Recordings):
    def test_calls_and_ordinary_drags_are_counted_apart(self):
        text = self.output(line("shake", zigzag(8)), line("shake", zigzag(4)), line("far", zigzag(1)), line("compare", zigzag(8)),
                           line("shake", zigzag(8, x=2000), device="trackpad"), line("daily", zigzag(1)),
                           candidates=[run.candidate("3,24,0.9")])
        interval = "1/2（9〜91%）"
        rows = [[cell.strip() for cell in row.split("|")[1:-1]] for row in text.splitlines() if row.startswith("| ")]
        self.assertIn(["候補 1（標準と比べる）", "3 回", "24 pt", "0.9 秒"], rows)
        self.assertIn(["マウス", "内蔵 1512×982（2 倍）", "標準", interval, interval, "0/1（0〜79%）", ""], rows)
        self.assertIn(["マウス", "内蔵 1512×982（2 倍）", "候補 1", "2/2（34〜100%）", interval, "0/1（0〜79%）",
                       "呼び出し +1 −0、振らない操作 +0 −0、普段のドラッグ +0 −0"], rows)
        self.assertIn(["トラックパッド", "外部 2560×1440（2 倍）", "標準", "1/1（21〜100%）", "—", "—", ""], rows)
        self.assertIn(["2 つの枠で迷う", "1/1", "1/1", "1/1", "1/1"], rows)
        self.assertIn(["離れた枠へ運ぶ", "0/1", "0/1", "0/1", "0/1"], rows)
        # Four strokes make three reversals: one short of the standard sensitivity, and enough for the others.
        self.assertIn(["trials:2", "マウス", "内蔵 1512×982（2 倍）", "呼び出し", "−1 回、—、—", "", "", ""], rows)

    def test_wilson(self):
        for count, total, low, high in [(0, 10, 0, 0.278), (10, 10, 0.722, 1), (5, 10, 0.237, 0.763), (1, 1, 0.207, 1)]:
            self.assertEqual(tuple(round(value, 3) for value in run.wilson(count, total)), (low, high))

    def test_broken_lines_are_refused(self):
        good = line("far", zigzag(1))
        for bad in ["{", "[]", good.replace("mouse", "pen"), good.replace("far", "fly"), good.replace("[100, 300, 50]", "[100, 300]"),
                    good.replace("[100, 300, 50]", "[100, 300, 99]"), good.replace('"began": 0', '"began": null'),
                    good.replace('"began": 0', '"began": -1'), line("far", [])]:
            with self.subTest(bad=bad[:60]), self.assertRaisesRegex(SystemExit, "trials.jsonl:2"):
                run.load([self.file(good, bad)])

    def test_candidates_must_be_usable(self):
        for text in ["", "4", "4,20", "0,20,1", "4,0,1", "4,20,0", "4,nan,1", "4,20,nan", "低=4,20,1", "4.5,20,1"]:
            with self.subTest(text=text), self.assertRaises(run.argparse.ArgumentTypeError):
                run.candidate(text)


class Exporting(Recordings):
    def test_the_closest_on_both_sides_are_chosen(self):
        trials = run.load([self.file(line("shake", zigzag(20)), line("shake", zigzag(5)), line("far", zigzag(1)),
                                     line("small", zigzag(3)), line("search", zigzag(4)))])
        # Four strokes are enough for the higher sensitivities only.
        self.assertEqual([trial["id"][-1] for trial in run.near_the_boundary(trials, 1)], ["2", "4", "5"])

    def test_fewer_points_give_the_same_answers(self):
        # Rounded turns, points at 120 Hz, far from the origin and with an uptime of days.
        path = [[1800.3 + 30 * run.math.sin(i / 7), 640.1 + 9 * run.math.cos(i / 5), 400000.123 + i / 120] for i in range(150)]
        short, shakes = run.shortened(path)
        self.assertEqual(short[0], [0, 0, 0])
        self.assertLess(len(short), len(path) / 2)
        settings, (before, after) = run.judge([path, short])
        self.assertEqual([run.shook(result) for result in before], [run.shook(result) for result in after])
        self.assertEqual(shakes, [setting["name"] for setting, result in zip(settings, before) if run.shook(result)])

        self.assertFalse(run.same(before[0], dict(before[0], reversals=before[0]["reversals"] - 1)))
        self.assertFalse(run.same(before[0], dict(before[0], window=before[0]["window"] + 0.02)))
        self.assertFalse(run.same(before[0], {key: value for key, value in before[0].items() if key != "shake"}))

    def test_the_exported_tests_compile(self):
        output = self.folder / "RecordedShakeTests.swift"
        path = self.file(line("shake", zigzag(5)), line("small", zigzag(3)))
        with redirect_stdout(StringIO()):
            run.export(run.argparse.Namespace(files=[path], count=2, output=output))
        text = output.read_text()
        self.assertEqual(text.count("Movement(testDescription:"), 2)
        self.assertIn("shakes: [.standard, .high, .highest]", text)
        self.assertIn("shakes: []", text)
        platform = subprocess.run(["xcrun", "--show-sdk-platform-path"], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()
        compiler = subprocess.run(["xcrun", "-f", "swiftc"], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()
        run.swiftc("-typecheck", "-parse-as-library", "-I", run.judging(), "-F", platform + "/Developer/Library/Frameworks",
                   "-plugin-path", Path(compiler).parents[1] / "lib/swift/host/plugins/testing", output)


if __name__ == "__main__":
    unittest.main()
