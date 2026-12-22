#!/usr/bin/python3
"""Measure a Release build of Okineko, and compare it with another commit."""
from datetime import datetime
from pathlib import Path
from statistics import mean, median
import argparse
import ctypes
import hashlib
import json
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
DELEGATE = "Shelf/App/AppDelegate.swift"

RESULTS = BUILD / "results"


# None are adopted yet (#85). Fill these in once docs/verification.md records why.
# {(operation, "ms" or "fps"): (first time after a launch, repeated)}
LIMITS = {}
# CPU in percent and footprint in MB.
IDLE_LIMITS = {"起動しただけ": (None, None), "100 件を置いて非表示": (None, None), "100 件を置いて表示": (None, None)}
# KB of heap in use for each round of soak. Provisional until #85 measures an ordinary run.
SOAK_LIMIT = 100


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
    """CPU seconds, footprint in MB and wakeups of another process, read without attaching to it."""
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


def starting_measurement(delegate):
    anchor = "        self.shelf = shelf\n"
    if delegate.count(anchor) != 1:
        raise SystemExit(f"{DELEGATE} の計測を始める位置を確認してください。")
    return delegate.replace(anchor, anchor + """\
        if let mode = ProcessInfo.processInfo.environment["OKINEKO_MEASURE"] { Measurement.start(mode, shelf) }
""")


def check(options):
    """scripts/test.sh runs this, so that a change to the shelf cannot leave the measurement broken."""
    starting_measurement(Path(DELEGATE).read_text())
    swiftc = ["xcrun", "swiftc", "-typecheck", "-swift-version", "6", "-target", ARCH + "-apple-macos14.0"]
    sources = [path for folder in ("Items", "Shelf", "Drag") for path in sorted(Path("Shelf", folder).glob("*.swift"))]
    subprocess.run([*swiftc, *sources, HERE / "Measurement.swift"], check=True)
    subprocess.run([*swiftc, "-parse-as-library", HERE / "Samples.swift"], check=True)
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
    shutil.copy(HERE / "Measurement.swift", source / "Shelf/App")
    delegate = source / DELEGATE
    delegate.write_text(starting_measurement(delegate.read_text()))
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
                        "-target", ARCH + "-apple-macos14.0", source, "-o", tool], check=True)
        subprocess.run([tool, "make", folder], check=True)
    return tool, folder


def digests(folder):
    def entry(path):
        return dict(name=path.name, sha256=hashlib.sha256(path.read_bytes()).hexdigest())
    small = [entry(path) for path in sorted((folder / "small").iterdir())]
    return dict(files100=small, files10=small[:10], files1=[entry(folder / "extra.txt")],
                text=[entry(folder / "long.txt")], movie=[entry(folder / "movie.mp4")],
                pdf=[entry(folder / "report.pdf")],
                large=[entry(path) for path in sorted((folder / "large").iterdir())])


class Session:
    """Offers the samples to every launch, and checks at the end that none of the originals changed."""

    def __enter__(self):
        self.tool, self.folder = make_samples()
        self.samples = digests(self.folder)
        self.source = subprocess.Popen([self.tool, "offer", self.folder, BOARDS], text=True,
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        if self.source.stdout.readline() != "ready\n":
            raise SystemExit("試料をペーストボードに置けませんでした。")
        return self

    def __exit__(self, *error):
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


def check_screen():
    """Nothing is drawn, and the display link does not run, while the screen is locked or off."""
    root = plistlib.loads(subprocess.run(["ioreg", "-a", "-n", "Root", "-d1"], check=True, stdout=subprocess.PIPE).stdout)
    graphics = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    if (any(user.get("CGSSessionScreenIsLocked") for user in root["IOConsoleUsers"])
            or graphics.CGDisplayIsAsleep(graphics.CGMainDisplayID())):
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


def finish(failures, judged):
    if failures:
        raise SystemExit("\n基準を超えました。\n" + "\n".join(f"- {failure}" for failure in failures))
    print("\n基準をすべて満たしました。" if judged else "\n基準は未採用です。値だけを記録しました。")


class Timings:
    """The values of one operation from every launch. The first time in a process is kept apart."""

    def __init__(self):
        self.first, self.repeated = {}, {}

    def add(self, line):
        for key, value in line.items():
            if key not in ("op", "run"):
                (self.repeated if line["run"] else self.first).setdefault(key, []).append(value)


def timing(options):
    check_screen()
    binaries = {"current": build()}
    if options.against:
        binaries["against"] = build(options.against)
    record = dict(environment(), launches=options.launches, repeats=options.repeats, against=options.against, lines=[])
    results = {name: {} for name in binaries}
    with Session() as session:
        # Alternating the builds spreads any change in the Mac's load over both.
        for launch in range(options.launches):
            for name, binary in binaries.items():
                check_screen()
                for _, line in session.lines(binary, f"timing {options.repeats}"):
                    record["lines"].append(dict(line, launch=launch, build=name))
                    if line["op"] == "screen":
                        record["screen"] = line
                    else:
                        results[name].setdefault(line["op"], Timings()).add(line)
                print(f"起動 {launch + 1}/{options.launches} {name}", file=sys.stderr)
    save("timing", record)

    failures = []
    print("\n" + ", ".join(f"{key}: {value}" for key, value in record.items() if key != "lines"))
    rows = []
    for operation, timings in results["current"].items():
        for key, unit in [("ms", "ms"), ("fps", "fps")]:
            if key not in timings.repeated:
                continue
            first, repeated = timings.first[key], timings.repeated[key]
            low = key == "fps"
            worst = [min(first), percentile(repeated, 5)] if low else [max(first), percentile(repeated, 95)]
            limits = LIMITS.get((operation, key), (None, None))
            rows.append([operation, unit, f"{median(first):.1f}", f"{worst[0]:.1f}", limits[0] or "",
                         f"{median(repeated):.1f}", f"{worst[1]:.1f}", limits[1] or ""])
            for label, value, limit in zip(["初回の最悪値", "反復の下位 5%" if low else "反復の上位 5%"], worst, limits):
                if limit and (value < limit if low else value > limit):
                    failures.append(f"{operation}: {label} {value:.1f} {unit}（基準 {limit} {unit}）")
    table(["操作", "単位", "初回の中央値", "初回の最悪", "基準", "反復の中央値", "反復の遅い側 5% 境界", "基準"], rows)

    if options.against:
        rows = []
        for operation, timings in results["current"].items():
            old = results["against"].get(operation)
            for key in ("ms", "fps"):
                if not old or key not in timings.repeated or key not in old.repeated:
                    continue
                before, after = median(old.repeated[key]), median(timings.repeated[key])
                worse = before - after if key == "fps" else after - before
                slower = worse > max(1, before * 0.2)
                rows.append([operation, key, f"{before:.1f}", f"{after:.1f}", f"{(after / before - 1) * 100:+.0f}%",
                             "低下" if slower else ""])
                if slower:
                    failures.append(f"{operation}: 反復の中央値が {before:.1f} から {after:.1f} {key} に悪化")
        table(["操作", "単位", options.against, "現在", "差", "判定"], rows)
    finish(failures, LIMITS or options.against)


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
    record = dict(environment(), states={})
    rows, failures = [], []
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
            cpu, memory = mean(value["cpu"] for value in values), max(value["footprint"] for value in values)
            rows.append([state, f"{cpu:.3f}", f"{max(value['cpu'] for value in values):.3f}",
                         f"{mean(value['wakeups'] for value in values):.1f}", f"{memory:.1f}",
                         f"{sum(value['input'] for value in values)}/{len(values)}"])
            for label, value, limit, unit in zip(["CPU の平均", "メモリ"], [cpu, memory], IDLE_LIMITS[state], ["%", " MB"]):
                if limit and value > limit:
                    failures.append(f"{state}: {label} {value:.3f}{unit}（基準 {limit}{unit}）")
    save("idle", record)
    print("\n" + ", ".join(f"{key}: {value}" for key, value in record.items() if key != "states"))
    table(["状態", "CPU の平均 (%)", "10 秒ごとの最大 (%)", "起床 (回/秒)", "メモリの最大 (MB)", "入力のあった区間"], rows)
    finish(failures, any(limit for limits in IDLE_LIMITS.values() for limit in limits))


def soak(options):
    check_screen()
    binary = build()
    record = dict(environment(), lines=[])
    with Session() as session:
        for _, line in session.lines(binary, f"soak {options.minutes * 60:g} {options.pause:g}"):
            record["lines"].append(dict(line, time=time.time()))
            if line["op"] == "cycle" and line["cycle"] % 10 == 0:
                print(f"{line['cycle']:.0f} 巡: ヒープ {line['heap']:.1f} MB, メモリ {line['footprint']:.1f} MB", file=sys.stderr)
    save("soak", record)
    cycles = [line for line in record["lines"] if line["op"] == "cycle"]
    # Caches fill in the first half.
    half = cycles[len(cycles) // 2:]
    if len(half) < 10:
        raise SystemExit("増加傾向を調べるには 20 巡以上が必要です。時間を延ばしてください。")
    growth = {key: slope([line["cycle"] for line in half], [line[key] for line in half]) * 1024
              for key in ("heap", "footprint")}
    end = record["lines"][-1]
    table(["", "1 巡目 (MB)", "中間 (MB)", "最後 (MB)", "後半の傾き (KB/巡)"],
          [[label, f"{cycles[0][key]:.1f}", f"{half[0][key]:.1f}", f"{end[key]:.1f}", f"{growth[key]:.1f}"]
           for label, key in [("使用中のヒープ", "heap"), ("メモリ", "footprint")]])
    print(f"\n{len(cycles)} 巡。1 巡の時間は最初の 10 巡の中央値 {median(line['ms'] for line in cycles[:10]):.0f} ms、"
          f"最後の 10 巡 {median(line['ms'] for line in cycles[-10:]):.0f} ms。")
    finish([f"使用中のヒープが 1 巡に {growth['heap']:.1f} KB ずつ増えています（基準 {SOAK_LIMIT} KB）"]
           if growth["heap"] > SOAK_LIMIT else [], True)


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
    lines = [json.loads(line) for line in Path(options.file).read_text().splitlines()]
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
    table(["開始からの時間", "メモリの中央値 (MB)", "最大 (MB)", "CPU の平均 (%)"], rows)
    growth = slope([line["date"] / 3600 for line in lines], [line["footprint"] for line in lines])
    print(f"\n{hours:.1f} 時間（スリープを除き {awake:.1f} 時間）。CPU の平均 "
          f"{(lines[-1]['cpu'] - lines[0]['cpu']) / (awake * 3600) * 100:.3f}%、メモリの傾き {growth:+.2f} MB/時、"
          f"起動からの最大 {lines[-1]['peak']:.1f} MB。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True, metavar="COMMAND")
    command = commands.add_parser("timing", help="操作ごとの応答時間とコマ数を測る")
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
    command = commands.add_parser("report", help="watch の記録を集計する")
    command.add_argument("file")
    command.set_defaults(run=report)
    command = commands.add_parser("check", help="計測コードが現在のソースに対応しているか調べる")
    command.set_defaults(run=check)
    options = parser.parse_args()
    options.run(options)


if __name__ == "__main__":
    main()
