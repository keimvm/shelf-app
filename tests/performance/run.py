#!/usr/bin/python3
"""Measure a Release build of Okineko, and compare it with another commit."""
from datetime import datetime
from pathlib import Path
from statistics import mean, median
import argparse
import ctypes
import hashlib
import json
import math
import os
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

os.chdir(Path(__file__).resolve().parents[2])
HERE = Path("tests/performance")
BUILD = Path("build/performance").resolve()
BUNDLE_ID = "dev.keimvm.OkinekoPerformance"
BOARDS = BUNDLE_ID + "."
ARCH = os.uname().machine

RESULTS = BUILD / "results"


# Reference Mac, measurement boundaries and exclusions: docs/verification.md §44.
# (worst first use, repeated P95 in ms or P5 in fps)
FRAME_OPS = ("show frames", "open frames", "scroll 100", "close frames")
LIMITS = {
    ("show", "ms"): (None, 50),
    **{(op, "ms"): (100, 100) for op in ("add 1", "add 10", "add 1 to 100")},
    **{(op, "ms"): (50, 50) for op in ("take 1 of 100", "take 100 of 100")},
    **{(op, "fps"): (60, 60) for op in FRAME_OPS},
}
COMPARE_ONLY = ("add 1 to 1 (duplicate)", "add 100", "remove 101", "add long text", "preview long text",
                "cover movie", "cover pdf", "add 1 to 20 photos", "undo 1 of 21 photos", "zip 100", "zip 60 MiB",
                "cancel zip", "remove while loading")
MANY_OPS = {
    **{f"receive {count}": ("ms", "stall") for count in (100, 300)},
    **{f"hover {count}": ("ms", "rename", "stall") for count in (100, 300)},
}
# Average CPU must be strictly below the limit. Footprint is recorded in MiB.
IDLE_LIMITS = {"起動しただけ": (0.1, 50_000_000 / 2**20), "100 件を置いて非表示": (0.1, None),
               "100 件を置いて表示": (0.1, None)}
SOAK_LIMIT = 20  # KiB of heap in use per cycle, second half.


class Usage(ctypes.Structure):
    """rusage_info_v4 of <sys/resource.h>"""
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
        "user_time system_time pkg_idle_wkups interrupt_wkups pageins wired_size resident_size phys_footprint "
        "proc_start_abstime proc_exit_abstime child_user_time child_system_time child_pkg_idle_wkups "
        "child_interrupt_wkups child_pageins child_elapsed_abstime diskio_bytesread diskio_byteswritten "
        "cpu_time_qos_default cpu_time_qos_maintenance cpu_time_qos_background cpu_time_qos_utility "
        "cpu_time_qos_legacy cpu_time_qos_user_initiated cpu_time_qos_user_interactive billed_system_time "
        "serviced_system_time logical_writes lifetime_max_phys_footprint instructions cycles billed_energy "
        "serviced_energy interval_max_phys_footprint runnable_time").split()]


libc = ctypes.CDLL(None, use_errno=True)
timebase = (ctypes.c_uint32 * 2)()
libc.mach_timebase_info(timebase)


def usage(pid):
    """CPU seconds, footprint in MiB and wakeups of another process, read without attaching to it."""
    info = Usage()
    if libc.proc_pid_rusage(pid, 4, ctypes.byref(info)):
        raise ProcessLookupError(pid)
    cpu = (info.user_time + info.system_time) * timebase[0] / timebase[1] / 1e9
    return dict(time=time.monotonic(), cpu=cpu, footprint=info.phys_footprint / 2**20,
                peak=info.lifetime_max_phys_footprint / 2**20, wakeups=info.pkg_idle_wkups + info.interrupt_wkups)


def seconds_since_input():
    graphics = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    graphics.CGEventSourceSecondsSinceLastEventType.restype = ctypes.c_double
    return graphics.CGEventSourceSecondsSinceLastEventType(0, ctypes.c_uint32(0xFFFFFFFF))


def output(*command):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def check(options):
    """scripts/test.sh runs this, so that a change to the shelf cannot leave the measurement broken."""
    subprocess.run([sys.executable, "-B", HERE / "test_run.py"], check=True)
    target = ["-target", ARCH + "-apple-macos26.0"]
    subprocess.run(["scripts/build-check.sh", "--typecheck", "--comparison", "Shelf", *target, "--",
                    *sorted(Path("Shelf/Drag").glob("*.swift")), "ShelfTests/Support/DeferredPromiseReceiver.swift",
                    HERE / "Measurement.swift"], check=True)
    subprocess.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "6", "-parse-as-library", *target,
                    HERE / "Samples.swift"], check=True)
    print("性能の計測コードは現在のシェルフに対応しています。")


def build(ref=None):
    """Build the product with Measurement.swift added. It stays idle unless OKINEKO_MEASURE is set."""
    label = output("git", "rev-parse", "--short", ref) if ref else "current"
    source = BUILD / label
    shutil.rmtree(source, ignore_errors=True)
    source.mkdir(parents=True)
    if ref:
        with tempfile.TemporaryFile() as archive:
            subprocess.run(["git", "archive", ref, "Shelf", "Shelf.xcodeproj"], check=True, stdout=archive)
            archive.seek(0)
            with tarfile.open(fileobj=archive) as tar:
                tar.extractall(source)
    else:
        for folder in ["Shelf", "Shelf.xcodeproj"]:
            shutil.copytree(folder, source / folder)
    subprocess.run([sys.executable, "tests/prepare.py", "performance", source / "Shelf"], check=True)
    subprocess.run(["xcodebuild", "-quiet", "-project", source / "Shelf.xcodeproj", "-scheme", "Shelf",
                    "-configuration", "Release", "-destination", "platform=macOS,arch=" + ARCH,
                    "-derivedDataPath", source / "dd", "-clonedSourcePackagesDirPath", BUILD / "packages",
                    "build", "ONLY_ACTIVE_ARCH=YES", "PRODUCT_BUNDLE_IDENTIFIER=" + BUNDLE_ID],
                   check=True, stdout=sys.stderr)
    app = source / "dd/Build/Products/Release/Okineko.app"
    if output("plutil", "-extract", "CFBundleIdentifier", "raw", app / "Contents/Info.plist") != BUNDLE_ID:
        raise SystemExit("計測専用の Bundle ID になっていません。")
    return app / "Contents/MacOS/Okineko"


def make_samples():
    source = HERE / "Samples.swift"
    folder = BUILD / ("samples-" + hashlib.sha256(source.read_bytes()).hexdigest()[:12])
    tool = folder / "samples"
    if not (folder / "movie.mp4").exists():
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir(parents=True)
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
                        "-target", ARCH + "-apple-macos26.0", source, "-o", tool], check=True)
        subprocess.run([tool, "make", folder], check=True)
    return tool, folder


def digests(folder):
    def entry(path):
        return dict(name=path.name, sha256=hashlib.sha256(path.read_bytes()).hexdigest())
    small = [entry(path) for path in sorted((folder / "small").iterdir())]
    return dict(files100=small, files10=small[:10], files1=[entry(folder / "extra.txt")],
                text=[entry(folder / "long.txt")], movie=[entry(folder / "movie.mp4")],
                pdf=[entry(folder / "report.pdf")],
                photos=[entry(path) for path in sorted((folder / "photos").iterdir())], photo=[entry(folder / "photo.jpg")],
                large=[entry(path) for path in sorted((folder / "large").iterdir())])


class Session:
    """Offers the samples to every launch, and checks at the end that none of the originals changed."""

    def __init__(self, *, offer_samples=True):
        self.offer_samples = offer_samples
        self.samples = {}

    def __enter__(self):
        if not self.offer_samples:
            return self
        self.tool, self.folder = make_samples()
        self.samples = digests(self.folder)
        self.source = subprocess.Popen([self.tool, "offer", self.folder, BOARDS], text=True,
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        if self.source.stdout.readline() != "ready\n":
            raise SystemExit("試料をペーストボードに置けませんでした。")
        return self

    def __exit__(self, *error):
        if not self.offer_samples:
            return
        self.source.communicate()
        if digests(self.folder) != self.samples:
            raise SystemExit("原本の試料が変わりました。")

    def launch(self, binary, mode=None):
        environment = dict(os.environ)
        if mode:
            environment.update(OKINEKO_MEASURE=mode, OKINEKO_BOARDS=BOARDS, OKINEKO_SAMPLES=json.dumps(self.samples))
        # Leave the shortcut to the installed app. The daily update check is not part of any measurement.
        return subprocess.Popen([binary, "-newShelfHotKey", "{}", "-SUEnableAutomaticChecks", "NO"],
                                env=environment, stdout=subprocess.PIPE, text=True)

    def lines(self, binary, mode):
        with self.launch(binary, mode) as process:
            try:
                for line in process.stdout:
                    yield process, json.loads(line)
            finally:
                if process.poll() is None:
                    process.terminate()
        if process.returncode:
            raise SystemExit(f"計測中に終了しました（終了コード {process.returncode}）。")


def screen_locked_or_off():
    root = plistlib.loads(subprocess.run(["ioreg", "-a", "-n", "Root", "-d1"], check=True, stdout=subprocess.PIPE).stdout)
    graphics = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    return any(user.get("CGSSessionScreenIsLocked") for user in root["IOConsoleUsers"]) or bool(
        graphics.CGDisplayIsAsleep(graphics.CGMainDisplayID()))


def check_screen():
    """Nothing is drawn, and the display link does not run, while the screen is locked or off."""
    if screen_locked_or_off():
        raise SystemExit("画面がロックされているか、消えています。ロックを解除してから実行してください。")


def environment():
    return dict(date=datetime.now().astimezone().isoformat(timespec="seconds"), commit=output("git", "rev-parse", "--short", "HEAD"),
                changed=bool(output("git", "status", "--porcelain", "Shelf", "Shelf.xcodeproj", HERE)),
                macos=output("sw_vers", "-productVersion") + " (" + output("sw_vers", "-buildVersion") + ")",
                xcode=output("xcodebuild", "-version").replace("\n", " "), model=output("sysctl", "-n", "hw.model"),
                chip=output("sysctl", "-n", "machdep.cpu.brand_string"), memory=int(output("sysctl", "-n", "hw.memsize")) // 2**30,
                power=output("pmset", "-g", "batt").splitlines()[0], load=os.getloadavg()[0])


def save(name, result):
    RESULTS.mkdir(parents=True, exist_ok=True)
    path = RESULTS / f"{name}-{datetime.now():%Y%m%d-%H%M%S}.json"
    path.write_text(json.dumps(result, ensure_ascii=False, indent=1))
    print(f"\n記録: {path}")


def slope(xs, ys):
    """Of the least squares line. statistics.linear_regression is missing from the Python of Xcode."""
    x, y = mean(xs), mean(ys)
    return sum((a - x) * (b - y) for a, b in zip(xs, ys)) / sum((a - x) ** 2 for a in xs)


def percentile(values, share):
    """The nearest-rank percentile, so that it is always a measured value."""
    values = sorted(values)
    return values[max(0, -(-len(values) * share // 100) - 1)]


def table(head, rows):
    print("\n| " + " | ".join(head) + " |\n|" + "---|" * len(head))
    for row in rows:
        print("| " + " | ".join(str(cell) for cell in row) + " |")


def finish(failures):
    if failures:
        raise SystemExit("\n基準を超えました。\n" + "\n".join(f"- {failure}" for failure in failures))
    print("\n判定対象の基準をすべて満たしました。")


def measured(line, key):
    value = line.get(key)
    if type(value) not in (int, float) or not math.isfinite(value) or value < 0:
        raise SystemExit(f"{key} の測定値が不正です。")
    return value


def timing(options):
    if not options.many:
        check_screen()
    binaries = {"current": build()}
    if options.against:
        binaries["against"] = build(options.against)
    mode = "many" if options.many else "timing"
    record = dict(environment(), launches=options.launches, repeats=options.repeats, against=options.against,
                  many=options.many, lines=[])
    with Session(offer_samples=not options.many) as session:
        # Alternating the builds spreads any change in the Mac's load over both.
        for launch in range(options.launches):
            for name, binary in binaries.items():
                if not options.many:
                    check_screen()
                for _, line in session.lines(binary, f"{mode} {options.repeats}"):
                    if line["op"] == "screen":
                        if options.many:
                            line["lockedOrOff"] = screen_locked_or_off()
                        record["screen"] = line
                    record["lines"].append(dict(line, launch=launch, build=name))
                print(f"起動 {launch + 1}/{options.launches} {name}", file=sys.stderr)
    save(mode, record)
    report_timing(record)


def timing_results(record):
    launches, repeats = record["launches"], record["repeats"]
    if launches < 1 or repeats < 1:
        raise SystemExit("起動と反復がそれぞれ 1 回以上必要です。")
    builds = ("current", "against") if record["against"] else ("current",)
    results = {name: {} for name in builds}
    # Every metric must cover every (launch, run) exactly once in both builds.
    expected = {(launch, run) for launch in range(launches) for run in range(repeats + 1)}
    screens = set()
    for line in record["lines"]:
        op = line["op"]
        if op == "screen":
            launch = line["build"], line["launch"]
            screen = {k: v for k, v in line.items() if k not in ("build", "launch")}
            if launch in screens or screen != record["screen"]:
                raise SystemExit("起動ごとの画面条件が一致しません。")
            screens.add(launch)
            continue
        if op == "hidden":
            continue
        if record.get("many"):
            keys = MANY_OPS[op]
            if op.startswith("receive ") and line["build"] == "current" and measured(line, "changes") != 1:
                raise SystemExit(f"{op} の一覧更新が 1 回にまとまっていません。")
        else:
            keys = ("ms", "fps") if op in FRAME_OPS else ("ms",)
        for key in keys:
            samples = results[line["build"]].setdefault((op, key), {})
            index = line["launch"], line["run"]
            if index in samples:
                raise SystemExit(f"{op} の記録が重複しています。")
            samples[index] = measured(line, key)

    if screens != {(name, launch) for name in builds for launch in range(launches)}:
        raise SystemExit("画面条件の記録が不足しています。")
    required = set().union(*results.values())
    if record.get("many"):
        required.update((op, key) for op, keys in MANY_OPS.items() for key in keys)
    else:
        required.update(LIMITS)
        required.update((op, "ms") for op in COMPARE_ONLY)
    for name, metrics in results.items():
        for metric in required:
            if metrics.get(metric, {}).keys() != expected:
                raise SystemExit(f"{name} の {metric[0]} の記録が不足しています。")
    return results


def report_timing(record):
    results = timing_results(record)
    failures = []
    print("\n" + ", ".join(f"{key}: {value}" for key, value in record.items() if key != "lines"))
    rows, comparison = [], []
    for (op, key), samples in results["current"].items():
        first = [v for (_, run), v in samples.items() if not run]
        repeated = [v for (_, run), v in samples.items() if run]
        low = key == "fps"
        worst = (min(first), percentile(repeated, 5)) if low else (max(first), percentile(repeated, 95))
        limits = LIMITS.get((op, key), (None, None))
        after = median(repeated)
        rows.append([op, key, f"{median(first):.1f}", f"{worst[0]:.1f}", limits[0] or "",
                     f"{after:.1f}", f"{worst[1]:.1f}", limits[1] or ""])
        for label, value, limit in zip(["初回の最悪値", "反復の P5" if low else "反復の P95"], worst, limits):
            if limit is not None and (value < limit if low else value > limit):
                failures.append(f"{op}: {label} {value:.3f} {key}（基準 {limit} {key}）")
        if record["against"]:
            old = results["against"][op, key]
            before = median(v for (_, run), v in old.items() if run)
            worse = before - after if low else after - before
            threshold = max(1, before * 0.2)
            # A delta exactly on the boundary (e.g. 7.0 to 8.4 ms) can round up.
            slower = worse > threshold and not math.isclose(worse, threshold, rel_tol=1e-12)
            change = f"{(after / before - 1) * 100:+.0f}%" if before else "—"
            comparison.append([op, key, f"{before:.1f}", f"{after:.1f}", change, "低下" if slower else ""])
            if slower:
                failures.append(f"{op}: 反復の中央値が {before:.2f} から {after:.2f} {key} に悪化")
    table(["操作", "単位", "初回の中央値", "初回の最悪", "基準", "反復の中央値", "反復の遅い側 5% 境界", "基準"], rows)

    if comparison:
        table(["操作", "単位", record["against"], "現在", "差", "判定"], comparison)
    finish(failures)


def windows(pid, count, seconds):
    """Uses of the process over consecutive windows, and whether anyone touched the Mac meanwhile."""
    result = []
    before = usage(pid)
    for _ in range(count):
        time.sleep(seconds)
        after = usage(pid)
        elapsed = after["time"] - before["time"]
        result.append(dict(cpu=(after["cpu"] - before["cpu"]) / elapsed * 100, footprint=after["footprint"],
                           wakeups=(after["wakeups"] - before["wakeups"]) / elapsed, input=seconds_since_input() < seconds))
        before = after
    return result


def idle(options):
    check_screen()
    binary = build()
    record = dict(environment(), states={}, windows=options.windows)
    with Session() as session:
        for state, mode in [("起動しただけ", None), ("100 件を置いて非表示", "idle hidden"), ("100 件を置いて表示", "idle visible")]:
            process = session.launch(binary, mode)
            try:
                if mode:
                    while json.loads(process.stdout.readline())["op"] != "ready":
                        pass
                time.sleep(20)
                values = windows(process.pid, options.windows, 10)
            finally:
                process.terminate()
                process.wait()
            record["states"][state] = values
    save("idle", record)
    report_idle(record)


def report_idle(record):
    rows, failures = [], []
    for state, (cpu_limit, memory_limit) in IDLE_LIMITS.items():
        values = record["states"].get(state, [])
        if not values or len(values) != record.get("windows", 12):
            raise SystemExit(f"{state} の区間数が不正です。")
        cpu = [measured(value, "cpu") for value in values]
        average = mean(cpu)
        memory = max(measured(value, "footprint") for value in values)
        rows.append([state, f"{average:.3f}", f"{max(cpu):.3f}",
                     f"{mean(value['wakeups'] for value in values):.1f}", f"{memory:.1f}",
                     f"{sum(value['input'] for value in values)}/{len(values)}"])
        if average >= cpu_limit:
            failures.append(f"{state}: CPU の平均 {average:.4f}%（基準 {cpu_limit}% 未満）")
        if memory_limit is not None and memory > memory_limit:
            failures.append(f"{state}: メモリ {memory:.3f} MiB（基準 {memory_limit:.3f} MiB 以内）")
    print("\n" + ", ".join(f"{key}: {value}" for key, value in record.items() if key != "states"))
    table(["状態", "CPU の平均 (%)", "10 秒ごとの最大 (%)", "起床 (回/秒)", "メモリの最大 (MiB)", "入力のあった区間"], rows)
    finish(failures)


def soak(options):
    check_screen()
    binary = build()
    record = dict(environment(), lines=[])
    with Session() as session:
        for _, line in session.lines(binary, f"soak {options.minutes * 60:g} {options.pause:g}"):
            record["lines"].append(dict(line, time=time.time()))
            if line["op"] == "cycle" and line["cycle"] % 10 == 0:
                print(f"{line['cycle']:.0f} 巡: ヒープ {line['heap']:.1f} MiB, メモリ {line['footprint']:.1f} MiB", file=sys.stderr)
    save("soak", record)
    report_soak(record)


def report_soak(record):
    cycles = [line for line in record["lines"] if line["op"] == "cycle"]
    if len(cycles) < 20:
        raise SystemExit("増加傾向を調べるには 20 巡以上が必要です。時間を延ばしてください。")
    end = record["lines"][-1]
    if (end["op"] != "end" or end["cycle"] != len(cycles)
            or any(line["cycle"] != i for i, line in enumerate(cycles, 1))):
        raise SystemExit("巡回中または終了後の記録が不足しています。")
    half = len(cycles) // 2
    rows, failures = [], []
    for label, key in [("使用中のヒープ", "heap"), ("メモリ", "footprint")]:
        values = [measured(line, key) for line in cycles]
        growth = slope(range(half, len(cycles)), values[half:]) * 1024
        rows.append([label, f"{values[0]:.1f}", f"{values[half]:.1f}", f"{values[-1]:.1f}",
                     f"{measured(end, key):.1f}", f"{growth:+.2f}"])
        if key == "heap" and growth > SOAK_LIMIT:
            failures.append(f"使用中のヒープが 1 巡に {growth:.2f} KiB ずつ増えています（基準 {SOAK_LIMIT} KiB）")
    table(["", "1 巡目 (MiB)", "中間 (MiB)", "最終巡 (MiB)", "待機後 (MiB)", "後半の傾き (KiB/巡)"], rows)
    print(f"\n{len(cycles)} 巡。1 巡の時間は最初の 10 巡の中央値 {median(line['ms'] for line in cycles[:10]):.0f} ms、"
          f"最後の 10 巡 {median(line['ms'] for line in cycles[-10:]):.0f} ms。")
    finish(failures)


def watch(options):
    """Follow the Okineko in daily use. This only reads the counters that the system keeps for it."""
    pid = options.pid
    if not pid:
        found = subprocess.run(["pgrep", "-x", "Okineko"], stdout=subprocess.PIPE, text=True).stdout.split()
        if len(found) != 1:
            raise SystemExit(f"起動中の Okineko が {len(found)} 件あります。--pid で指定してください。")
        pid = int(found[0])
    RESULTS.mkdir(parents=True, exist_ok=True)
    path = RESULTS / f"watch-{pid}-{datetime.now():%Y%m%d-%H%M%S}.jsonl"
    print(f"PID {pid} を {options.hours:g} 時間、{options.interval:g} 秒ごとに記録します。Control+C でも集計します。\n記録: {path}", flush=True)
    end = time.time() + options.hours * 3600
    with path.open("w", buffering=1) as file:
        try:
            while True:
                file.write(json.dumps(dict(usage(pid), date=time.time())) + "\n")
                if time.time() >= end:
                    break
                time.sleep(min(options.interval, max(0, end - time.time())))
        except ProcessLookupError:
            print("アプリが終了しました。")
        except KeyboardInterrupt:
            print()
    report(argparse.Namespace(file=path))


def report(options):
    path = Path(options.file)
    if path.suffix == ".json":
        record = json.loads(path.read_text())
        if "states" in record:
            return report_idle(record)
        if "launches" in record:
            return report_timing(record)
        return report_soak(record)
    lines = [json.loads(line) for line in path.read_text().splitlines()]
    if len(lines) < 2:
        raise SystemExit("記録が 2 件以上必要です。")
    awake = (lines[-1]["time"] - lines[0]["time"]) / 3600
    hours = (lines[-1]["date"] - lines[0]["date"]) / 3600
    count = max(1, len(lines) // 8)
    rows = []
    for start in range(0, len(lines) - 1, count):
        part = lines[start:start + count + 1]
        elapsed = part[-1]["time"] - part[0]["time"]
        rows.append([f"{(part[0]['date'] - lines[0]['date']) / 3600:.1f}", f"{median(line['footprint'] for line in part):.1f}",
                     f"{max(line['footprint'] for line in part):.1f}",
                     f"{(part[-1]['cpu'] - part[0]['cpu']) / elapsed * 100:.3f}" if elapsed else ""])
    table(["開始からの時間", "メモリの中央値 (MiB)", "最大 (MiB)", "CPU の平均 (%)"], rows)
    growth = slope([line["date"] / 3600 for line in lines], [line["footprint"] for line in lines])
    print(f"\n{hours:.1f} 時間（スリープを除き {awake:.1f} 時間）。CPU の平均 "
          f"{(lines[-1]['cpu'] - lines[0]['cpu']) / (awake * 3600) * 100:.3f}%、メモリの傾き {growth:+.2f} MiB/時、"
          f"起動からの最大 {lines[-1]['peak']:.1f} MiB。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True, metavar="COMMAND")
    command = commands.add_parser("timing", help="操作ごとの応答時間とコマ数を測る")
    command.add_argument("--many", action="store_true", help="100 件・300 件の一括受信とポインタ進入だけを測る")
    command.add_argument("--launches", type=int, default=5)
    command.add_argument("--repeats", type=int, default=9)
    command.add_argument("--against", metavar="REF", help="このコミットと交互に測り、悪化していれば失敗する")
    command.set_defaults(run=timing)
    command = commands.add_parser("idle", help="待機中の CPU とメモリを測る")
    command.add_argument("--windows", type=int, default=12, help="10 秒の区間の数")
    command.set_defaults(run=idle)
    command = commands.add_parser("soak", help="ふだんの操作を繰り返し、使用中のメモリが増え続けないか調べる")
    command.add_argument("minutes", type=float)
    command.add_argument("--pause", type=float, default=0, help="1 巡ごとに待つ秒数")
    command.set_defaults(run=soak)
    command = commands.add_parser("watch", help="常用中の Okineko の CPU とメモリを記録する")
    command.add_argument("hours", type=float)
    command.add_argument("--pid", type=int)
    command.add_argument("--interval", type=float, default=60)
    command.set_defaults(run=watch)
    command = commands.add_parser("report", help="保存した JSON を再判定するか、watch の JSONL を集計する")
    command.add_argument("file")
    command.set_defaults(run=report)
    command = commands.add_parser("check", help="計測コードが現在のソースに対応しているか調べる")
    command.set_defaults(run=check)
    options = parser.parse_args()
    for key in ("launches", "repeats", "windows"):
        if getattr(options, key, 1) < 1:
            parser.error(f"--{key} には 1 以上を指定してください。")
    options.run(options)


if __name__ == "__main__":
    main()
