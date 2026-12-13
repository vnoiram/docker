"""Host-side tests for wrapper CLIs, using stand-ins for external commands."""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STUB = """\
import json
import os
from pathlib import Path
import sys

name = Path(sys.argv[0]).name
args = sys.argv[1:]
with open(os.environ["CALL_LOG"], "a", encoding="utf-8") as log:
    print(json.dumps([name, *args]), file=log)

if name in ("docker", "podman"):
    if args == ["--version"]:
        print(f"{name} version test")
    elif args[:2] == ["image", "inspect"]:
        print(os.environ.get("IMAGE_USER", ""))
        sys.exit(int(os.environ.get("INSPECT_STATUS", "0")))
    else:
        sys.exit(int(os.environ.get("RUN_STATUS", "0")))
elif name == "nproc":
    cpus = os.environ.get("TEST_CPUS", "4")
    if not cpus:
        sys.exit(1)
    print(cpus)
elif name == "hadolint" and os.environ.get("CHECK_LINT_LEVEL"):
    assert os.environ["HADOLINT_FAILURE_THRESHOLD"] == os.environ["CHECK_LINT_LEVEL"]

sys.exit(1 if name == os.environ.get("FAIL_SCANNER") else 0)
"""


class CliTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.coverage_command = []
        if kcov := os.environ.get("KCOV"):
            executable = shutil.which(kcov)
            if executable is None:
                raise FileNotFoundError(f"kcov executable not found: {kcov}")
            scratch = ROOT / "tests/.tmp"
            scratch.mkdir(parents=True, exist_ok=True)
            report = tempfile.mkdtemp(prefix="cli-coverage-", dir=scratch)
            cls.coverage_command = [Path(executable).absolute(), "--bash-dont-parse-binary-dir", report]
            print(f"Shell coverage reports: {report}", flush=True)

    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.work = self.root / "work dir"
        self.work.mkdir()
        self.log = self.root / "calls.jsonl"
        self.env = dict(os.environ, PATH=str(self.bin), HOME=str(self.root),
                        CALL_LOG=str(self.log))
        for name in ("RUNTIME", "DRUN_PREFIX", "DRUN_ARGS", "TRIVY_CACHE_DIR",
                     "TRIVY_SEVERITY", "SEMGREP_CONFIG", "SEMGREP_EXCLUDE_RULES",
                     "HADOLINT_FAILURE_THRESHOLD"):
            self.env.pop(name, None)
        for command in ("bash", "sed", "id", "realpath", "basename", "mkdir",
                        "find", "git", "head"):
            executable = shutil.which(command)
            if executable is None:
                self.fail(f"required test command not found: {command}")
            (self.bin / command).symlink_to(Path(executable).absolute())

    def stub(self, *names):
        for name in names:
            path = self.bin / name
            path.write_text(f"#!{sys.executable}\n{STUB}")
            path.chmod(0o755)

    def run_cli(self, script, *arguments, status=0, **env):
        self.log.unlink(missing_ok=True)
        result = subprocess.run(
            [*self.coverage_command, ROOT / script, *arguments],
            check=False, cwd=self.work, env=self.env | env, text=True, capture_output=True, timeout=10,
        )
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result

    def calls(self):
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def test_drun_help_and_usage(self):
        self.assertIn("drun <image>", self.run_cli("bin/drun", "--help").stdout)
        self.assertIn("drun <image>", self.run_cli("bin/drun", status=2).stdout)
        self.assertEqual(self.calls(), [])

    def test_drun_reports_missing_runtime(self):
        result = self.run_cli("bin/drun", "toolbox", status=127)
        self.assertIn("neither podman nor docker found", result.stderr)

    def test_drun_docker_preference_short_name_and_exit_status(self):
        self.stub("docker", "podman")
        (self.work / "VALUE=globbed").touch()
        self.run_cli(
            "bin/drun", "toolbox", "echo", "two words", status=7, RUN_STATUS="7",
            DRUN_PREFIX="example", DRUN_ARGS="-e VALUE=* --network none",
        )

        self.assertEqual(self.calls(), [
            ["docker", "--version"],
            ["docker", "image", "inspect", "-f", "{{.Config.User}}", "example/toolbox:latest"],
            ["docker", "run", "--rm", "--pull=never", "-v", f"{self.work}:/work",
             "-w", "/work", "--user", f"{os.getuid()}:{os.getgid()}", "-e", "HOME=/tmp",
             "-e", "VALUE=*", "--network", "none", "example/toolbox:latest",
             "echo", "two words"],
        ])

    def test_drun_podman_keeps_dedicated_home_and_explicit_image(self):
        self.stub("podman")
        self.run_cli("bin/drun", "example/toolbox:v1", IMAGE_USER="1000:1000")

        self.assertEqual(self.calls()[-1], [
            "podman", "run", "--rm", "-v", f"{self.work}:/work", "-w", "/work",
            "--userns=keep-id", "--security-opt", "label=disable", "example/toolbox:v1",
        ])

    def test_drun_missing_image_metadata_uses_temporary_home(self):
        self.stub("docker", "podman")
        self.run_cli("bin/drun", "toolbox", RUNTIME="podman", INSPECT_STATUS="1")

        argv = self.calls()[-1]
        self.assertEqual(argv[0], "podman")
        self.assertEqual(argv[-3:], ["-e", "HOME=/tmp", "local/toolbox:latest"])

    def test_dsandbox_usage_errors_never_call_runtime(self):
        self.stub("docker")
        cases = [
            (("-h",), 0, "dsandbox [options]"),
            ((), 2, "dsandbox [options]"),
            (("-i",), 2, "-i needs a value"),
            (("-z",), 2, "unknown option -z"),
            (("missing",), 2, "no such file or directory"),
        ]
        for args, status, message in cases:
            with self.subTest(args=args):
                result = self.run_cli("bin/dsandbox", *args, status=status)
                self.assertIn(message, result.stderr + result.stdout)
                self.assertEqual(self.calls(), [])

    def test_dsandbox_reports_missing_runtime(self):
        result = self.run_cli("bin/dsandbox", ".", status=127)
        self.assertIn("neither docker nor podman found", result.stderr)

    def test_dsandbox_docker_mounts_single_file_with_limits(self):
        self.stub("docker", "podman", "nproc")
        (self.work / "input file").touch()
        self.run_cli("bin/dsandbox", "-m", "512m", "-i", "example/sandbox:v1",
                     "input file", "echo", "two words", TEST_CPUS="8")

        self.assertEqual(self.calls()[-1], [
            "docker", "run", "--rm", "--pull=never", "--network", "none", "--read-only",
            "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--pids-limit",
            "256", "--memory", "512m", "--cpus", "2", "--tmpfs",
            "/tmp:rw,nosuid,nodev,noexec,size=256m", "-e", "HOME=/tmp",
            "-v", f"{self.work}/input file:/input/input file:ro", "-w", "/input",
            "--user", f"{os.getuid()}:{os.getgid()}", "example/sandbox:v1",
            "echo", "two words",
        ])

    def test_dsandbox_podman_creates_output_dir_and_handles_single_cpu(self):
        self.stub("podman", "nproc")
        for cpus in ("1", ""):
            with self.subTest(cpus=cpus):
                out = self.work / "output dir"
                self.run_cli("bin/dsandbox", "-o", out, ".", TEST_CPUS=cpus)

                argv = self.calls()[-1]
                self.assertTrue(out.is_dir())
                self.assertEqual(argv[argv.index("--cpus") + 1], "1")
                self.assertIn(f"{self.work}:/input:ro", argv)
                self.assertEqual(argv[-6:], [
                    "-v", f"{out}:/out:rw", "--userns=keep-id", "--security-opt",
                    "label=disable", "local/sandbox:latest",
                ])

    def test_md2pdf_help_requires_input(self):
        self.stub("pandoc")
        for args in ((), ("-h",), ("--help",)):
            with self.subTest(args=args):
                result = self.run_cli("docs/md2pdf.sh", *args, status=2)
                self.assertIn("usage: md2pdf", result.stderr)
                self.assertEqual(self.calls(), [])

    def test_md2pdf_defaults_to_pdf_beside_input(self):
        self.stub("pandoc")
        for source, output in (("v1.2/notes", "v1.2/notes.pdf"),
                               ("日本語の文書.md", "日本語の文書.pdf")):
            with self.subTest(source=source):
                self.run_cli("docs/md2pdf.sh", source)
                self.assertEqual(self.calls()[0][:4], ["pandoc", source, "-o", output])

    def test_md2pdf_passes_explicit_output_fonts_and_options(self):
        self.stub("pandoc")
        self.run_cli("docs/md2pdf.sh", "notes.md", "out file.pdf", "--toc",
                     MD2PDF_CJK_FONT="Example Serif", MD2PDF_CJK_SANS_FONT="Example Sans")

        self.assertEqual(self.calls(), [[
            "pandoc", "notes.md", "-o", "out file.pdf", "--pdf-engine=lualatex",
            "-V", "documentclass=ltjsarticle", "-V", "CJKmainfont=Example Serif",
            "-V", "CJKsansfont=Example Sans", "-V", "geometry:margin=25mm",
            "-V", "colorlinks=true", "--toc",
        ]])

    def test_secscan_help_does_not_invoke_scanners(self):
        self.stub("gitleaks")
        result = self.run_cli("secscan/secscan.sh", "--help")

        self.assertIn("secscan [options] [path]", result.stdout)
        self.assertEqual(self.calls(), [])

    def test_secscan_invalid_options_do_not_invoke_scanners(self):
        self.stub("gitleaks")
        cases = [
            (("--only",), "needs a comma-separated list"),
            (("--skip", ""), "needs a comma-separated list"),
            (("--only", "--offline"), "needs a comma-separated list"),
            (("--only=unknown",), "unknown scanner"),
            (("--unknown",), "unknown option"),
            (("missing",), "not a directory"),
        ]
        for args, message in cases:
            with self.subTest(args=args):
                result = self.run_cli("secscan/secscan.sh", *args, status=2)
                self.assertIn(message, result.stderr)
                self.assertEqual(self.calls(), [])

    def test_secscan_offline_without_db_skips_semgrep_and_finds_no_files(self):
        self.stub("gitleaks", "trivy", "semgrep", "hadolint", "shellcheck")
        (self.work / "vendor").mkdir()
        (self.work / "vendor/Dockerfile").touch()
        result = self.run_cli("secscan/secscan.sh", "--offline", "--skip", "gitleaks")

        self.assertEqual(self.calls(), [[
            "trivy", "fs", "--quiet", "--exit-code", "1", "--scanners",
            "secret,misconfig", "--severity", "HIGH,CRITICAL", "--skip-db-update",
            "--skip-check-update", "--offline-scan", ".",
        ]])
        for message in ("no cached vulnerability DB", "skipped (--offline)",
                        "no Dockerfiles", "no shell scripts"):
            self.assertIn(message, result.stdout)

    def test_secscan_git_filters_ignored_paths_and_keeps_scanning_after_findings(self):
        self.stub("gitleaks", "trivy", "hadolint", "shellcheck")
        subprocess.run(["git", "init", "-q", self.work], check=True, env=self.env)
        (self.work / ".gitignore").write_text("ignored/\nprivate.txt\n")
        (self.work / "ignored").mkdir()
        (self.work / "ignored/Dockerfile").touch()
        (self.work / "private.txt").touch()
        (self.work / "job.Dockerfile").touch()
        (self.work / "script.sh").touch()
        executable = self.work / "tool"
        executable.write_text("#!/usr/bin/env bash\ntrue\n")
        executable.chmod(0o755)
        cache = self.root / "cache"
        (cache / "db").mkdir(parents=True)
        (cache / "db/trivy.db").write_text("stub DB")
        result = self.run_cli(
            "secscan/secscan.sh", "--offline", "--skip=semgrep", status=1,
            TRIVY_CACHE_DIR=str(cache), TRIVY_SEVERITY="CRITICAL",
            HADOLINT_FAILURE_THRESHOLD="error", CHECK_LINT_LEVEL="error",
            FAIL_SCANNER="gitleaks",
        )

        gitleaks, trivy, hadolint, shellcheck = self.calls()
        self.assertEqual(gitleaks, ["gitleaks", "git", "--no-banner", "--redact", "--verbose", "."])
        self.assertEqual(trivy[:9], [
            "trivy", "fs", "--quiet", "--exit-code", "1", "--scanners",
            "vuln,secret,misconfig", "--severity", "CRITICAL",
        ])
        self.assertEqual(trivy[trivy.index("--skip-dirs") + 1], "ignored")
        self.assertEqual(trivy[trivy.index("--skip-files") + 1], "private.txt")
        self.assertEqual(hadolint, ["hadolint", "job.Dockerfile"])
        self.assertEqual(shellcheck, ["shellcheck", "script.sh", "tool"])
        self.assertRegex(result.stdout, r"gitleaks\s+FAIL")
        self.assertRegex(result.stdout, r"shellcheck\s+ok")

    def test_secscan_non_git_and_semgrep_arguments(self):
        self.stub("gitleaks", "semgrep")
        self.run_cli(
            "secscan/secscan.sh", "--only=gitleaks,semgrep",
            SEMGREP_CONFIG="rules.yml", SEMGREP_EXCLUDE_RULES="rule.one,rule.two",
        )

        self.assertEqual(self.calls(), [
            ["gitleaks", "dir", "--no-banner", "--redact", "--verbose", "."],
            ["semgrep", "scan", "--quiet", "--error", "--metrics=off", "--config",
             "rules.yml", "--exclude-rule", "rule.one", "--exclude-rule", "rule.two", "."],
        ])


if __name__ == "__main__":
    unittest.main(verbosity=2)
