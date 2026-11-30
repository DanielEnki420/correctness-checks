#!/usr/bin/env python3
"""Evaluate NVMe SMART health data read from stdin.

Usage:  smart-eval.py <wear-limit-percent>

Accepted input, detected automatically:
  * nvme-cli JSON   `nvme smart-log -o json`  (preferred: no text parsing)
      keys critical_warning (int, or object with "value" in verbose mode),
      avail_spare, spare_thresh, percent_used, media_errors
  * smartctl JSON   `smartctl -j -A`, section nvme_smart_health_information_log
  * nvme-cli text   `nvme smart-log`  ("critical_warning : 0x1", "100%", ...)
  * smartctl text   ("Critical Warning: 0x00", "Available Spare: 100%", ...)

Every one of the five fields is required and range-checked. A missing,
duplicated, non-integer or out-of-range value means the format changed or the
data is garbage -- that is a failure, never a silent pass.

Exit 0 healthy, 1 unhealthy or unverifiable (reason on stdout), 2 usage.
"""

import json
import re
import sys

# canonical name -> (min, max)
FIELDS = {
    "critical_warning": (0, 255),
    "available_spare": (0, 100),
    "available_spare_threshold": (0, 100),
    "percentage_used": (0, 255),
    "media_errors": (0, 2**128 - 1),
}
ALIASES = {
    # nvme-cli JSON
    "avail_spare": "available_spare",
    "spare_thresh": "available_spare_threshold",
    "percent_used": "percentage_used",
    # smartctl text, normalised to lower_snake
    "media_and_data_integrity_errors": "media_errors",
}
CW_BITS = [
    "available spare below threshold",
    "temperature threshold exceeded",
    "NVM subsystem reliability degraded",
    "media placed in read-only mode",
    "volatile memory backup failed",
    "persistent memory region read-only",
]


class BadDataError(Exception):
    pass


def canonical(key):
    key = re.sub(r"[^a-z0-9]+", "_", key.strip().lower()).strip("_")
    return ALIASES.get(key, key)


def parse_int_text(raw):
    v = raw.strip().rstrip("%").strip()
    if re.fullmatch(r"0[xX][0-9a-fA-F]+", v):
        return int(v, 16)
    if re.fullmatch(r"\d{1,3}(,\d{3})+", v):
        v = v.replace(",", "")
    if re.fullmatch(r"\d+", v):
        return int(v)
    raise BadDataError(f"unparseable value {raw.strip()!r}")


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


def from_json(text):
    try:
        doc = json.loads(text, object_pairs_hook=no_duplicates)
    except ValueError as e:
        raise BadDataError(f"invalid JSON: {e}") from e
    if not isinstance(doc, dict):
        raise BadDataError("JSON is not an object")
    if isinstance(doc.get("nvme_smart_health_information_log"), dict):
        doc = doc["nvme_smart_health_information_log"]
    values = {}
    for key, val in doc.items():
        name = canonical(key)
        if name not in FIELDS:
            continue
        if name == "critical_warning" and isinstance(val, dict):
            val = val.get("value")
        if isinstance(val, bool) or not isinstance(val, int):
            raise BadDataError(f"field '{name}' is not an integer: {json.dumps(val)}")
        if name in values:
            raise BadDataError(f"field '{name}' appears twice")
        values[name] = val
    return values


def from_text(text):
    values = {}
    for line in text.splitlines():
        m = re.match(r"^\s*([A-Za-z][A-Za-z0-9 _/-]*?)\s*:\s*(.*?)\s*$", line)
        if not m:
            continue
        name = canonical(m.group(1))
        if name not in FIELDS:
            continue
        if name in values:
            raise BadDataError(f"field '{name}' appears twice")
        try:
            values[name] = parse_int_text(m.group(2))
        except BadDataError as e:
            raise BadDataError(f"field '{name}': {e}") from e
    return values


def evaluate(values, wear_limit):
    missing = [f for f in FIELDS if f not in values]
    if missing:
        raise BadDataError(f"SMART field(s) missing: {', '.join(missing)} -- output format changed?")
    for name, (lo, hi) in FIELDS.items():
        if not lo <= values[name] <= hi:
            raise BadDataError(f"field '{name}'={values[name]} outside {lo}..{hi}")

    problems = []
    cw = values["critical_warning"]
    if cw:
        bits = [desc for i, desc in enumerate(CW_BITS) if cw & (1 << i)]
        problems.append(f"critical_warning=0x{cw:02x} ({', '.join(bits) or 'unknown bits'})")
    if values["media_errors"] > 0:
        problems.append(f"{values['media_errors']} media errors -- data integrity at risk")
    if values["percentage_used"] >= wear_limit:
        problems.append(f"wear {values['percentage_used']}% -- plan replacement")
    if values["available_spare"] < values["available_spare_threshold"]:
        problems.append(
            f"spare blocks {values['available_spare']}% below threshold "
            f"{values['available_spare_threshold']}% -- failure imminent"
        )
    return problems


def main():
    if len(sys.argv) != 2 or not sys.argv[1].isdigit():
        print("usage: smart-eval.py <wear-limit-percent>")
        return 2
    wear_limit = int(sys.argv[1])
    text = sys.stdin.read()
    if not text.strip():
        print("SMART output empty")
        return 1
    is_json = text.lstrip().startswith("{")
    try:
        values = from_json(text) if is_json else from_text(text)
        problems = evaluate(values, wear_limit)
    except BadDataError as e:
        print(f"cannot verify SMART data ({'json' if is_json else 'text'}): {e}")
        return 1
    if problems:
        print("; ".join(problems))
        return 1
    print(
        f"healthy: wear {values['percentage_used']}%, spare {values['available_spare']}% "
        f"(threshold {values['available_spare_threshold']}%), 0 media errors "
        f"[{'json' if is_json else 'text'}]"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
