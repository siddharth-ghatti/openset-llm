"""Which machine a test can run on.

Most install.sh and serve tests put fake tools in front of the real ones but still read this machine through /proc,
so they only mean something on Linux. The macOS branches have their own fakes (test_macos_paths.py) and run anywhere.
"""
import sys
import unittest

linux_host = unittest.skipUnless(sys.platform.startswith('linux'),
                                 "reads this machine through /proc (Linux); the macOS paths are in test_macos_paths.py")
