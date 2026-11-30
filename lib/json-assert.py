#!/usr/bin/env python3
"""Assert that a JSON document on stdin holds a real number >= a minimum.

Usage:  json-assert.py <dotted.path> <min> [max-bytes]

The path walks objects by key and arrays by index (items.0.count). The value
must be an actual JSON number: "42" (a string), true (a boolean -- Python
treats it as 1), null, NaN or Infinity are rejected, because an API that
starts returning those has changed and the check can no longer verify it.

Exit 0 with "path = value" when the assertion holds, 1 with the reason when
it does not, 2 on bad arguments.
"""

import json
import math
import sys


def no_duplicates(pairs):
    """object_pairs_hook: reject {"k": 1, "k": 2}. json.loads would silently keep
    the LAST value, so a document could say two things and we would believe
    whichever came second."""
    seen = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError(f"duplicate key '{key}'")
        seen[key] = value
    return seen


MAX_BYTES = 1024 * 1024


def reject_constant(name):
    raise ValueError(f"non-standard JSON constant {name}")


def walk(data, path):
    for part in path.split("."):
        if isinstance(data, dict):
            if part not in data:
                return None, f"key '{part}' missing"
            data = data[part]
        elif isinstance(data, list):
            if not part.isdigit() or int(part) >= len(data):
                return None, f"index '{part}' not in array of {len(data)}"
            data = data[int(part)]
        else:
            return None, f"cannot descend into {type(data).__name__} at '{part}'"
    return data, None


def main():
    if len(sys.argv) not in (3, 4):
        print("usage: json-assert.py <dotted.path> <min> [max-bytes]")
        return 2
    max_bytes = MAX_BYTES
    if len(sys.argv) == 4:
        if not sys.argv[3].isdigit() or int(sys.argv[3]) < 1:
            print(f"max-bytes '{sys.argv[3]}' is not a positive integer")
            return 2
        max_bytes = int(sys.argv[3])
    path = sys.argv[1]
    try:
        minimum = float(sys.argv[2])
    except ValueError:
        print(f"minimum '{sys.argv[2]}' is not a number")
        return 2
    if not path or not math.isfinite(minimum):
        print("empty path or non-finite minimum")
        return 2

    raw = sys.stdin.buffer.read(max_bytes + 1)
    if len(raw) > max_bytes:
        print(f"response larger than {max_bytes} bytes -- refusing to parse")
        return 1
    if not raw.strip():
        print("empty response body")
        return 1
    try:
        doc = json.loads(raw.decode("utf-8"), parse_constant=reject_constant, object_pairs_hook=no_duplicates)
    except (ValueError, UnicodeDecodeError) as e:
        print(f"response is not valid JSON: {e}")
        return 1

    value, err = walk(doc, path)
    if err:
        print(f"field '{path}' missing from response ({err}) -- API changed?")
        return 1
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        print(f"field '{path}' is not a JSON number: {json.dumps(value)[:60]}")
        return 1
    if isinstance(value, float) and not math.isfinite(value):
        print(f"field '{path}' is not finite: {value}")
        return 1
    if value < minimum:
        print(f"{path} is {value}, expected at least {sys.argv[2]} -- data loss?")
        return 1
    print(f"{path} = {value}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
