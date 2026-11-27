import os
import tempfile

# Settings and recent files resolve from ~ at import time. Point HOME at a
# throwaway directory before anything imports `void`, so tests never read the
# user's real config or write to their recent-files list.
_TEST_HOME = tempfile.mkdtemp(prefix="void-test-home-")
os.environ["HOME"] = _TEST_HOME
os.environ.pop("XDG_CONFIG_HOME", None)
os.environ.pop("XDG_STATE_HOME", None)
# Never let a test reach the real system clipboard: without a display no
# clipboard tool is detected (clipboard tests install fake tools themselves).
os.environ.pop("DISPLAY", None)
os.environ.pop("WAYLAND_DISPLAY", None)

import pytest  # noqa: E402


@pytest.fixture(autouse=True)
def _fresh_messages_and_clipboard():
    from void.core import clipboard
    from void.ui import messages
    messages.reset()
    clipboard.reset()
    clipboard.osc52_writer = None
    yield
    clipboard.reset()
    clipboard.osc52_writer = None
