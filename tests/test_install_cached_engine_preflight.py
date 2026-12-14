import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from hosts import linux_host

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ("dirname", "grep", "cut", "sed", "awk", "cat", "mkdir", "chmod", "cksum", "git")


@linux_host
class CachedEnginePreflightTest(unittest.TestCase):
    """A run whose engine is already built for these sources compiles nothing, so it needs no compiler."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.prefix = self.work / "installation"
        self.source = self.work / "source"
        self.tools = self.work / "tools"
        for path in (self.tools, self.source / "patches", self.source / "kernels",
                     self.prefix / "bin", self.prefix / "models"):
            path.mkdir(parents=True)
        shutil.copy(ROOT / "install.sh", self.source / "install.sh")
        (self.source / "patches/0001.patch").write_text("patch bytes")
        (self.source / "kernels/kernel.h").write_text("kernel bytes")
        (self.source / "patches/apply.sh").write_text('printf recipe-v1 > "$1/recipe.txt"\n')
        (self.prefix / "models/model.gguf").write_bytes(b"cached model")
        self.command(self.prefix / "bin/llama-server", "#!/bin/sh\nexit 0\n")
        (self.prefix / "bin/.stamp").write_text(self.engine_stamp() + "\n")
        # a PATH with the run's own tools and no compiler, apt or sudo: `command -v cmake` cannot succeed
        for name in TOOLS:
            executable = shutil.which(name)
            if executable:
                (self.tools / name).symlink_to(executable)
        self.command(self.tools / "uname", "#!/bin/sh\ncase $1 in -m) echo x86_64 ;; *) echo Linux ;; esac\n")
        self.command(self.tools / "id", "#!/bin/sh\necho 0\n")
        self.command(self.tools / "curl", "#!/bin/sh\nexit 1\n")   # never reached: the model is prepared
        self.command(self.tools / "df", "#!/bin/sh\nprintf 'Filesystem 1024-blocks Used Available Capacity Mounted\\nfixture 999999999 0 999999999 0%% /\\n'\n")
        self.command(self.tools / "du", "#!/bin/sh\ncase $1 in\n  -skL) printf '0\\t%s\\n' \"${2:-.}\" ;;\n  *) printf '6.0G\\t%s\\n' \"${2:-.}\" ;;\nesac\n")
        # the no-sudo fallback's venv, whose pip installs nothing: cmake stays missing, as it does offline
        self.command(self.tools / "python3", f"""#!/bin/sh
case "$*" in
  '-m venv '*) mkdir -p "$3/bin"; printf '#!/bin/sh\\nexit 0\\n' > "$3/bin/pip"; chmod +x "$3/bin/pip"; exit 0 ;;
esac
exec {sys.executable} "$@"
""")
        self.env = {**os.environ, "OPENSET_LLM_HOME": str(self.prefix), "PATH": str(self.tools)}
        self.env.pop("OPENSET_LLM_BIN_URL", None)

    def engine_stamp(self):
        # the stamp install.sh writes next to an engine it built from these sources: take the expression
        # from the script so the fixture cannot drift from it
        lines = (ROOT / "install.sh").read_text().splitlines()
        assignment = next(line.strip() for line in lines if line.strip().startswith("stamp="))
        fork_sha = next(line for line in lines if line.startswith("FORK_SHA=")).split("=", 1)[1]
        return subprocess.run(
            ["/bin/bash", "-c", 'HERE=$1; FORK_SHA=$2; PORTABLE=0; eval "$3"; printf %s "$stamp"',
             "_", str(self.source), fork_sha, assignment],
            text=True, capture_output=True, check=True).stdout

    def command(self, path, content):
        path.write_text(content)
        path.chmod(0o755)

    def install(self):
        return subprocess.run(["/bin/bash", str(self.source / "install.sh"), "--no-mtp"],
                              env=self.env, text=True, capture_output=True, timeout=15)

    def test_a_cached_engine_is_not_asked_for_a_compiler(self):
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        output = result.stdout + result.stderr
        self.assertIn("already built", output)
        self.assertNotIn("Installing:", output)
        self.assertFalse((self.prefix / "venv").exists(), "the run set up a build venv for no build")

    def test_a_missing_stamp_still_asks_for_the_compiler(self):
        (self.prefix / "bin/.stamp").unlink()
        result = self.install()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing cmake", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
