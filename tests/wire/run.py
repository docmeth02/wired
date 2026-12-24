#!/usr/bin/env python3
"""Runs the tests for the terminal client wire.

  WIRE_BIN=/path/to/wire WIRED_BIN=/path/to/wired tests/wire/run.py [options] [pattern ...]

It uses the runner and the server harness of tests/integration and takes the same options.
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "integration"))

import run as integration  # noqa: E402, found in tests/integration

if __name__ == "__main__":
    integration.__doc__ = __doc__
    integration.HERE = HERE
    sys.path.insert(0, HERE)
    sys.exit(integration.main())
