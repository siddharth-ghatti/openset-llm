import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
GIB_KB = 1024 * 1024
AVX2 = 'fpu sse sse2 ssse3 sse4_1 sse4_2 popcnt avx fma f16c avx2 bmi2'
CPUS = {
    'icelake': AVX2 + ' avx512f avx512dq avx512bw avx512vl avx512vbmi avx512_vnni',
    'alderlake': AVX2 + ' avx_vnni',
    'zen3': AVX2,
}
# the environment the launchers hand to the engine (unset and empty count as the same)
ENGINE_ENV = ('LLAMA_RESUME', 'LLAMA_RESUME_DIR', 'LLAMA_RESUME_PREFIX_ONLY', 'LLAMA_SPEC_ADAPT', 'LLAMA_ARG_REPACK',
              'GGML_X1', 'X1_MTP_ANCHOR_ONLY', 'X1_DRAFT_VOCAB', 'X1_DRAFT_IDS', 'X1_Q6_AS_Q4', 'X1_DRAFT_FALLBACK',
              'GGML_X2', 'LLAMA_X2_SERIAL_PREFILL', 'LLAMA_X2_CKPT_SPLIT', 'GGML_PTQ1_FL128', 'GGML_PTQ1_K4')
# (options, CPU, RAM in GiB, model)
CASES = [
    ((), 'icelake', 8, '27b'),
    ((), 'icelake', 16, '27b'),
    ((), 'zen3', 16, '27b'),
    ((), 'alderlake', 8, '27b'),
    (('--spec',), 'zen3', 16, '27b'),
    (('--spec', '--spec-depth', '4'), 'alderlake', 16, '27b'),
    (('--no-spec',), 'icelake', 16, '27b'),
    (('--no-x1',), 'icelake', 16, '27b'),
    (('--think', '--no-webui', '--no-resume'), 'icelake', 16, '27b'),
    (('--host', '0.0.0.0', '--port', '09000'), 'icelake', 16, '27b'),
    (('--host', '::', '--port', '0'), 'zen3', 8, '27b'),
    (('--ctx', '8192'), 'icelake', 8, '27b'),
    (('--ctx', '8192'), 'icelake', 16, '27b'),
    (('--ctx', '16384'), 'icelake', 8, '27b'),
    (('--ctx', '16384', '--spec'), 'icelake', 8, '27b'),
    (('--ctx', '8192', '--kv8'), 'icelake', 8, '27b'),
    (('--ctx', '12288', '--kv6'), 'icelake', 8, '27b'),
    (('--ctx', '65536', '--kv5'), 'icelake', 8, '27b'),
    (('--ctx', '65537', '--kv5'), 'icelake', 8, '27b'),
    (('--kv6',), 'zen3', 16, '27b'),
    (('--kv8',), 'zen3', 16, '27b'),
    (('--kv8', '--kv5'), 'icelake', 16, '27b'),
    (('--kv6', '--kv5'), 'icelake', 16, '27b'),
    (('--spec-adapt',), 'icelake', 8, '27b'),
    (('--spec-adapt',), 'icelake', 16, '27b'),
    (('--spec-adapt', '--spec-depth', '2'), 'icelake', 16, '27b'),
    (('--fl128',), 'icelake', 16, '27b'),
    (('--cpu',), 'icelake', 16, '27b'),
    (('--multi', '2'), 'icelake', 8, '27b'),
    (('--multi', '6', '--ctx', '2048'), 'icelake', 8, '27b'),
    (('--multi', '7'), 'icelake', 8, '27b'),
    (('--multi', '9'), 'icelake', 8, '27b'),
    (('--multi', '4', '--no-resume'), 'zen3', 16, '27b'),
    (('--multi', 'two'), 'icelake', 8, '27b'),
    (('--multi', '2', '--ctx', '2147483647'), 'icelake', 16, '27b'),
    (('--ctx', '99999999999'), 'icelake', 16, '27b'),
    (('--port', '65536'), 'icelake', 16, '27b'),
    (('--port', 'http'), 'icelake', 16, '27b'),
    (('--threads',), 'icelake', 16, '27b'),
    (('--frobnicate',), 'icelake', 16, '27b'),
    (('--', '-ctk', 'q8_0', '--alias', 'mine'), 'icelake', 16, '27b'),
    (('--', '-a', 'mine'), 'zen3', 16, '27b'),
    (('--model', '9b'), 'icelake', 8, '27b'),
    (('--model', '9b', '--ctx', '32768'), 'icelake', 8, '27b'),
    (('--model', '9b', '--ctx', '32768'), 'icelake', 4, '27b'),
    (('--model', '2b'), 'icelake', 8, '27b'),          # installed without a head: plain decoding
    ((), 'icelake', 8, '4b'),                          # the default recorded by install: models/default
    (('--model', '27b-2.5'), 'icelake', 16, '27b'),    # not installed
    (('--model', '1b'), 'icelake', 16, '27b'),
]


class ServeParity(unittest.TestCase):
    """serve.ps1 is serve for Windows. Both get the same fake machine (CPU flags, RAM) and the same options, and must
    reach the same llama-server command line, engine environment, messages and exit status."""

    @classmethod
    def setUpClass(cls):
        cls.pwsh = shutil.which('pwsh')
        if cls.pwsh is None or os.name == 'nt':
            raise unittest.SkipTest('needs PowerShell (pwsh) next to bash on Linux or macOS')

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        work = Path(self.temp.name).resolve()
        self.tools = work / 'tools'
        self.tools.mkdir()
        fakes = {
            'uname': 'case "$1" in -m) echo x86_64 ;; *) echo Linux ;; esac\n',
            'nproc': 'echo 8\n',
            'grep': 'for last; do :; done\n'
                    'if [ "$last" = /proc/cpuinfo ]; then echo "flags : $FIXTURE_FLAGS"; exit 0; fi\n'
                    f'exec {shutil.which("grep")} "$@"\n',
            'awk': 'for last; do :; done\n'
                   'if [ "$last" = /proc/meminfo ]; then echo "$FIXTURE_MEM_KB"; exit 0; fi\n'
                   f'exec {shutil.which("awk")} "$@"\n',
        }
        for name, body in fakes.items():
            self.write(self.tools / name, '#!/bin/sh\n' + body)
        self.prefix = work / 'home'
        (self.prefix / 'bin').mkdir(parents=True)
        for model in ('', '9b', '4b', '2b'):
            (self.prefix / 'models' / model).mkdir(parents=True, exist_ok=True)
            (self.prefix / 'models' / model / 'model.gguf').touch()
        (self.prefix / 'models/2b/no-mtp').touch()
        self.write(self.prefix / 'bin/llama-server',
                   '#!/usr/bin/env python3\nimport json, os, sys\n'
                   f'print(json.dumps({{"argv": sys.argv[1:], "env": {{k: os.environ.get(k, "") for k in {ENGINE_ENV!r}}}}}))\n')

    @staticmethod
    def write(path, text):
        path.write_text(text)
        path.chmod(0o755)

    def run_both(self, options, cpu, ram_gib, default_model):
        (self.prefix / 'models/default').write_text(default_model + '\n')
        mem_kb = str(ram_gib * GIB_KB - 300000)   # what a machine sold with that much reports
        env = {k: v for k, v in os.environ.items() if k not in ENGINE_ENV and not k.startswith('OPENSET_LLM_')}
        env.update(OPENSET_LLM_HOME=str(self.prefix), PATH=str(self.tools) + os.pathsep + os.environ['PATH'],
                   FIXTURE_FLAGS=CPUS[cpu], FIXTURE_MEM_KB=mem_kb,
                   OPENSET_LLM_CPU_FLAGS=CPUS[cpu], OPENSET_LLM_MEM_KB=mem_kb)
        options = ('--threads', '8', *options)
        bash = subprocess.run(['bash', str(ROOT / 'serve'), *options], env=env, text=True, capture_output=True, timeout=30)
        ps = subprocess.run([self.pwsh, '-NoLogo', '-NoProfile', '-File', str(ROOT / 'serve.ps1'), *options],
                            env=env, text=True, capture_output=True, timeout=60)
        return bash, ps

    def test_same_command_line_environment_and_messages(self):
        for options, cpu, ram, model in CASES:
            with self.subTest(options=' '.join(options), cpu=cpu, ram=ram, model=model):
                bash, ps = self.run_both(options, cpu, ram, model)
                self.assertEqual(ps.returncode, bash.returncode, ps.stderr + bash.stderr)
                # the one wording that differs: how the installer is started
                expected = bash.stderr.replace('./install.sh', '.\\install')
                self.assertEqual(ps.stderr, expected)
                if bash.returncode == 0:
                    self.assertEqual(json.loads(ps.stdout), json.loads(bash.stdout))
                else:
                    self.assertEqual(ps.stdout, bash.stdout)

    def test_the_cases_reach_the_engine_and_the_refusals(self):
        """The table above must keep covering both outcomes, or the comparison could pass on two empty outputs."""
        codes = [self.run_both(*case)[0].returncode for case in CASES]
        self.assertGreater(codes.count(0), 25)
        self.assertGreater(len([c for c in codes if c != 0]), 8)


if __name__ == '__main__':
    unittest.main()
