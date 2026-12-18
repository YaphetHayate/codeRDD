"""Run exactly one pytest item. A zero exit code alone can also mean skipped."""
import os
import sys
from pathlib import Path

import pytest


class SingleItem:
    def __init__(self, path, selector):
        self.path = path
        self.selector = selector
        self.passed = False
        self.calls = 0
        self.incomplete = False

    def pytest_collection_finish(self, session):
        if len(session.items) != 1:
            raise pytest.UsageError("RDD requires exactly one item; specify the parameter ID")
        item = session.items[0]
        if (Path(item.path).resolve() != self.path.resolve()
                or item.nodeid.partition("::")[2] != self.selector):
            raise pytest.UsageError("RDD requires an exact pytest node ID")

    def pytest_runtest_logreport(self, report):
        if not report.passed or hasattr(report, "wasxfail"):
            self.incomplete = True
        if report.when == "call":
            self.calls += 1
            self.passed = report.passed


def main():
    path, selector = Path(sys.argv[1]), sys.argv[2]
    sys.path.insert(0, os.getcwd())
    guard = SingleItem(path, selector)
    result = pytest.main(["-q", "--tb=short", "-rs", "-p", "no:cacheprovider",
                          "-o", "addopts=", str(path) + "::" + selector], plugins=[guard])
    if result == 0 and guard.calls == 1 and guard.passed and not guard.incomplete:
        print("RDD_PASS " + selector)
    return result


if __name__ == "__main__":
    sys.exit(main())
