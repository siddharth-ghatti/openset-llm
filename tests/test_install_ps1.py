import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
AVX2 = 'fpu sse sse2 ssse3 sse4_1 sse4_2 popcnt avx fma f16c avx2 bmi2'
CPUS = {
    'icelake': AVX2 + ' avx512f avx512dq avx512bw avx512vl avx512vbmi avx512_vnni',
    'cascadelake': AVX2 + ' avx512f avx512dq avx512bw avx512vl avx512_vnni',
    'skylakex': AVX2 + ' avx512f avx512dq avx512bw avx512vl',
    'alderlake': AVX2 + ' avx_vnni',
    'zen3': AVX2,
    'avx2-no-fma': 'fpu sse sse2 ssse3 sse4_1 sse4_2 popcnt avx avx2',
    'sandybridge': 'fpu sse sse2 ssse3 sse4_1 sse4_2 popcnt avx',
}
# install.sh's name for each field of install.ps1's model table
FIELDS = {'BaseRepo': 'BASE_REPO', 'BaseFile': 'BASE_FILE', 'BaseRev': 'BASE_REV', 'BaseSha256': 'BASE_SHA256',
          'MtpRepo': 'MTP_REPO', 'MtpFile': 'MTP_FILE', 'MtpRev': 'MTP_REV', 'MtpSha256': 'MTP_SHA256',
          'Head': 'HEAD', 'MinRamKb': 'MIN_RAM_KB', 'PeakGb': 'MODEL_PEAK_GB', 'Ram': 'MODEL_RAM'}


def bash_models():
    """The model table of install.sh: the defaults set before `case $MODEL in`, then each model's assignments."""
    text = (ROOT / 'install.sh').read_text()
    block = text[text.index('case $MODEL in'):]
    block = block[:block.index('\nesac')]
    defaults = dict(BASE_REV='main', BASE_SHA256='', MTP_REPO='', MTP_FILE='', MTP_REV='main', MTP_SHA256='', HEAD='graft')
    models = {}
    for name, body in re.findall(r'^  ([0-9a-z.-]+)\)\n(.*?);;', block, flags=re.S | re.M):
        values = dict(defaults)
        body = re.sub(r'#.*', '', body)
        for key, quoted, bare in re.findall(r'\b([A-Z][A-Z0-9_]*)=(?:"([^"]*)"|([^\s;]*))', body):
            value = quoted or bare
            values[key] = re.sub(r'\$([A-Z_0-9]+)', lambda m: values.get(m.group(1), m.group(0)), value)
        models[name] = values
    return models


class InstallPs1(unittest.TestCase):
    """install.ps1 is install.sh for Windows: the same models and pins, the same engine sources, the same verdict
    about a CPU. PowerShell also runs on Linux and macOS, where --check, --models-json and --engine-id work."""

    @classmethod
    def setUpClass(cls):
        cls.pwsh = shutil.which('pwsh')
        if cls.pwsh is None:
            raise unittest.SkipTest('needs PowerShell (pwsh)')

    def ps(self, *args, **env):
        base = {k: v for k, v in os.environ.items() if not k.startswith('OPENSET_LLM_')}
        return subprocess.run([self.pwsh, '-NoLogo', '-NoProfile', '-File', str(ROOT / 'install.ps1'), *args],
                              env={**base, **env}, text=True, capture_output=True, timeout=60)

    def test_model_table_is_install_sh_s(self):
        result = self.ps('--models-json')
        self.assertEqual(result.returncode, 0, result.stderr)
        ours, theirs = json.loads(result.stdout), bash_models()
        self.assertEqual(sorted(ours), sorted(theirs))
        self.assertEqual(sorted(theirs), ['27b', '27b-2.5', '2b', '4b', '9b'])
        for model, fields in ours.items():
            for field, name in FIELDS.items():
                self.assertEqual(str(fields[field]), theirs[model][name], f'{model} {field}')

    def test_engine_id_names_the_fork_commit_and_follows_the_kernels(self):
        fork = re.search(r'^FORK_SHA=(\w+)', (ROOT / 'install.sh').read_text(), flags=re.M).group(1)
        first = self.ps('--engine-id').stdout.split()
        self.assertEqual(first[:2], [fork, 'windows'])
        self.assertRegex(first[2], r'^[0-9a-f]{16}$')
        with tempfile.TemporaryDirectory() as tmp:
            copy = Path(tmp) / 'repo'
            shutil.copytree(ROOT, copy, ignore=shutil.ignore_patterns('.git', '__pycache__'))
            (copy / 'kernels/ptq1-os.h').write_text((copy / 'kernels/ptq1-os.h').read_text() + '\n// changed\n')
            changed = subprocess.run([self.pwsh, '-NoLogo', '-NoProfile', '-File', str(copy / 'install.ps1'), '--engine-id'],
                                     text=True, capture_output=True, timeout=60).stdout.split()
        self.assertEqual(changed[:2], first[:2])
        self.assertNotEqual(changed[2], first[2])

    def test_every_script_installs_from_the_same_repository(self):
        slugs = set()
        for name in ('get.sh', 'install.sh', 'get.ps1', 'install.ps1', 'openset-llm.ps1'):
            found = re.findall(r"OPENSET_LLM_REPO[^\n]*?['\-]([\w.-]+/openset-llm)\b", (ROOT / name).read_text())
            self.assertTrue(found, name)
            slugs.update(found)
        self.assertEqual(len(slugs), 1, slugs)

    def test_check_names_the_same_path_as_install_sh(self):
        with tempfile.TemporaryDirectory() as tmp:
            tools = Path(tmp) / 'tools'
            tools.mkdir()
            fakes = {
                'uname': 'case "$1" in -m) echo x86_64 ;; *) echo Linux ;; esac\n',
                'grep': 'for last; do :; done\n'
                        'if [ "$last" = /proc/cpuinfo ]; then\n'
                        '  case " $* " in *"model name"*) echo "model name : Fixture CPU" ;; *) echo "flags : $FIXTURE_FLAGS" ;; esac\n'
                        '  exit 0\nfi\n'
                        f'exec {shutil.which("grep")} "$@"\n',
                'awk': 'for last; do :; done\n'
                       'if [ "$last" = /proc/meminfo ]; then echo 16000000; exit 0; fi\n'
                       f'exec {shutil.which("awk")} "$@"\n',
            }
            for name, body in fakes.items():
                (tools / name).write_text('#!/bin/sh\n' + body)
                (tools / name).chmod(0o755)
            home = str(Path(tmp) / 'home')
            for cpu, flags in CPUS.items():
                with self.subTest(cpu=cpu):
                    bash = subprocess.run(['bash', str(ROOT / 'install.sh'), '--check'], text=True, capture_output=True, timeout=30,
                                          env={**os.environ, 'OPENSET_LLM_HOME': home, 'FIXTURE_FLAGS': flags,
                                               'PATH': str(tools) + os.pathsep + os.environ['PATH']})
                    ps = self.ps('--check', OPENSET_LLM_HOME=home, OPENSET_LLM_CPU_FLAGS=flags, OPENSET_LLM_MEM_KB='16000000')
                    self.assertEqual(ps.returncode, 0, ps.stderr)
                    path = [line for line in re.sub(r'\x1b\[[0-9;]*m', '', bash.stdout).splitlines() if 'Path:' in line]
                    self.assertEqual([line for line in ps.stdout.splitlines() if 'Path:' in line], path)
                    self.assertTrue(path)

    def test_check_refuses_a_machine_too_small_and_names_a_model_that_fits(self):
        with tempfile.TemporaryDirectory() as home:
            result = self.ps('--check', OPENSET_LLM_HOME=home, OPENSET_LLM_CPU_FLAGS=CPUS['zen3'], OPENSET_LLM_MEM_KB='3900000')
            self.assertEqual(result.returncode, 1)
            self.assertIn('at least 8 GB', result.stderr)
            self.assertIn('--model 9b', result.stderr)
            self.assertEqual(self.ps('--check', '--model', '9b', OPENSET_LLM_HOME=home, OPENSET_LLM_CPU_FLAGS=CPUS['zen3'],
                                     OPENSET_LLM_MEM_KB='3900000').returncode, 0)
            unknown = self.ps('--check', '--model', '1b', OPENSET_LLM_HOME=home)
            self.assertEqual(unknown.returncode, 1)
            self.assertIn('unknown model', unknown.stderr)

    def test_options_that_exclude_each_other(self):
        for other in (('--bin-url', 'https://example.invalid/engine.zip'), ('--portable',)):
            result = self.ps('--prebuilt', *other)
            self.assertEqual(result.returncode, 1)
            self.assertIn('cannot be used together', result.stderr)
        self.assertEqual(self.ps('--frobnicate').returncode, 2)


class PowerShellScripts(unittest.TestCase):
    def test_every_script_parses(self):
        pwsh = shutil.which('pwsh')
        if pwsh is None:
            self.skipTest('needs PowerShell (pwsh)')
        for script in sorted(ROOT.glob('*.ps1')):
            check = ("$e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($args[0], [ref]$null, [ref]$e); "
                     "if ($e) { $e | ForEach-Object { $_.ToString() }; exit 1 }")
            result = subprocess.run([pwsh, '-NoLogo', '-NoProfile', '-Command', f'& {{ {check} }} "{script}"'],
                                    text=True, capture_output=True, timeout=60)
            self.assertEqual(result.returncode, 0, f'{script.name}: {result.stdout}{result.stderr}')

    def test_cmd_wrappers_use_windows_line_endings_and_pass_arguments_through(self):
        for name in ('serve', 'start', 'install'):
            data = (ROOT / f'{name}.cmd').read_bytes()
            self.assertNotIn(b'\n', data.replace(b'\r\n', b''), name)
            self.assertIn(f'-File "%~dp0{name}.ps1" %*'.encode(), data)


if __name__ == '__main__':
    unittest.main()
