"""Failure cases for the test runner and its probes. No Xcode build or desktop required."""
from contextlib import redirect_stderr
from io import StringIO
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from probe import paused_probe, read_report

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))
from test_runner import options, plan_command, selection, verify


class DeveloperTools(unittest.TestCase):
    def test_explicit_xcode_and_custom_sdk_are_preserved(self):
        variables = {"DEVELOPER_DIR": "/Other Xcode.app/Contents/Developer", "SDKROOT": "/Custom SDK"}
        output = subprocess.check_output(
            [SCRIPTS / "with-xcode.sh", "/bin/sh", "-c", 'echo "$DEVELOPER_DIR"; echo "$SDKROOT"'],
            env=variables, text=True)
        self.assertEqual(output.splitlines(), list(variables.values()))

    def test_vm_log_keeps_input_arguments_and_each_exit_code(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "scripts").mkdir()
            script = shutil.copy(SCRIPTS / "vm-check.sh", root / "scripts")
            vm = root / ".local/bin/macvm"
            vm.parent.mkdir(parents=True)
            vm.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\ncat >&2\nexit "$code"\n')
            vm.chmod(0o700)
            for code in (0, 4, 125):
                result = subprocess.run([script, "run", "--stdin", "--", "two words"],
                                        env={"HOME": folder, "PATH": "/usr/bin:/bin", "code": str(code)},
                                        input=f"input {code}\n", text=True, capture_output=True)
                self.assertEqual(result.returncode, code)
            logs = [file.read_text() for file in (root / "build").iterdir()]
            self.assertCountEqual(logs, [f"run\n--stdin\n--\ntwo words\ninput {c}\n" for c in (0, 4, 125)])


class Options(unittest.TestCase):
    def test_only_a_vm_or_ci_runs_screen_tests_by_default(self):
        for env, group in [({}, "normal"), ({"MACVM": "1"}, "all"), ({"GITHUB_ACTIONS": "true"}, "all")]:
            with self.subTest(env=env), patch.dict("os.environ", env, clear=True):
                self.assertEqual(options([]), (group, 1, []))
                self.assertEqual(options(["--repeat", "2", "normal"]), ("normal", 2, []))
                self.assertEqual(options(["Shelf"]), ("focused", 1, ["Shelf"]))

    def test_bad_repeat_or_mixed_modes_fail_before_building(self):
        for args in [["--repeat", "2"], ["--repeat", "0", "gui"], ["--repeat", "-2", "all"],
                     ["gui", "Shelf"], ["Shelf", "promises"], ["-unknown"]]:
            with self.subTest(args=args), redirect_stderr(StringIO()), self.assertRaises(SystemExit) as result:
                options(args)
            self.assertEqual(result.exception.code, 2)


class Selection(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.folder = Path(work.name)
        (self.folder / "Screen").mkdir()
        (self.folder / "Screen/Panel.swift").write_text("@Test func show() {}")
        (self.folder / "Shelf.swift").write_text("// @Test is ignored\n@Test func put() {}\n@MainActor @Test func undo() {}")
        self.names = {"Panel/show()", "Shelf/put()", "Shelf/undo()"}
        self.enabled = [{"identifier": "ShelfTests/" + name} for name in self.names]
        self.plan = {"enabledTests": self.enabled, "disabledTests": []}

    def select(self, group, *selectors):
        return selection({"errors": [], "values": [self.plan]}, self.folder, group, selectors)

    def test_plan_checks_suite_names_before_building_and_keeps_the_group_together(self):
        self.assertEqual(plan_command(self.folder, ["Shelf"]), "scripts/test.sh Shelf")
        self.assertEqual(plan_command(self.folder, ["--repeat", "2", "Shelf", "Panel"]),
                         "macvm test --repeat 2 Shelf Panel")
        with self.assertRaisesRegex(ValueError, "Paanel.*Panel"):
            plan_command(self.folder, ["Shelf", "Paanel"])
        for args in ([], ["all"], ["Shelf/put()"]):
            with self.assertRaises(ValueError):
                plan_command(self.folder, args)

    def test_groups_cover_the_inventory_exactly_once(self):
        self.assertEqual(self.select("normal"), {"Shelf/put()", "Shelf/undo()"})
        self.assertEqual(self.select("gui"), {"Panel/show()"})
        self.assertEqual(self.select("all"), self.names)
        self.assertEqual(self.select("focused", "Shelf", "Panel/show()"), self.names)
        with self.assertRaisesRegex(ValueError, "typo"):
            self.select("focused", "Shelf", "Panel/typo()")

    def test_disabled_duplicate_or_missing_methods_cannot_hide_behind_a_total(self):
        self.plan["disabledTests"] = [self.enabled[0]]
        with self.assertRaises(ValueError):
            self.select("all")
        self.plan["disabledTests"] = []
        self.enabled.append(self.enabled[0])
        with self.assertRaises(ValueError):
            self.select("normal")
        self.enabled.pop()
        self.enabled[:] = [t for t in self.enabled if "Panel/" not in t["identifier"]]
        self.enabled.append({"identifier": "ShelfTests/Shelf/extra()"})
        with self.assertRaises(ValueError):
            self.select("normal")

    def test_screen_fixture_in_normal_tests_is_an_error(self):
        (self.folder / "Screen/CatsFixture.swift").write_text("class CatsFixture {}")
        (self.folder / "Helper.swift").write_text("class Helper: CatsFixture {}")
        with self.assertRaisesRegex(ValueError, "Screen"):
            self.select("normal")


class Results(unittest.TestCase):
    def test_the_whole_suite_must_run_once(self):
        a = {"nodeIdentifier": "Shelf/put()", "result": "Passed"}
        b = {"nodeIdentifier": "Shelf/undo()", "result": "Passed"}
        selected = {a["nodeIdentifier"], b["nodeIdentifier"]}
        self.assertEqual(verify([a, b], selected, 1), 2)
        for actual in ([], [a], [a, b, a], [a, b | {"result": "Skipped"}], [a, b, a | {"nodeIdentifier": "Extra/test()"}]):
            with self.subTest(actual=actual), self.assertRaises(ValueError):
                verify(actual, selected, 1)

    def test_each_argument_needs_every_successful_repetition(self):
        name = "Shelf/remove(id:)"
        case = {"nodeType": "Arguments", "name": "A", "result": "Passed"}
        test = {"nodeIdentifier": name, "result": "Passed"}
        with self.assertRaises(ValueError):
            verify([test], {name}, 1)
        single = case | {"nodeIdentifierURL": "test://a"}
        self.assertEqual(verify([test | {"children": [single]}], {name}, 1), 1)
        with self.assertRaisesRegex(ValueError, "重複"):
            verify([test | {"children": [single, single]}], {name}, 1)

        def repeated(label, *iterations):
            return case | {"name": label, "children": [
                {"nodeType": "Repetition", "nodeIdentifier": str(i), "nodeIdentifierURL": f"test://{label}?i={i}",
                 "result": "Passed"} for i in iterations]}

        first = repeated("A", 1, 2)
        self.assertEqual(verify([test | {"children": [first, repeated("B", 1, 2)]}], {name}, 2), 4)
        with self.assertRaisesRegex(ValueError, "重複"):
            verify([test | {"children": [first, first]}], {name}, 2)
        failed = repeated("B", 1, 2)
        failed["children"][1]["result"] = "Failed"
        for second in [repeated("B", 1), repeated("B", 1, 1), failed]:
            with self.assertRaisesRegex(ValueError, "B"):
                verify([test | {"children": [first, second]}], {name}, 2)


class Probe(unittest.TestCase):
    def test_only_a_run_with_input_still_held_sends_a_release(self):
        # Record the commands without launching apps, posting events or stopping processes.
        script = """
            . "$1"
            unregister_input_apps() { echo "$1"; }
            mode=$2 build=$PWD record=$PWD driver_pid=
            finish_input_run
        """
        with tempfile.TemporaryDirectory() as work:
            driver = Path(work, "driver")
            driver.write_text('#!/bin/sh\necho "$1"\n')
            driver.chmod(0o700)
            for marker in ("held", "left-button-down", None):
                if marker:
                    Path(work, marker).touch()
                for mode in ("check", "run"):
                    actions = subprocess.check_output(
                        ["/bin/sh", "-eu", "-c", script, "test", Path(__file__).resolve().with_name("input.sh"), mode],
                        cwd=work, text=True, env={"PATH": work})
                    self.assertEqual(actions.splitlines(), ["release", "stop"] if marker and mode == "run" else ["stop"])
                if marker:
                    Path(work, marker).unlink()

    def test_readiness_requires_a_complete_matching_line(self):
        read, write = os.pipe()
        with os.fdopen(read, "rb") as source, os.fdopen(write, "wb", buffering=0) as sender:
            sender.write(b"already\nready")
            with self.assertRaises(TimeoutError):
                read_report(source, b"ready\n", timeout=0.02)
            sender.close()
            with self.assertRaises(RuntimeError):
                read_report(source, b"ready\n")

    def test_normal_exit_is_not_a_simulated_crash(self):
        with self.assertRaisesRegex(RuntimeError, "終了コード 0"):
            with paused_probe(sys.executable, "-c", "print('ready')", crash=True) as (process, _):
                process.wait(timeout=5)


if __name__ == "__main__":
    unittest.main()
