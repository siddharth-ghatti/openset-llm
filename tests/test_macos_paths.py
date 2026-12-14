import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
GIB = 1024 ** 3


class MacosPaths(unittest.TestCase):
    """install.sh --check, serve and bench/quick.sh take their Mac branches from uname -s / -m and read the machine
    through sysctl; fakes of both in front of the real ones run those branches on any machine (CI is Linux)."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        work = Path(self.temp.name)
        self.tools = work / 'tools'
        self.tools.mkdir()
        self.write(self.tools / 'uname',
                   '#!/bin/sh\ncase "$1" in -m) echo "$FAKE_ARCH" ;; -sr) echo "Darwin 25.0.0" ;; *) echo Darwin ;; esac\n')
        self.write(self.tools / 'sysctl',
                   '#!/bin/sh\n[ "$1" = -n ] && shift\n'
                   'case "$1" in\n'
                   '  hw.memsize) echo "$FAKE_MEM" ;;\n'
                   '  machdep.cpu.brand_string) echo "Apple M2" ;;\n'
                   '  hw.perflevel0.physicalcpu) echo 4 ;;\n'
                   '  hw.ncpu|hw.logicalcpu|hw.physicalcpu) echo 8 ;;\n'
                   '  *) exit 1 ;;\n'
                   'esac\n')
        self.prefix = work / 'home'
        (self.prefix / 'bin').mkdir(parents=True)
        (self.prefix / 'models').mkdir()
        (self.prefix / 'models/model.gguf').touch()
        self.write(self.prefix / 'bin/llama-server',
                   '#!/usr/bin/env python3\nimport json, os, sys\n'
                   'print(json.dumps({"argv": sys.argv[1:], "multicol": os.environ.get("GGML_METAL_PTQ1_MULTICOL"),'
                   ' "x1": os.environ.get("GGML_X1"), "adapt": os.environ.get("LLAMA_SPEC_ADAPT")}))\n')

    @staticmethod
    def write(path, text):
        path.write_text(text)
        path.chmod(0o755)

    def env(self, arch='arm64', mem=16 * GIB):
        return {**os.environ, 'OPENSET_LLM_HOME': str(self.prefix), 'FAKE_ARCH': arch, 'FAKE_MEM': str(mem),
                'PATH': str(self.tools) + os.pathsep + os.environ['PATH']}

    def install(self, *args, **machine):
        return subprocess.run(['bash', str(ROOT / 'install.sh'), *args], env=self.env(**machine),
                              text=True, capture_output=True, timeout=15)

    def serve(self, *args, **machine):
        return subprocess.run(['bash', str(ROOT / 'serve'), '--no-resume', *args], env=self.env(**machine),
                              text=True, capture_output=True, timeout=15)

    def served(self, *args):
        result = self.serve(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout.strip().splitlines()[-1]), result.stderr

    def test_check_names_the_metal_path_on_apple_silicon(self):
        result = self.install('--check')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Apple M2', result.stdout)
        self.assertIn('Metal', result.stdout)
        self.assertIn('16384 MiB', result.stdout)

    def test_check_refuses_macs_below_16_gb(self):
        result = self.install('--check', mem=8 * GIB)
        self.assertEqual(result.returncode, 1)
        self.assertIn('16 GB', result.stderr)

    def test_check_holds_small_models_to_their_own_floor(self):
        result = self.install('--check', '--model', '9b', mem=8 * GIB)
        self.assertEqual(result.returncode, 0, result.stderr)
        result = self.install('--check', '--model', '27b-2.5', mem=8 * GIB)
        self.assertEqual(result.returncode, 1)
        self.assertIn('16 GB', result.stderr)

    def test_check_refuses_intel_macs(self):
        result = self.install('--check', arch='x86_64')
        self.assertEqual(result.returncode, 1)
        self.assertIn('Intel Macs are not supported', result.stdout + result.stderr)

    def test_portable_and_prebuilt_engines_exist_for_apple_silicon(self):
        for args in (('--portable',), ('--prebuilt',), ('--bin-url', 'https://example.invalid/engine.tar.gz')):
            result = self.install('--check', *args)
            self.assertEqual(result.returncode, 0, (args, result.stderr))
            self.assertIn('Metal', result.stdout, args)

    def test_no_prebuilt_engine_for_an_intel_mac(self):
        result = self.install('--check', '--prebuilt', arch='x86_64')
        self.assertEqual(result.returncode, 1)
        self.assertIn('Apple Silicon', result.stderr)

    def test_serve_runs_on_the_gpu_and_drafts_two_ahead(self):
        out, err = self.served()
        argv = out['argv']
        self.assertEqual(argv[argv.index('-ngl') + 1], '99')
        self.assertEqual(argv[argv.index('-t') + 1], '4')   # the performance cores
        self.assertEqual(argv[argv.index('--spec-draft-n-max') + 1], '2')
        self.assertEqual(out['multicol'], '1')
        self.assertIsNone(out['x1'])
        self.assertIn('Metal, 2 ahead', err)
        self.assertNotIn('AVX-512', err)

    def test_serve_depth_overrides_and_adaptive_cap(self):
        out, _ = self.served('--spec-depth', '3')
        self.assertEqual(out['argv'][out['argv'].index('--spec-draft-n-max') + 1], '3')
        out, _ = self.served('--spec-adapt')
        self.assertEqual(out['argv'][out['argv'].index('--spec-draft-n-max') + 1], '3')
        self.assertEqual(out['adapt'], '1')

    def test_serve_without_speculation_leaves_the_kernel_switch_unset(self):
        out, _ = self.served('--no-spec')
        self.assertNotIn('--spec-type', out['argv'])
        self.assertIsNone(out['multicol'])

    def test_serve_refuses_cpu_engine_features(self):
        for args in (('--kv8',), ('--kv6',), ('--kv5',), ('--fl128',), ('--multi', '2')):
            result = self.serve(*args)
            self.assertEqual(result.returncode, 2, args)
            self.assertEqual(result.stdout, '', args)

    def test_serve_cpu_mode_keeps_the_gpu_out_and_drafts_two_ahead(self):
        out, err = self.served('--cpu')
        argv = out['argv']
        self.assertEqual(argv[argv.index('-ngl') + 1], '0')
        self.assertEqual(argv[argv.index('--device') + 1], 'none')
        self.assertEqual(argv[argv.index('-t') + 1], '4')   # the performance cores
        self.assertEqual(argv[argv.index('--spec-draft-n-max') + 1], '2')
        self.assertIsNone(out['multicol'])   # the Metal kernel switch
        self.assertIsNone(out['x1'])
        self.assertIn('NEON', err)
        self.assertIn('CPU, 2 ahead', err)

    def test_serve_cpu_mode_without_speculation(self):
        out, err = self.served('--cpu', '--no-spec')
        self.assertNotIn('--spec-type', out['argv'])
        self.assertIn('speculation: off', err)

    def test_serve_cpu_mode_refuses_the_avx512_features(self):
        for args in (('--kv8',), ('--kv6',), ('--kv5',), ('--fl128',), ('--multi', '2')):
            result = self.serve('--cpu', *args)
            self.assertEqual(result.returncode, 2, args)
            self.assertEqual(result.stdout, '', args)
            self.assertIn('Mac', result.stderr, args)

    def test_serve_default_stays_on_the_gpu(self):
        out, _ = self.served()
        self.assertNotIn('--device', out['argv'])

    def test_serve_has_no_8_gb_context_warning_on_a_mac(self):
        _, err = self.served('--ctx', '16384')
        self.assertNotIn('8 GB', err)


if __name__ == '__main__':
    unittest.main()
