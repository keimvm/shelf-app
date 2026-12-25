#!/usr/bin/python3
"""Record drags made by hand, and count how often each shake sensitivity answers them."""
from datetime import datetime
from pathlib import Path
from statistics import median
import argparse
import hashlib
import json
import math
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

os.chdir(Path(__file__).resolve().parents[2])
HERE = Path("tests/shake")
BUILD = Path("build/shake").resolve()
RESULTS = BUILD / "results"
PROGRAMS = BUILD / "programs.noindex"  # Spotlight would register the app again.
DETECTOR, SENSITIVITY = Path("Shelf/Drag/ShakeDetector.swift"), Path("Shelf/Drag/ShakeSensitivity.swift")
SAMPLES = Path("ShelfTests/Drag/RecordedShakeTests.swift")
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

DEVICES = {"mouse": "マウス", "trackpad": "トラックパッド", "threeFinger": "3 本指"}
CALL, DAILY = "shake", "daily"
OPERATIONS = {CALL: "呼び出し", "far": "離れた枠へ運ぶ", "small": "小さい枠を狙う", "reorder": "一覧の並べ替え",
              "compare": "2 つの枠で迷う", "search": "フォルダを探す", "edge": "画面の端で止める", DAILY: "普段のドラッグ"}
# How each kind is named, and what is counted: an answer to a call is a success, to anything else a mistake.
KINDS = {"call": ("呼び出し", "呼び出しの初回成功"), "normal": ("振らない操作", "振らない操作の誤検知"),
         DAILY: ("普段のドラッグ", "普段のドラッグの誤検知")}
TRIALS, CALLS = 22, 10  # For one device and display, as Session.swift orders them.
UNITS = dict(reversals=("回", 0), length=("pt", 0), window=("秒", 2))
LIMITS = [("requiredReversals", "回"), ("minimumSegmentLength", "pt"), ("timeWindow", "秒")]


# Building

def swiftc(*arguments, **options):
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-target", os.uname().machine + "-apple-macos26.0",
                    *arguments], check=True, **options)


def built(name, sources, make):
    """A folder that `make` fills, once for each state of its sources."""
    sources = [path.resolve() for path in sources]
    digest = hashlib.sha256(subprocess.run(["xcrun", "swiftc", "--version"], check=True, stdout=subprocess.PIPE,
                                           stderr=subprocess.DEVNULL).stdout)
    for path in [*sources, Path(__file__).resolve()]:
        digest.update(path.read_bytes())
    folder = PROGRAMS / f"{name}-{digest.hexdigest()[:12]}"
    if not folder.exists():
        PROGRAMS.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=PROGRAMS) as work:
            work = Path(work) / name
            work.mkdir()
            make(work, sources)
            try:
                work.rename(folder)
            except OSError:
                if not folder.exists():  # Otherwise another run has just built the same.
                    raise
    return folder


def application():
    """The product's monitor, detector and thresholds, with a window that asks for drags."""
    def make(folder, sources):
        contents = folder / "OkinekoShake.app/Contents"
        (contents / "MacOS").mkdir(parents=True)
        swiftc("-O", *sources, "-o", contents / "MacOS/OkinekoShake")
        (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleExecutable="OkinekoShake", CFBundleIdentifier="dev.keimvm.OkinekoShake", CFBundleName="シェイクの計測",
            CFBundlePackageType="APPL", CFBundleVersion="1", LSMinimumSystemVersion="26.0", LSUIElement=True)))
        subprocess.run(["codesign", "--sign", "-", contents.parent], check=True, stderr=subprocess.DEVNULL)
    sources = [*sorted(Path("Shelf/Drag").glob("*.swift")), Path("Shelf/Items/DiagnosticLog.swift"),
               *(HERE / f"{name}.swift" for name in ("Observer", "Session", "Stage", "Window", "Rehearsal", "main"))]
    return built("app", sources, make) / "OkinekoShake.app/Contents/MacOS/OkinekoShake"


def judging():
    """The product's detector, able to run with other thresholds."""
    def make(folder, sources):
        sensitivity, detector, judge = sources
        swiftc("-O", "-enable-testing", "-parse-as-library", "-emit-module", "-emit-library", "-static",
               "-module-name", "Shelf", sensitivity, detector, cwd=folder)
        swiftc("-O", "-parse-as-library", "-module-name", "Judge", "-I", ".", "-L", ".", "-lShelf", detector, judge,
               "-o", "judge", cwd=folder)
    return built("judge", [SENSITIVITY, DETECTOR, HERE / "Judge.swift"], make)


def judge(paths, candidates=()):
    """For each path, a result for the product's three sensitivities and then for each candidate."""
    process = subprocess.run([judging() / "judge"], check=True, stdout=subprocess.PIPE,
                             input=json.dumps(dict(paths=paths, candidates=list(candidates))).encode())
    answer = json.loads(process.stdout)
    return answer["settings"], answer["results"]


# Recording

def save_as(kind):
    RESULTS.mkdir(parents=True, exist_ok=True)
    return RESULTS / f"{kind}-{datetime.now():%Y%m%d-%H%M%S}.jsonl"


def unregister(binary):
    """Running the app adds it to those that Launch Services offers."""
    subprocess.run([LSREGISTER, "-u", binary.parents[2]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run_application(*arguments):
    binary = application()
    try:
        return subprocess.run([binary, *arguments]).returncode
    finally:
        unregister(binary)


def record(options):
    judging()  # Building it now leaves no wait before the results.
    path = save_as("trials")
    code = run_application("record", path)
    if not path.exists():
        raise SystemExit(code or "記録はありません。")
    summarize(path)
    if code:
        raise SystemExit(code)


def daily(options):
    judging()
    binary, path = application(), save_as("daily")
    print(f"""\
{DEVICES[options.device]}でのドラッグを、どのアプリでも記録します。座標、時刻、ドラッグの開始、画面の構成だけを残します。
アプリ名、ファイル名、ドラッグの内容と種類は読みません。

始める前に、Okineko の「シェイクで開く」をオフにしてください。
止めるときは Control+C を押します。""", flush=True)
    # In its own session, Control+C stops only this script. The observer leaves when its input closes.
    observer = subprocess.Popen([binary, "observe"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                                start_new_session=True)
    try:
        with path.open("w", buffering=1) as file:
            for line in observer.stdout:
                file.write(json.dumps(dict(device=options.device, operation=DAILY, movement=json.loads(line))) + "\n")
            print("動きを記録するプロセスが終了しました。")
    except KeyboardInterrupt:
        print()
    finally:
        observer.stdin.close()
        observer.wait()
        unregister(binary)
    if not path.read_text():
        path.unlink()
        raise SystemExit("ドラッグはありませんでした。")
    summarize(path)


def summarize(path):
    print(f"\n記録: {path}")
    trials = load([path])
    try:
        verify(trials)
        show(trials)
    finally:
        print("\nOkineko の「シェイクで開く」をオフにしていたら、オンに戻してください。")


def verify(trials):
    """What the product's monitor reported during the drag must follow from the recorded points."""
    settings, results = judge([trial["path"] for trial in trials])
    wrong = []
    for trial, result in zip(trials, results):
        for setting, answer in zip(settings, result):
            # The monitor counted from the press, the path starts at the drag.
            reported = trial["shakes"].get(setting["name"])
            replayed = answer.get("shake")
            if reported != (None if replayed is None else replayed + trial["began"]):
                wrong.append(f"{trial['id']}（{setting['title']}）")
    if wrong:
        raise SystemExit("記録中に製品の監視が出した判定と、記録から求めた判定が一致しません。\n" + "\n".join(wrong))


def load(files):
    trials = []
    for file in map(Path, files):
        lines = file.read_text().splitlines()
        for number, line in enumerate(lines, 1):
            try:
                value = json.loads(line)
                movement = value["movement"]
                points, began = movement["points"], movement["began"]
                path = points[began:]
                if (value["device"] not in DEVICES or value["operation"] not in OPERATIONS
                        or not isinstance(began, int) or began < 0 or not path
                        or any(len(point) != 3 or not all(map(math.isfinite, point)) for point in points)
                        or any(a[2] > b[2] for a, b in zip(points, points[1:]))):
                    raise ValueError
                display = display_of(path[0], movement["displays"])
            except (ValueError, KeyError, TypeError):
                raise SystemExit(f"{file}:{number} を読めません。") from None
            operation = value["operation"]
            trials.append(dict(
                id=f"{file.stem}:{number}", device=value["device"], display=display, operation=operation,
                kind={CALL: "call", DAILY: DAILY}.get(operation, "normal"), path=path, began=began,
                shakes=movement["shakes"]))
    if not trials:
        raise SystemExit("記録がありません。")
    return trials


def display_of(point, displays):
    def distance(display):
        x, y, width, height = display["frame"]
        return math.hypot(max(x - point[0], 0, point[0] - x - width), max(y - point[1], 0, point[1] - y - height))
    display = min(displays, key=distance)
    return "{} {:g}×{:g}（{:g} 倍）".format("内蔵" if display["builtin"] else "外部", *display["frame"][2:], display["scale"])


# Reporting

def table(head, rows):
    print("\n| " + " | ".join(head) + " |\n|" + "---|" * len(head))
    for row in rows:
        print("| " + " | ".join(str(cell) for cell in row) + " |")


def wilson(count, total):
    """The 95% interval of a proportion, usable for few trials and for 0 or all of them."""
    z = 1.959964
    share, spread = count / total, z * z / total
    middle = (share + spread / 2) / (1 + spread)
    half = z / (1 + spread) * math.sqrt(share * (1 - share) / total + spread / total / 4)
    return max(0, middle - half), min(1, middle + half)


def rate(count, total):
    if not total:
        return "—"
    low, high = wilson(count, total)
    return f"{count}/{total}（{low * 100:.0f}〜{high * 100:.0f}%）"


def margins(result, setting):
    """How much stricter each threshold could be and still give a shake. Negative: how much looser it had to be.
    None: loosening it alone gives no shake."""
    limits = setting["thresholds"]
    length, window = result.get("length"), result.get("window")
    return dict(reversals=result["reversals"] - limits["requiredReversals"],
                length=None if length is None else length - limits["minimumSegmentLength"],
                window=None if window is None else limits["timeWindow"] - window)


def signed(value, key):
    unit, digits = UNITS[key]
    # Adding 0 avoids "-0.00".
    return "—" if value is None else f"{round(value, digits) + 0:+.{digits}f} {unit}".replace("-", "−")


def middle_and_closest(values, kind, key):
    """The closest is the one to worry about: the narrowest success, or the ordinary drag nearest to a shake."""
    ordered = sorted(values, key=lambda value: -math.inf if value is None else value)
    # The lower of the two middle values, since None has no average.
    return f"{signed(ordered[(len(ordered) - 1) // 2], key)}（{signed(ordered[0 if kind == 'call' else -1], key)}）"


def shook(result):
    return result.get("shake") is not None


def show(trials, candidates=()):
    settings, results = judge([trial["path"] for trial in trials], candidates)
    names = [setting["name"] for setting in settings]
    base = [names.index(name) for name in names]
    current = len(settings) - len(candidates)
    labels = [setting["title"] if index < current else f"候補 {index - current + 1}" for index, setting in enumerate(settings)]
    judged = list(zip(trials, results))
    table(["感度", "反転", "距離", "時間窓"], [
        [name if index < current else f"{name}（{setting['title']}と比べる）",
         *("{:g} {}".format(setting["thresholds"][key], unit) for key, unit in LIMITS)]
        for index, (name, setting) in enumerate(zip(labels, settings))])

    order = {name: index for index, name in enumerate(DEVICES)}
    groups = sorted({(trial["device"], trial["display"]) for trial in trials},
                    key=lambda group: (order[group[0]], group[1].startswith("外部"), group[1]))
    groups = [((DEVICES[device], display), [pair for pair in judged if (pair[0]["device"], pair[0]["display"]) == (device, display)])
              for device, display in groups]
    kinds = [kind for kind in KINDS if any(trial["kind"] == kind for trial in trials)]

    rows = []
    for name, members in groups + ([(("すべて", ""), judged)] if len(groups) > 1 else []):
        for index in range(len(settings)):
            row = [*name, labels[index]]
            changes = []
            for kind in kinds:
                answers = [(shook(result[index]), shook(result[base[index]])) for trial, result in members if trial["kind"] == kind]
                row.append(rate(sum(now for now, _ in answers), len(answers)))
                gained = sum(now and not before for now, before in answers)
                lost = sum(before and not now for now, before in answers)
                changes.append(f"{KINDS[kind][0]} +{gained} −{lost}")
            rows.append(row + ([] if not candidates else ["、".join(changes) if index >= current else ""]))
    table(["装置", "画面", "感度", *(KINDS[kind][1] for kind in kinds), *(["現行との差"] if candidates else [])], rows)
    print("\nかっこ内は、同じ条件で繰り返したときの割合の 95% 信頼区間（Wilson）。試行が少ないほど広い。")

    operations = [name for name in OPERATIONS if name != CALL and any(trial["operation"] == name for trial in trials)]
    if operations:
        table(["操作ごとの誤検知", *labels], [
            [OPERATIONS[name], *(f"{sum(answers)}/{len(answers)}" for answers in zip(*(
                [shook(answer) for answer in result] for trial, result in judged if trial["operation"] == name)))]
            for name in operations])

    rows = []
    for name, members in groups:
        for index, setting in enumerate(settings):
            for kind in kinds:
                values = [margins(result[index], setting) for trial, result in members if trial["kind"] == kind]
                if values:
                    rows.append([*name, labels[index], KINDS[kind][0], *(
                        middle_and_closest([value[key] for value in values], kind, key) for key in UNITS)])
    print("\n判定が変わるまでの余裕。中央値と、かっこ内に最も際どい 1 回を示す。")
    table(["装置", "画面", "感度", "動き", "反転", "距離", "時間窓"], rows)
    print("""
＋ は、その値だけをどこまで厳しくしてもシェイクと判定するか。− は、どこまで緩めるとシェイクと判定するか。
— は、その値だけを緩めてもシェイクにならない。""")

    rows = []
    for trial, result in judged:
        wrong = [shook(answer) != (trial["kind"] == "call") for answer in result]
        if any(wrong):
            rows.append([trial["id"], DEVICES[trial["device"]], trial["display"], OPERATIONS[trial["operation"]], *(
                "、".join(signed(value, key) for key, value in margins(answer, setting).items()) if is_wrong else ""
                for is_wrong, answer, setting in zip(wrong, result, settings))])
    if rows:
        print("\n成立しなかった呼び出しと、成立した振らない操作。余裕を反転、距離、時間窓の順に示す。空欄は期待どおり。")
        table(["記録", "装置", "画面", "動き", *labels], rows)


def candidate(text):
    """[感度=]反転,距離,時間窓"""
    level, _, values = text.rpartition("=")
    names = {"標準": "standard", "高": "high", "最高": "highest", "": "standard"}
    try:
        reversals, length, window = values.split(",")
        value = dict(of=names.get(level, level), reversals=int(reversals), length=float(length), window=float(window))
    except ValueError:
        raise argparse.ArgumentTypeError("[感度=]反転,距離,時間窓 の形で指定してください。例: 4,20,0.9 または 高=3,22,0.8") from None
    if value["of"] not in names.values():
        raise argparse.ArgumentTypeError("感度は 標準、高、最高 から選んでください。")
    if not (value["reversals"] >= 1 and 1 <= value["length"] < math.inf and 0 < value["window"] < math.inf):
        raise argparse.ArgumentTypeError("反転は 1 回以上、距離は 1 pt 以上、時間窓は 0 秒より長くしてください。")
    return value


# Samples for ShelfTests

def closeness(result, setting):
    """The smallest relative change of one threshold that changes the answer."""
    limits = setting["thresholds"]
    margin = margins(result, setting)
    # A shake survives up to and including its margin.
    step = dict(reversals=1, length=1, window=0) if shook(result) else dict(reversals=0, length=0, window=0)
    sizes = dict(reversals=limits["requiredReversals"], length=limits["minimumSegmentLength"], window=limits["timeWindow"])
    return min((abs(value) + step[key]) / sizes[key] for key, value in margin.items() if value is not None)


def near_the_boundary(trials, count):
    """For each sensitivity, the closest movements on both sides."""
    settings, results = judge([trial["path"] for trial in trials])
    chosen = set()
    for index, setting in enumerate(settings):
        for side in (True, False):
            candidates = [i for i, result in enumerate(results) if shook(result[index]) == side]
            chosen.update(sorted(candidates, key=lambda i: closeness(results[i][index], setting))[:count])
    return [trials[i] for i in sorted(chosen)]


def relative(path):
    x, y, start = path[0]
    return [[round(point[0] - x, 1) + 0, round(point[1] - y, 1) + 0, round(point[2] - start, 3)] for point in path]


def simplified(path, tolerance):
    """The path without the points that lie within `tolerance` of a line between their neighbors (Douglas-Peucker)."""
    keep, ranges = {0, len(path) - 1}, [(0, len(path) - 1)]
    while ranges:
        first, last = ranges.pop()
        (ax, ay, _), (bx, by, _) = path[first], path[last]
        length = math.hypot(bx - ax, by - ay)

        def distance(i):
            x, y = path[i][0] - ax, path[i][1] - ay
            if not length:
                return math.hypot(x, y)
            along = max(0, min(1, (x * (bx - ax) + y * (by - ay)) / length ** 2))
            return math.hypot(x - along * (bx - ax), y - along * (by - ay))
        farthest = max(range(first + 1, last), key=distance, default=None)
        if farthest is not None and distance(farthest) > tolerance:
            keep.add(farthest)
            ranges += [(first, farthest), (farthest, last)]
    return [path[i] for i in sorted(keep)]


def same(before, after):
    """The same answers, about as far from changing."""
    def close(key, tolerance):
        a, b = before.get(key), after.get(key)
        return a is b is None or None not in (a, b) and abs(a - b) <= tolerance
    return (shook(before) == shook(after) and before["reversals"] == after["reversals"]
            and close("length", 1) and close("window", 0.01))


def shortened(path):
    """The fewest points that every sensitivity still judges alike, with how it judges them."""
    whole = relative(path)
    versions = [simplified(whole, tolerance) for tolerance in (8, 6, 4, 3, 2, 1.5, 1, 0.5, 0.2)] + [whole]
    settings, (before, *results) = judge([path, *versions])
    for version, result in zip(versions, results):
        if all(map(same, before, result)):
            return version, [setting["name"] for setting, answer in zip(settings, result) if shook(answer)]
    raise SystemExit("点を減らさなくても判定が変わりました。座標と時刻の丸め方を確認してください。")


def swift(samples):
    movements = "".join(f"""\
        Movement(testDescription: "{name}", shakes: [{', '.join('.' + shake for shake in shakes)}], path: \"\"\"
            {' '.join(','.join(str(value).removesuffix('.0') for value in point) for point in path)}
            \"\"\"),
""" for name, path, shakes in samples)
    return f"""\
// Written by tests/shake/run.py export from drags made by hand, close to where the answer changes.
import CoreGraphics
import Testing
@testable import Shelf

struct RecordedShakeTests {{
    struct Movement: Sendable, CustomTestStringConvertible {{
        let testDescription: String
        /// The sensitivities that report a shake.
        let shakes: Set<ShakeSensitivity>
        /// x, y and seconds from the start of the drag.
        let path: String
    }}

    @Test(arguments: [
{movements}\
    ])
    func keepsItsResult(movement: Movement) {{
        let path = movement.path.split(separator: " ").map {{ $0.split(separator: ",").compactMap {{ Double($0) }} }}
        for sensitivity in ShakeSensitivity.allCases {{
            var detector = ShakeDetector(sensitivity: sensitivity)
            let shook = path.contains {{ detector.add(CGPoint(x: $0[0], y: $0[1]), at: $0[2]) }}
            #expect(shook == movement.shakes.contains(sensitivity), "\\(sensitivity.title)")
        }}
    }}
}}
"""


def export(options):
    samples = []
    for trial in near_the_boundary(load(options.files), options.count):
        path, shakes = shortened(trial["path"])
        name = f"{DEVICES[trial['device']]}、{trial['display'][:2]}、{OPERATIONS[trial['operation']]}（{trial['id']}）"
        samples.append((name, path, shakes))
        print(f"{name}: {len(trial['path'])} 点を {len(path)} 点に")
    options.output.write_text(swift(samples))
    print(f"\n{len(samples)} 件を {options.output} に書き出しました。scripts/test.sh RecordedShakeTests で確かめてください。")


# Checking the tool itself

def check(options):
    """scripts/test.sh runs this, so that a change to the detector cannot leave the measurement broken."""
    binary = application()
    try:
        subprocess.run([sys.executable, "-B", HERE / "test_run.py"], check=True)
    finally:
        unregister(binary)
    print("シェイクの計測ツールは現在の判定に対応しています。")


def rehearse(options):
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "rehearsal.jsonl"
        if run_application("rehearse", path):
            raise SystemExit("計測アプリが途中で終了しました。")
        trials = load([path])
        verify(trials)
        operations = [trial["operation"] for trial in trials]
        if (len(trials), operations.count(CALL)) != (TRIALS, CALLS):
            raise SystemExit(f"記録が {TRIALS} 件と一致しません。{operations}")
        wrong = [trial["id"] for trial in trials if len(trial["shakes"]) != (3 if trial["kind"] == "call" else 0)]
        if wrong:
            raise SystemExit("合成した動きと違う判定になりました。" + ", ".join(wrong))
    print(f"合成した {TRIALS} 回のドラッグをすべて記録し、製品の監視と同じ判定を再現しました。")


def snapshot(options):
    options.folder.mkdir(parents=True, exist_ok=True)
    if run_application("snapshot", options.folder.resolve()):
        raise SystemExit("画面を描画できませんでした。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True, metavar="COMMAND")
    command = commands.add_parser("record", help="画面の指示に沿ったドラッグを記録し、終了時に結果を示す")
    command.set_defaults(run=record)
    command = commands.add_parser("daily", help="他のアプリでの普段のドラッグを、Control+C を押すまで記録する")
    command.add_argument("device", choices=DEVICES, help="使う装置")
    command.set_defaults(run=daily)
    command = commands.add_parser("report", help="保存した記録を集計する")
    command.add_argument("files", nargs="+", type=Path)
    command.add_argument("--candidate", type=candidate, action="append", default=[], metavar="[感度=]反転,距離,時間窓",
                         help="同じ記録にこの値を当て、現行と比べる。感度を省くと標準と比べる。複数指定できる")
    command.set_defaults(run=lambda options: show(load(options.files), options.candidate))
    command = commands.add_parser("export", help="判定の境界に近い記録を ShelfTests に書き出す")
    command.add_argument("files", nargs="+", type=Path)
    command.add_argument("--count", type=int, default=2, help="感度ごとに、成立と不成立から選ぶ件数")
    command.add_argument("--output", type=Path, default=SAMPLES)
    command.set_defaults(run=export)
    command = commands.add_parser("check", help="画面を使わずに、計測ツールが現在のソースに対応しているか調べる")
    command.set_defaults(run=check)
    command = commands.add_parser("rehearse", help="ポインタを自動で動かし、計測アプリが記録できるか調べる")
    command.set_defaults(run=rehearse)
    command = commands.add_parser("snapshot", help="計測アプリの画面を、表示せずに PNG にする")
    command.add_argument("folder", type=Path)
    command.set_defaults(run=snapshot)
    options = parser.parse_args()
    if getattr(options, "count", 1) < 1:
        parser.error("--count には 1 以上を指定してください。")
    options.run(options)


if __name__ == "__main__":
    main()
