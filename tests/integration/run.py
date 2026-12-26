#!/usr/bin/env python3
"""Runs the integration tests for wired and trackerd.

  WIRED_BIN=/path/to/wired TRACKERD_BIN=/path/to/trackerd tests/integration/run.py [options] [pattern ...]

A pattern selects the tests whose name (module.class.method) contains it; * and ? are wildcards.
Tests that need a daemon are skipped if its variable is not set. The exit status is 0 if nothing
failed and every expected failure still fails.
"""

import argparse
import concurrent.futures
import fnmatch
import os
import re
import signal
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import client       # noqa: E402


class Result(unittest.TestResult):
    """The result of a single test; adds the output of its daemons to a failure."""

    def __init__(self):
        super().__init__()
        self.started = time.monotonic()
        self.seconds = 0.0

    def stopTest(self, test):
        super().stopTest(test)
        self.seconds = time.monotonic() - self.started

    def _add_output(self, problems, test, err):
        # The daemons still run and their folders still exist while a problem is recorded.
        message = str(err[1])
        output = "\n".join(daemon.log_tail() for daemon in getattr(test, "daemons", [])
                           if os.path.exists(daemon.log_path) and daemon.log_tail() not in message)
        if output:
            failed, description = problems[-1]
            problems[-1] = (failed, description + output + "\n")

    def addError(self, test, err):
        super().addError(test, err)
        self._add_output(self.errors, test, err)

    def addFailure(self, test, err):
        super().addFailure(test, err)
        self._add_output(self.failures, test, err)

    def addSubTest(self, test, subtest, err):
        super().addSubTest(test, subtest, err)
        if err is not None:
            problems = self.failures if issubclass(err[0], test.failureException) else self.errors
            self._add_output(problems, test, err)

    @property
    def outcome(self):
        if self.errors or self.failures:
            return "FAIL"
        if self.unexpectedSuccesses:
            return "UNEXPECTED SUCCESS"
        if self.skipped:
            return "skipped"
        if self.expectedFailures:
            return "expected failure"
        return "ok"


def all_tests(suite):
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            yield from all_tests(item)
        else:
            yield item


def selected(test, patterns):
    return not patterns or any(fnmatch.fnmatchcase(test.id(), "*%s*" % pattern) for pattern in patterns)


def cause(description):
    """The first line of the error in a traceback."""
    lines = [line for line in description.splitlines() if re.match(r"[\w.]+(Error|Exception|Closed|Timeout|Failed)\b", line)]
    return lines[-1] if lines else description.strip().splitlines()[-1]


def run(test):
    result = Result()
    test.run(result)
    return test, result


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("pattern", nargs="*", help="run only the tests whose name contains this")
    parser.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 4,
                        help="number of tests to run at the same time (default: number of processors)")
    parser.add_argument("-l", "--list", action="store_true", help="only list the tests")
    parser.add_argument("-t", "--tagged", action="store_true",
                        help="give every command after the login a tag, in a session with the extension for it")
    parser.add_argument("-v", "--verbose", action="store_true",
                        help="show every test with its time, and the errors behind expected failures")
    options = parser.parse_args()

    # Background jobs of a shell ignore SIGINT, and the daemons would inherit that.
    signal.signal(signal.SIGINT, signal.default_int_handler)

    client.TAGGED = options.tagged

    loader = unittest.TestLoader()
    tests = [test for test in all_tests(loader.discover(HERE, "test_*.py")) if selected(test, options.pattern)]
    if not tests:
        parser.error("no test matches")
    if options.list:
        print("\n".join(test.id() for test in tests))
        return 0

    started = time.monotonic()
    totals = {}
    problems = []
    skip_reasons = set()
    with concurrent.futures.ThreadPoolExecutor(max(1, options.jobs)) as pool:
        for future in concurrent.futures.as_completed([pool.submit(run, test) for test in tests]):
            test, result = future.result()
            outcome = result.outcome
            totals[outcome] = totals.get(outcome, 0) + 1
            skip_reasons.update(reason for _, reason in result.skipped)
            if options.verbose or outcome in ("FAIL", "UNEXPECTED SUCCESS"):
                print("%-18s %5.1f s  %s" % (outcome, result.seconds, test.id()), flush=True)
            if options.verbose:
                for _, description in result.expectedFailures:
                    print("    " + cause(description)[:250])
            problems += [(str(failed), description) for failed, description in result.errors + result.failures]

    for name, description in problems:
        print("\n%s\n%s\n%s" % ("=" * 70, name, description))
    for reason in sorted(skip_reasons):
        print("Skipped: %s" % reason)
    print("%d tests in %.1f s: %s" % (len(tests), time.monotonic() - started,
                                      ", ".join("%d %s" % (count, name) for name, count in sorted(totals.items()))))
    return 1 if problems or "UNEXPECTED SUCCESS" in totals else 0


if __name__ == "__main__":
    sys.exit(main())
