"""Compiler flags for the script tests' Swift module cache.

swiftc's own cache saves rebuilding the system SDK modules on every run, which
takes far longer than the tests, so normally there are no flags. A sandbox may
not let swiftc write there; the flags then name a throwaway cache in `folder`.
"""
from pathlib import Path
import subprocess
import tempfile


def flags(folder):
    try:
        cache = Path(subprocess.check_output(['getconf', 'DARWIN_USER_CACHE_DIR'], text=True).strip()) / 'clang/ModuleCache'
        cache.mkdir(parents=True, exist_ok=True)
        tempfile.TemporaryFile(dir=cache).close()
        return []
    except (OSError, subprocess.CalledProcessError):
        return ['-module-cache-path', str(Path(folder) / 'module-cache')]
