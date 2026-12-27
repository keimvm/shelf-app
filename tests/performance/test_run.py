"""Exercise the same decisions as live measurements, without a display or an app."""
from io import StringIO
import unittest
from unittest.mock import patch

import run


def timing(repeats=1, against=None):
    lines = []
    screen = dict(op="screen", hz=120)
    for build in (["current", "against"] if against else ["current"]):
        lines.append(dict(screen, build=build, launch=0))
        for i in range(repeats + 1):
            for op in ("show", "add 1", "add 10", "add 1 to 100", "take 1 of 100", "take 100 of 100",
                       *run.FRAME_OPS, *run.COMPARE_ONLY):
                line = dict(op=op, build=build, launch=0, run=i, ms=10)
                if op in run.FRAME_OPS:
                    line.update(fps=60)
                lines.append(line)
    return dict(launches=1, repeats=repeats, against=against, lines=lines, screen=screen)


def sample(record, op, index=1, build="current"):
    return next(line for line in record["lines"]
                if line["op"] == op and line["run"] == index and line["build"] == build)


def soak(kib):
    cycles = [dict(op="cycle", cycle=i, heap=10 + i * kib / 1024, footprint=30 + i, ms=10)
              for i in range(1, 21)]
    return dict(lines=cycles + [dict(op="end", cycle=20, heap=1, footprint=2)])


@patch("sys.stdout", new=StringIO())
class Decisions(unittest.TestCase):
    def test_limits(self):
        record = timing()
        sample(record, "show", 0)["ms"] = 116
        sample(record, "show")["ms"] = 50
        sample(record, "add 1", 0)["ms"] = 100
        sample(record, "add 1 to 100")["ms"] = 100
        sample(record, "take 100 of 100")["ms"] = 50
        run.report_timing(record)
        for op, index, key, value in [("show", 1, "ms", 50.01), ("add 10", 0, "ms", 100.01),
                                      ("take 1 of 100", 1, "ms", 50.01), ("close frames", 0, "fps", 59.99)]:
            with self.subTest(op=op), self.assertRaisesRegex(SystemExit, op):
                record = timing()
                sample(record, op, index)[key] = value
                run.report_timing(record)

    def test_nearest_rank_uses_the_slow_tail(self):
        record = timing(repeats=45)
        for i in (1, 2):
            sample(record, "show", i)["ms"] = 51
            sample(record, "scroll 100", i)["fps"] = 59
        run.report_timing(record)
        sample(record, "show", 3)["ms"] = 51
        sample(record, "scroll 100", 3)["fps"] = 59
        with self.assertRaises(SystemExit) as error:
            run.report_timing(record)
        self.assertIn("show", str(error.exception))
        self.assertIn("scroll 100", str(error.exception))

    def test_comparison_requires_both_thresholds_and_uses_repeated_median(self):
        record = timing(repeats=3, against="old")
        sample(record, "remove 101", 0)["ms"] = 100
        sample(record, "remove 101", 3)["ms"] = 100
        for i in (1, 2, 3):
            sample(record, "remove 101", i, "against")["ms"] = 7
            sample(record, "scroll 100", i, "against")["fps"] = 100
            sample(record, "scroll 100", i)["fps"] = 80
            sample(record, "cancel zip", i, "against")["ms"] = 2
            sample(record, "cancel zip", i)["ms"] = 3
        for i in (1, 2):
            sample(record, "remove 101", i)["ms"] = 8.4
        run.report_timing(record)
        sample(record, "remove 101")["ms"] = 8.41
        with self.assertRaisesRegex(SystemExit, "remove 101"):
            run.report_timing(record)
        for i in (1, 2):
            sample(record, "scroll 100", i)["fps"] = 79.99
        with self.assertRaisesRegex(SystemExit, "scroll 100"):
            run.report_timing(record)

    def test_invalid_measurements_cannot_pass(self):
        record = timing(against="old")
        row = sample(record, "zip 100", build="against")
        row["ms"] = float("nan")
        with self.assertRaisesRegex(SystemExit, "不正"):
            run.report_timing(record)
        record["lines"].remove(row)
        with self.assertRaisesRegex(SystemExit, "不足"):
            run.report_timing(record)
        record["lines"].append(sample(record, "show"))
        with self.assertRaisesRegex(SystemExit, "重複"):
            run.report_timing(record)

    def test_same_display_settings_are_required_across_builds(self):
        record = timing(against="old")
        record["lines"][0]["hz"] = 60
        with self.assertRaisesRegex(SystemExit, "画面条件"):
            run.report_timing(record)

    def test_many_compares_only_these_four_operations_and_requires_them_all(self):
        record = timing(against="old")
        record["many"] = True
        lines = record["lines"] = [line for line in record["lines"] if line["op"] == "screen"]
        for build in ("current", "against"):
            for op in ("receive 100", "hover 100", "receive 300", "hover 300"):
                for i in (0, 1):
                    lines.append(dict(op=op, build=build, launch=0, run=i, ms=10, rename=10, stall=9,
                                      changes=1 if build == "current" else 100))
        run.report_timing(record)
        for op, key in (("hover 300", "ms"), ("hover 100", "rename"), ("hover 300", "stall"), ("receive 300", "stall")):
            row = sample(record, op)
            row[key] += 3
            with self.subTest(op=op, key=key), self.assertRaisesRegex(SystemExit, op):
                run.report_timing(record)
            row[key] -= 3
        sample(record, "receive 100")["changes"] = 2
        with self.assertRaisesRegex(SystemExit, "一覧更新"):
            run.report_timing(record)
        sample(record, "receive 100")["changes"] = 1
        lines.remove(sample(record, "receive 100", build="against"))
        with self.assertRaisesRegex(SystemExit, "不足"):
            run.report_timing(record)

    def test_idle_mean_cpu_is_exclusive_and_peak_bytes_inclusive(self):
        states = {state: [dict(cpu=cpu, footprint=65, wakeups=1, input=False) for cpu in (0, 0.19)]
                  for state in run.IDLE_LIMITS}
        record = dict(windows=2, states=states)
        for value in states["起動しただけ"]:
            value["footprint"] = 50_000_000 / 2**20
        run.report_idle(record)
        states["100 件を置いて表示"][1]["cpu"] = 0.2
        with self.assertRaisesRegex(SystemExit, "CPU"):
            run.report_idle(record)
        states["100 件を置いて表示"][1]["cpu"] = 0.19
        states["起動しただけ"][0]["footprint"] += 1 / 2**20
        with self.assertRaisesRegex(SystemExit, "メモリ"):
            run.report_idle(record)
        del states["起動しただけ"]
        with self.assertRaisesRegex(SystemExit, "区間数"):
            run.report_idle(record)

    def test_soak_uses_only_second_half_and_excludes_the_final_wait(self):
        record = soak(20)
        record["lines"][0]["heap"] = 1000
        run.report_soak(record)
        with self.assertRaisesRegex(SystemExit, "ヒープ"):
            run.report_soak(soak(21))
        record["lines"].pop()
        with self.assertRaisesRegex(SystemExit, "不足"):
            run.report_soak(record)
        record["lines"].pop()
        with self.assertRaisesRegex(SystemExit, "20 巡"):
            run.report_soak(record)


if __name__ == "__main__":
    unittest.main()
