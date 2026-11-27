import os
import tempfile

# Settings and recent files resolve from ~ at import time. Point HOME at a
# throwaway directory before anything imports `void`, so tests never read the
# user's real config or write to their recent-files list.
_TEST_HOME = tempfile.mkdtemp(prefix="void-test-home-")
os.environ["HOME"] = _TEST_HOME
os.environ.pop("XDG_CONFIG_HOME", None)
os.environ.pop("XDG_STATE_HOME", None)
