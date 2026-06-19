#!/usr/bin/env python3
# FROZEN ORACLE (test fixture). Exit 0 = pass, 1 = fail.
import sys
from add import add


def check():
    assert add(2, 3) == 5, "add(2,3)"
    assert add(-1, 1) == 0, "add(-1,1)"
    assert add(0, 0) == 0, "add(0,0)"
    print("L0 OK: add checks passed")


if __name__ == "__main__":
    try:
        check()
    except Exception as e:
        print(f"L0 FAIL: {e}", file=sys.stderr); sys.exit(1)
