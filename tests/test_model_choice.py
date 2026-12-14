import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from hosts import linux_host

ROOT = Path(__file__).resolve().parents[1]
GGUF_STUB = b"GGUF\x03\x00\x00\x00fixture"
HF = "https://huggingface.co/prism-ml/"
# file name -> (repository, pinned revision, sha256): what install.sh must ask for, written out a second time on purpose
PINNED = {
    "Ternary-Bonsai-2.5-27B-PTQ1_0-mtp.gguf": ("Ternary-Bonsai-2.5-27B-GGUF", "28a7093cc25bc151cc2b284c5570f12ce343fdcf",
                                               "e0fc5f3d47b9c926d52677d303b19df356a2376614b3e1cb9973865fc04ca431"),
    "Ternary-Bonsai-2-9B-PTQ1_0.gguf": ("Ternary-Bonsai-2-9B-gguf", "82265ccc78ddaac4700286a35e9badcc32376dd9",
                                        "3561df7ac7d26a71ffa991ac2db740b10841c3a350aa2676ccd3ff5d428b4e8b"),
    "Ternary-Bonsai-2-9B-PQ2_0-MTP-Q8_0.gguf": ("Ternary-Bonsai-2-9B-gguf", "82265ccc78ddaac4700286a35e9badcc32376dd9",
                                                "c79fcdfaf6b7bf47089b50dadcfd11f9ce7d3e96adf3bbefde7912e5ef69e22b"),
    "Ternary-Bonsai-2-4B-PTQ1_0.gguf": ("Ternary-Bonsai-2-4B-gguf", "50ebba61be85e5be07e8083db468ace0fc1bac43",
                                        "56711263ec9a9ffeaa74a3a0e58dece8127cf9268404746c721113ca76994d60"),
    "Ternary-Bonsai-2-4B-PQ2_0-MTP-Q8_0.gguf": ("Ternary-Bonsai-2-4B-gguf", "50ebba61be85e5be07e8083db468ace0fc1bac43",
                                                "0acf517de1dc3d85c403a60df6b8b07a4878ac174f368d4390be98406a4d6c0d"),
    "Ternary-Bonsai-2-2B-PTQ1_0.gguf": ("Ternary-Bonsai-2-2B-gguf", "a6032a5089ac27e96be3a80c7b42d1ad0bd89887",
                                        "36061ad406df8a4903a6db005be350c50fabfaf717f9ef0acf4b76adcd9929fa"),
}


@linux_host
class InstallModelChoice(unittest.TestCase):
    """./install.sh --model ID (or OPENSET_LLM_MODEL): the 27B stays the default, at the path it always had; every
    other model goes to its own folder. Installing one model never removes another, and the model ./serve starts by default
    (models/default) changes only once the new one is complete."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.prefix = self.work / "installation"
        self.tools = self.work / "tools"
        self.tools.mkdir()
        (self.prefix / "bin").mkdir(parents=True)
        (self.prefix / "models").mkdir()
        self.command(self.prefix / "bin/llama-server", "#!/bin/sh\nexit 0\n")
        for name in ("dirname", "uname", "grep", "cut", "sed", "awk", "cat", "mkdir", "id",
                     "mv", "rm", "touch", "tar", "gzip", "head", "mktemp", "basename", "flock"):
            executable = shutil.which(name)
            if executable:
                (self.tools / name).symlink_to(executable)
        self.command(self.tools / "df", "#!/bin/sh\nprintf 'Filesystem 1024-blocks Used Available Capacity Mounted\nfixture 999999999 0 999999999 0%% /\n'\n")
        self.command(self.tools / "du", "#!/bin/sh\nprintf '0 fixture\n'\n")
        # every file "downloaded" has the checksum the installer expects, unless a test says otherwise
        self.command(self.tools / "sha256sum", "#!/bin/sh\necho \"${FAKE_SHA256:-$(cat \"$EXPECTED_SHA256\")}  $1\"\n")
        # python3 -I -c ... (the module check) succeeds; python3 -I graft_mtp.py ... writes "grafted" to its last argument
        self.command(self.tools / "python3", "#!/bin/sh\nif [ \"$1\" = -I ] && [ \"$2\" != -c ]; then for output; do :; done; printf grafted > \"$output\"; fi\n")
        # curl records every URL it is given, remembers which checksum belongs to it, and writes a GGUF stub to -o
        table = "".join(f"    */{name}) echo {sha} ;;\n" for name, (_, _, sha) in PINNED.items())
        self.command(self.tools / "curl", "#!/bin/sh\n"
                     "for a; do case $a in https://*) echo \"$a\" >> \"$DOWNLOAD_LOG\"\n"
                     f"  case $a in\n{table}    *) echo not-pinned ;;\n  esac > \"$EXPECTED_SHA256\" ;; esac; done\n"
                     "[ -z \"${CURL_FAILS:-}\" ] || exit 22\n"
                     "while [ \"$#\" -gt 0 ]; do if [ \"$1\" = -o ]; then shift; printf 'GGUF\\003\\000\\000\\000fixture' > \"$1\"; fi; shift; done\n")
        (self.prefix / "llama.cpp/gguf-py").mkdir(parents=True)
        self.env = {**os.environ, "OPENSET_LLM_HOME": str(self.prefix), "PATH": str(self.tools),
                    "DOWNLOAD_LOG": str(self.work / "downloads"), "EXPECTED_SHA256": str(self.work / "expected")}
        for name in ("OPENSET_LLM_BIN_URL", "HF_TOKEN", "OPENSET_LLM_MODEL"):
            self.env.pop(name, None)

    def command(self, path, content):
        path.write_text(content)
        path.chmod(0o755)

    def install(self, *args, **extra):
        return subprocess.run(["/bin/bash", str(ROOT / "install.sh"), *args],
                              env={**self.env, **extra}, text=True, capture_output=True, timeout=15)

    def downloads(self):
        log = self.work / "downloads"
        return log.read_text().split() if log.exists() else []

    def default(self):
        path = self.prefix / "models/default"
        return path.read_text().strip() if path.exists() else None

    def test_unknown_model_is_refused_before_anything_happens(self):
        for args, extra in ((("--model", "70b"), {}), ((), {"OPENSET_LLM_MODEL": "../models"})):
            with self.subTest(args=args, extra=extra):
                result = self.install("--model-only", *args, **extra)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("unknown model", result.stderr)
                self.assertEqual(self.downloads(), [])
        self.assertEqual(self.install("--model").returncode, 2)

    def test_default_model_is_still_the_27b_from_main_without_a_checksum(self):
        self.command(self.tools / "sha256sum", "#!/bin/sh\necho called >> \"$DOWNLOAD_LOG\"\nexit 1\n")
        result = self.install("--model-only", "--no-mtp")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.downloads(), ["https://huggingface.co/prism-ml/Ternary-Bonsai-2-27B-gguf/resolve/main/Ternary-Bonsai-2-27B-PTQ1_0.gguf"])
        self.assertEqual((self.prefix / "models/model.gguf").read_bytes(), GGUF_STUB)
        self.assertIsNone(self.default())

    def test_9b_is_fetched_from_a_pinned_revision_into_its_own_folder_and_becomes_the_default(self):
        result = self.install("--model-only", "--model", "9b")
        self.assertEqual(result.returncode, 0, result.stderr)
        urls = self.downloads()
        self.assertEqual([u.rsplit("/", 1)[1] for u in urls],
                         ["Ternary-Bonsai-2-9B-PTQ1_0.gguf", "Ternary-Bonsai-2-9B-PQ2_0-MTP-Q8_0.gguf"])
        self.assertPinned(urls)
        d = self.prefix / "models/9b"
        self.assertEqual((d / "model.gguf").read_bytes(), b"grafted")
        self.assertEqual(sorted(p.name for p in d.iterdir()), ["model.gguf"])   # the two downloads are removed
        self.assertFalse((self.prefix / "models/model.gguf").exists())
        self.assertEqual(self.default(), "9b")
        self.assertIn("Model: 9b", result.stdout)

    def assertPinned(self, urls):
        for url in urls:
            repo, revision, _ = PINNED[url.rsplit("/", 1)[1]]
            self.assertEqual(url, f"{HF}{repo}/resolve/{revision}/{url.rsplit('/', 1)[1]}")

    def test_4b_grafts_its_head_like_the_9b(self):
        result = self.install("--model-only", "--model", "4b")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([u.rsplit("/", 1)[1] for u in self.downloads()],
                         ["Ternary-Bonsai-2-4B-PTQ1_0.gguf", "Ternary-Bonsai-2-4B-PQ2_0-MTP-Q8_0.gguf"])
        self.assertPinned(self.downloads())
        self.assertEqual((self.prefix / "models/4b/model.gguf").read_bytes(), b"grafted")
        self.assertFalse((self.prefix / "models/4b/no-mtp").exists())
        self.assertEqual(self.default(), "4b")

    def test_27b_2_5_has_its_head_in_the_file_and_needs_no_graft(self):
        # nothing to graft: python3, git and the numpy venv must not be needed at all
        self.command(self.tools / "python3", "#!/bin/sh\necho python3-called >> \"$DOWNLOAD_LOG\"\nexit 1\n")
        shutil.rmtree(self.prefix / "llama.cpp")
        result = self.install("--model-only", "--model", "27b-2.5")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([u.rsplit("/", 1)[1] for u in self.downloads()], ["Ternary-Bonsai-2.5-27B-PTQ1_0-mtp.gguf"])
        self.assertPinned(self.downloads())
        d = self.prefix / "models/27b-2.5"
        self.assertEqual((d / "model.gguf").read_bytes(), GGUF_STUB)
        self.assertEqual(sorted(p.name for p in d.iterdir()), ["model.gguf"])     # no no-mtp marker: speculation is on
        self.assertEqual(self.default(), "27b-2.5")

    def test_2b_has_no_head_and_is_marked_for_plain_decoding(self):
        self.command(self.tools / "python3", "#!/bin/sh\necho python3-called >> \"$DOWNLOAD_LOG\"\nexit 1\n")
        result = self.install("--model-only", "--model", "2b")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([u.rsplit("/", 1)[1] for u in self.downloads()], ["Ternary-Bonsai-2-2B-PTQ1_0.gguf"])
        self.assertPinned(self.downloads())
        d = self.prefix / "models/2b"
        self.assertEqual(sorted(p.name for p in d.iterdir()), ["model.gguf", "no-mtp"])
        self.assertEqual(self.default(), "2b")

    def test_later_runs_without_a_model_keep_the_one_installed(self):
        # `openset-llm update` and a plain ./install.sh on a 4 GB machine must not fetch the 27B
        self.assertEqual(self.install("--model-only", "--model=9b").returncode, 0)
        (self.work / "downloads").unlink()
        again = self.install("--model-only")
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("Model: 9b", again.stdout)
        self.assertEqual(self.downloads(), [])
        self.assertEqual(self.default(), "9b")

    def test_a_wrong_checksum_is_refused_and_the_download_removed(self):
        result = self.install("--model-only", OPENSET_LLM_MODEL="9b", FAKE_SHA256="0" * 64)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("checksum", result.stderr)
        d = self.prefix / "models/9b"
        self.assertEqual([p.name for p in d.iterdir()], [])
        self.assertIsNone(self.default())

    def test_switching_in_both_directions_keeps_both_models(self):
        (self.prefix / "models/model.gguf").write_bytes(b"the 27B")
        self.assertEqual(self.install("--model-only", "--model", "9b").returncode, 0)
        self.assertEqual(self.default(), "9b")
        self.assertEqual((self.prefix / "models/model.gguf").read_bytes(), b"the 27B")
        (self.work / "downloads").unlink()
        back = self.install("--model-only", "--model", "27b")
        self.assertEqual(back.returncode, 0, back.stderr)
        self.assertEqual(self.default(), "27b")
        self.assertEqual(self.downloads(), [])                      # both are installed: nothing to fetch
        self.assertEqual((self.prefix / "models/9b/model.gguf").read_bytes(), b"grafted")
        self.assertEqual((self.prefix / "models/model.gguf").read_bytes(), b"the 27B")

    def test_a_failed_switch_keeps_the_model_in_use(self):
        (self.prefix / "models/model.gguf").write_bytes(b"the 27B")
        for name, extra in (("download", {"CURL_FAILS": "1"}), ("checksum", {"FAKE_SHA256": "0" * 64})):
            with self.subTest(failure=name):
                result = self.install("--model-only", "--model", "9b", **extra)
                self.assertNotEqual(result.returncode, 0)
                self.assertIsNone(self.default())
                self.assertEqual((self.prefix / "models/model.gguf").read_bytes(), b"the 27B")
                self.assertFalse((self.prefix / "models/9b/model.gguf").exists())
        # the graft fails after both downloads: still nothing published, and the 9B's default is not recorded
        self.command(self.tools / "python3", "#!/bin/sh\n[ \"$2\" = -c ] && exit 0\necho 'graft failed' >&2\nexit 1\n")
        result = self.install("--model-only", "--model", "9b")
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(self.default())
        self.assertFalse((self.prefix / "models/9b/model.gguf").exists())
        # and from a 9B install towards the 27B
        self.command(self.tools / "python3", "#!/bin/sh\nif [ \"$1\" = -I ] && [ \"$2\" != -c ]; then for output; do :; done; printf grafted > \"$output\"; fi\n")
        self.assertEqual(self.install("--model-only", "--model", "9b").returncode, 0)
        (self.prefix / "models/model.gguf").unlink()
        result = self.install("--model-only", "--model", "27b", CURL_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.default(), "9b")
        self.assertEqual((self.prefix / "models/9b/model.gguf").read_bytes(), b"grafted")

    def test_a_second_model_gets_the_graft_modules_even_though_one_model_is_installed(self):
        # The check that sets up numpy + pyyaml must look at the model being installed, not at the one already there:
        # otherwise the graft of the second model runs with a python3 that cannot import numpy.
        for first, second, target in (("models/model.gguf", "9b", "models/9b/model.gguf"),
                                      ("models/9b/model.gguf", "27b", "models/model.gguf")):
            with self.subTest(second=second):
                shutil.rmtree(self.prefix / "models")
                shutil.rmtree(self.prefix / "venv", ignore_errors=True)
                (self.prefix / first).parent.mkdir(parents=True, exist_ok=True)
                (self.prefix / first).write_bytes(b"installed")
                venv = self.work / f"venv-fixture-{second}"
                (venv / "bin").mkdir(parents=True)
                self.command(venv / "bin/pip", "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$PIP_LOG\"\n")
                self.command(venv / "bin/python", "#!/bin/sh\nfor output; do :; done; printf venv-grafted > \"$output\"\n")
                self.command(self.tools / "python3", "#!/bin/sh\n"
                    "case \"$1 $2\" in\n"
                    "  '-m venv') mv \"$VENV_FIXTURE\" \"$3\" ;;\n"
                    "  -I*) echo \"ModuleNotFoundError: No module named 'numpy'\" >&2; exit 1 ;;\n"
                    "esac\n")
                result = self.install("--model-only", "--model", second, VENV_FIXTURE=str(venv),
                                      PIP_LOG=str(self.work / "pip"))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((self.prefix / target).read_bytes(), b"venv-grafted")
                self.assertEqual((self.prefix / first).read_bytes(), b"installed")
                self.assertIn("numpy pyyaml", (self.work / "pip").read_text())

    def test_a_run_refused_for_lack_of_disk_leaves_no_model_folder(self):
        (self.tools / "df").unlink()
        self.command(self.tools / "df", "#!/bin/sh\nprintf 'Filesystem 1024-blocks Used Available Capacity Mounted\nfixture 9 0 3145728 0%% /\n'\n")
        result = self.install("--model-only", "--model", "9b")           # 3 GB free; the 9B needs 9
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("free disk", result.stderr)
        self.assertFalse((self.prefix / "models/9b").exists())
        self.assertEqual(self.downloads(), [])
        self.assertIsNone(self.default())

    def test_no_mtp_marks_the_chosen_model_only(self):
        result = self.install("--model-only", "--model", "9b", "--no-mtp")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.downloads()), 1)
        self.assertTrue((self.prefix / "models/9b/no-mtp").exists())
        self.assertFalse((self.prefix / "models/no-mtp").exists())

    def test_check_names_the_model_and_its_memory_floor(self):
        real_awk = shutil.which("awk")
        (self.tools / "awk").unlink()
        self.command(self.tools / "awk", "#!/bin/sh\nfor arg; do case $arg in /proc/meminfo) printf \"$MEM_KB\"; exit 0 ;; esac; done\n"
                     f"exec {real_awk} \"$@\"\n")
        small = self.install("--check", MEM_KB="3900000")            # a 4 GB machine
        self.assertNotEqual(small.returncode, 0)
        self.assertIn("at least 8 GB", small.stderr)
        self.assertIn("./install.sh --model 9b", small.stderr)
        self.assertEqual(self.install("--check", "--model", "9b", MEM_KB="3900000").returncode, 0)
        tiny = self.install("--check", "--model", "9b", MEM_KB="1900000")
        self.assertNotEqual(tiny.returncode, 0)
        self.assertIn("at least 4 GB", tiny.stderr)
        self.assertNotIn("--model 9b", tiny.stderr)
        self.assertIn("./install.sh --model 2b", tiny.stderr)        # a 2 GB machine: the 2B is the one that fits
        self.assertIn("--model 2b", self.install("--check", MEM_KB="1900000").stderr)
        self.assertEqual(self.install("--check", "--model", "2b", MEM_KB="1900000").returncode, 0)
        self.assertEqual(self.install("--check", "--model", "4b", MEM_KB="3900000").returncode, 0)
        nothing = self.install("--check", "--model", "2b", MEM_KB="900000")
        self.assertIn("at least 2 GB", nothing.stderr)
        self.assertNotIn("A smaller model", nothing.stderr)


@linux_host
class ServeModelChoice(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.prefix = Path(self.directory.name)
        (self.prefix / 'bin').mkdir()
        for model in ('27b-2.5', '9b', '4b', '2b'):
            (self.prefix / 'models' / model).mkdir(parents=True)
        server = self.prefix / 'bin/llama-server'
        server.write_text('#!/usr/bin/env python3\nimport json, sys\nprint(json.dumps(sys.argv[1:]))\n')
        server.chmod(0o755)

    def serve(self, *args, **env):
        e = {**os.environ, 'OPENSET_LLM_HOME': str(self.prefix), **env}
        if 'OPENSET_LLM_MODEL' not in env:
            e.pop('OPENSET_LLM_MODEL', None)
        return subprocess.run(['bash', str(ROOT / 'serve'), '--no-resume', *args],
                              env=e, capture_output=True, text=True, timeout=10)

    def model_arg(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        argv = json.loads(result.stdout)
        return argv[argv.index('-m') + 1]

    def both(self):
        (self.prefix / 'models/model.gguf').touch()
        (self.prefix / 'models/9b/model.gguf').touch()

    def test_default_is_the_27b_where_it_always_was(self):
        self.both()
        result = self.serve('--no-spec')
        self.assertEqual(self.model_arg(result), str(self.prefix / 'models/model.gguf'))
        self.assertIn('(model: 27b, ', result.stderr)

    def test_flag_beats_environment_beats_the_recorded_default(self):
        self.both()
        nine, big = str(self.prefix / 'models/9b/model.gguf'), str(self.prefix / 'models/model.gguf')
        self.assertEqual(self.model_arg(self.serve('--no-spec', '--model', '9b')), nine)
        self.assertEqual(self.model_arg(self.serve('--no-spec', OPENSET_LLM_MODEL='9b')), nine)
        (self.prefix / 'models/default').write_text('9b\n')
        result = self.serve('--no-spec')
        self.assertEqual(self.model_arg(result), nine)
        self.assertIn('(model: 9b, ', result.stderr)
        self.assertEqual(self.model_arg(self.serve('--no-spec', '--model', '27b')), big)
        self.assertEqual(self.model_arg(self.serve('--no-spec', '--model', '9b', OPENSET_LLM_MODEL='27b')), nine)

    def test_every_model_id_has_its_own_folder(self):
        for model in ('27b-2.5', '9b', '4b', '2b'):
            with self.subTest(model=model):
                (self.prefix / 'models' / model / 'model.gguf').touch()
                result = self.serve('--no-spec', '--model', model)
                self.assertEqual(self.model_arg(result), str(self.prefix / 'models' / model / 'model.gguf'))
                self.assertIn(f'(model: {model}, ', result.stderr)

    def test_missing_or_unknown_model(self):
        (self.prefix / 'models/model.gguf').touch()
        result = self.serve('--model', '9b')
        self.assertEqual(result.returncode, 1)
        self.assertIn('./install.sh --model 9b', result.stderr)
        for bad in ('../models', '9B', ''):
            with self.subTest(model=bad):
                result = self.serve('--model', bad) if bad else self.serve(OPENSET_LLM_MODEL='70b')
                self.assertEqual(result.returncode, 2)
                self.assertIn('unknown model', result.stderr)
        self.assertEqual(self.serve('--model').returncode, 2)

    def test_plain_decoding_marker_is_per_model(self):
        self.both()
        (self.prefix / 'models/no-mtp').touch()       # the 27B was installed with --no-mtp; the 9B was not
        self.assertIn('speculation: off', self.serve('--spec').stderr)
        self.assertNotIn('speculation: off', self.serve('--spec', '--model', '9b').stderr)
        (self.prefix / 'models/no-mtp').unlink()
        (self.prefix / 'models/9b/no-mtp').touch()
        self.assertIn('speculation: off', self.serve('--spec', '--model', '9b').stderr)
        self.assertNotIn('speculation: off', self.serve('--spec').stderr)

    def test_the_9b_keeps_speculation_above_4k_on_8_gb_and_the_27b_does_not(self):
        self.both()
        tools = self.prefix / 'tools'
        tools.mkdir()
        real_awk, real_grep = shutil.which('awk'), shutil.which('grep')
        (tools / 'awk').write_text('#!/bin/sh\nfor arg; do case $arg in /proc/meminfo) printf "$MEM_KB"; exit 0 ;; esac; done\n'
                                   f'exec {real_awk} "$@"\n')
        (tools / 'grep').write_text('#!/bin/sh\nfor arg; do case $arg in /proc/cpuinfo) echo "flags : avx2 avx512f avx512bw avx512_vnni avx512vbmi"; exit 0 ;; esac; done\n'
                                    f'exec {real_grep} "$@"\n')
        for tool in ('awk', 'grep'):
            (tools / tool).chmod(0o755)
        path = str(tools) + os.pathsep + os.environ['PATH']

        def mode(model, ctx, mem_kb):
            result = self.serve('--model', model, '--ctx', str(ctx), PATH=path, MEM_KB=str(mem_kb))
            self.assertEqual(result.returncode, 0, result.stderr)
            return 'on' if '--spec-type' in json.loads(result.stdout) else 'off', result.stderr

        eight_gb, four_gb = 8100000, 3900000
        self.assertEqual(mode('27b', 4096, eight_gb)[0], 'on')
        state, notes = mode('27b', 16384, eight_gb)
        self.assertEqual(state, 'off')
        self.assertIn('on < 12 GB RAM: speculation off', notes)
        for ctx in (4096, 8192, 16384, 32768):
            state, notes = mode('9b', ctx, eight_gb)
            self.assertEqual(state, 'on', ctx)
            self.assertNotIn('warning', notes)
        (self.prefix / 'models/4b/model.gguf').touch()
        (self.prefix / 'models/27b-2.5/model.gguf').touch()
        self.assertEqual(mode('4b', 32768, eight_gb)[0], 'on')
        self.assertEqual(mode('27b-2.5', 4096, eight_gb)[0], 'on')
        self.assertEqual(mode('27b-2.5', 16384, eight_gb)[0], 'off')
        self.assertEqual(mode('9b', 4096, four_gb)[0], 'on')
        state, notes = mode('9b', 16384, four_gb)                     # not measured there: the careful limit applies
        self.assertEqual(state, 'off')
        self.assertIn('on < 7 GB RAM: speculation off', notes)


@linux_host
class StartModelChoice(unittest.TestCase):
    """./start --model ID installs that model the first time. With an engine already in place (built here, or the
    prebuilt one get.sh fetched, which has no compiler next to it) it must fetch the model only."""

    def run_start(self, *args, engine=True, models=(), default=None, **extra):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app, prefix = root / 'app', root / 'prefix'
            for p in (app, prefix / 'bin', prefix / 'models/9b'):
                p.mkdir(parents=True)
            shutil.copyfile(ROOT / 'start', app / 'start')
            for name in ('install.sh', 'serve'):
                (app / name).write_text(f'#!/bin/sh\necho "{name} $*" >> "$MARKS"\n')
                (app / name).chmod(0o755)
            if engine:
                (prefix / 'bin/llama-server').write_text('#!/bin/sh\nexit 0\n')
                (prefix / 'bin/llama-server').chmod(0o755)
            for model in models:
                (prefix / ('models/model.gguf' if model == '27b' else f'models/{model}/model.gguf')).touch()
            if default:
                (prefix / 'models/default').write_text(default + '\n')
            env = {**os.environ, 'OPENSET_LLM_HOME': str(prefix), 'MARKS': str(root / 'marks'), **extra}
            if 'OPENSET_LLM_MODEL' not in extra:
                env.pop('OPENSET_LLM_MODEL', None)
            result = subprocess.run(['bash', str(app / 'start'), '--no-webui', *args], env=env,
                                    text=True, capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            return (root / 'marks').read_text().splitlines()

    def test_first_run_installs_everything_for_the_model_asked_for(self):
        self.assertEqual(self.run_start(engine=False), ['install.sh ', 'serve --no-webui'])
        self.assertEqual(self.run_start('--model', '9b', engine=False),
                         ['install.sh --model 9b', 'serve --no-webui --model 9b'])
        self.assertEqual(self.run_start(engine=False, OPENSET_LLM_MODEL='9b')[0], 'install.sh --model 9b')

    def test_a_missing_model_is_fetched_without_touching_the_engine(self):
        self.assertEqual(self.run_start('--model', '9b', models=('27b',)),
                         ['install.sh --model-only --model 9b', 'serve --no-webui --model 9b'])
        self.assertEqual(self.run_start('--model', '27b', models=('9b',), default='9b')[0],
                         'install.sh --model-only --model 27b')
        self.assertEqual(self.run_start(models=())[0], 'install.sh --model-only')

    def test_installed_models_start_at_once(self):
        self.assertEqual(self.run_start(models=('27b',)), ['serve --no-webui'])
        self.assertEqual(self.run_start(models=('9b',), default='9b'), ['serve --no-webui'])   # no 27B on this machine
        self.assertEqual(self.run_start('--model', '9b', models=('27b', '9b')), ['serve --no-webui --model 9b'])
        # a --model after -- belongs to llama-server
        self.assertEqual(self.run_start('--', '--model', 'x.gguf', models=('27b',)), ['serve --no-webui -- --model x.gguf'])


if __name__ == "__main__":
    unittest.main()
