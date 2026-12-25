#!/usr/bin/env python3
"""Tests the real Mac client against a real server.

  CLIENT_APP="/path/to/Wired Classic.app" UIDRIVER_LIBRARY=/path/to/uidriver.dylib WIRED_BIN=/path/to/wired \\
    tests/client/run.py [options] [pattern ...]

The options are those of tests/integration/run.py. Every test starts its own client and server. The
windows of the client are invisible; UIDRIVER_VISIBLE=1 shows them. If UITEST_IMAGES names a folder,
images of all windows in all languages are saved there.
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "integration"))

# The runner of the integration tests, which also finds its modules first.
import run

if __name__ == "__main__":
    run.HERE = HERE
    # Later options win. Every client is a whole application.
    sys.argv.insert(1, "--jobs=6")
    sys.exit(run.main())
