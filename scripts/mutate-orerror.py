#!/usr/bin/env python3
"""Run independent, compiling OrError mutants against only the wrapper OOM tests.

The checkout is never modified: the source and test are copied into a fresh temp
directory. A compilation failure, timeout or crash is not an assertion kill.
"""
import argparse
import pathlib
import shutil
import subprocess
import tempfile

MUTANTS = (
    (
        "swallow-stale-oom",
        "try stale.append(allocator, .{ .index = idx, .reason = .gen_version_mismatch });",
        "stale.append(allocator, .{ .index = idx, .reason = .gen_version_mismatch }) catch continue;",
    ),
    (
        "gave-up-success",
        ".gave_up => return error.GaveUp,",
        ".gave_up => return,",
    ),
    (
        "ignore-fail-on-stale",
        "if (config.fail_on_stale and summary.stale.len > 0) return error.StaleRegression;",
        "if (config.fail_on_stale and summary.stale.len > 0) return;",
    ),
    (
        "strict-without-stale",
        "if (config.fail_on_stale and summary.stale.len > 0) return error.StaleRegression;",
        "if (config.fail_on_stale) return error.StaleRegression;",
    ),
    (
        "stale-over-gave-up",
        ".gave_up => return error.GaveUp,",
        ".gave_up => return if (config.fail_on_stale and summary.stale.len > 0) error.StaleRegression else error.GaveUp,",
    ),
    (
        "suppress-quiet-stale-text",
        "printStale(summary, config);",
        "if (report.* == .failed) printStale(summary, config);",
    ),
    (
        "omit-fingerprint-detail",
        'if (@field(s.mismatch, name)) print(" {s}", .{name});',
        'if (@field(s.mismatch, name) and !std.mem.eql(u8, name, "max_len")) print(" {s}", .{name});',
    ),
    (
        "truncate-entry-on-oom",
        'print("    (unavailable: error.{s})\\n", .{@errorName(err)});',
        'print("    (missing: error.{s})\\n", .{@errorName(err)});',
    ),
    (
        "truncate-drawn-on-oom",
        'print("  drawn: (unavailable: error.{s})\\n", .{@errorName(err)});',
        'print("  drawn: (missing: error.{s})\\n", .{@errorName(err)});',
    ),
    (
        "print-on-core-oom",
        "var report = try check(allocator, T, property, config);",
        'var report = check(allocator, T, property, config) catch |err| { const print = std.debug.print; print("unexpected partial report\\n", .{}); return err; };',
    ),
)


def run(cmd, cwd):
    return subprocess.run(
        cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, timeout=120, check=False,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", default="zig")
    parser.add_argument("--logs", type=pathlib.Path, help="Save compile/run output by mutant")
    args = parser.parse_args()
    zig = shutil.which(args.zig)
    if zig is None:
        parser.error(f"Zig executable not found: {args.zig}")
    zig = str(pathlib.Path(zig).resolve())
    root = pathlib.Path(__file__).resolve().parents[1]
    if args.logs:
        args.logs.mkdir(parents=True, exist_ok=True)
        args.logs = args.logs.resolve()

    def record(name, stage, result):
        if args.logs:
            (args.logs / f"{name}.{stage}.log").write_text(result.stdout)
        if result.returncode:
            return result.stdout
        return ""

    with tempfile.TemporaryDirectory(prefix="zigprop-orerror-") as directory:
        work = pathlib.Path(directory)
        shutil.copytree(root / "src", work / "src")
        shutil.copytree(root / "tests", work / "tests")
        (work / "oom_options.zig").write_text("pub const full = true;\n")
        runner = work / "src/runner.zig"
        original = runner.read_text()

        def evaluate(name):
            executable = work / ("wrapper-oom.exe" if pathlib.Path(zig).suffix == ".exe" else "wrapper-oom")
            # A stale executable must never be mistaken for the current mutant.
            executable.unlink(missing_ok=True)
            compile_result = run(
                [zig, "test", "--test-no-exec", f"-femit-bin={executable}",
                 "--test-filter", "OrError", "--dep", "zigprop", "--dep", "oom_options",
                 "-Mroot=tests/oom.zig", "-Mzigprop=src/root.zig",
                 "-Moom_options=oom_options.zig"], work,
            )
            output = record(name, "compile", compile_result)
            if compile_result.returncode != 0:
                raise RuntimeError(f"{name}: invalid mutant (compile failed)\n{output}")
            result = run([str(executable)], work)
            output = record(name, "run", result)
            return result.returncode, output

        version = run([zig, "version"], work)
        if version.returncode:
            raise RuntimeError(version.stdout)
        print(f"Zig {version.stdout.strip()}", flush=True)
        code, output = evaluate("baseline")
        if code:
            raise RuntimeError(f"Unmutated baseline failed\n{output}")
        print("baseline: PASS", flush=True)

        killed = 0
        for name, before, after in MUTANTS:
            if original.count(before) != 1:
                raise RuntimeError(f"{name}: expected exactly one mutation anchor")
            runner.write_text(original.replace(before, after, 1))
            code, output = evaluate(name)
            if code == 1 and "FAIL (" in output:
                killed += 1
                print(f"{name}: KILLED (test assertion)", flush=True)
            elif code == 0:
                print(f"{name}: SURVIVED", flush=True)
            else:
                raise RuntimeError(f"{name}: unexpected test process exit {code}\n{output}")
        print(f"{killed}/{len(MUTANTS)} compiling mutants killed")
        return 0 if killed == len(MUTANTS) else 1


if __name__ == "__main__":
    raise SystemExit(main())
