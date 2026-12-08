# SPDX-License-Identifier: MIT
"""Validate a MiruShin v1 response against one endpoint's JSON Schema."""

import argparse
import json
from pathlib import Path
import sys

from jsonschema import Draft202012Validator, FormatChecker

SCHEMA_PATH = Path(__file__).parent.parent / "schemas" / "mirushin-v1.schema.json"
ENDPOINTS = ("capabilities", "catalog", "meta", "chapters", "pages", "streamDetails", "segments")


def validator(endpoint):
    schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
    schema["$ref"] = f"#/$defs/{endpoint}"
    return Draft202012Validator(schema, format_checker=FormatChecker())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("endpoint", choices=ENDPOINTS)
    parser.add_argument("response", nargs="?", type=Path, help="Defaults to stdin.")
    options = parser.parse_args()
    try:
        if options.response:
            document = json.loads(options.response.read_text(encoding="utf-8"))
        else:
            document = json.load(sys.stdin)
    except (ValueError, OSError) as error:
        parser.exit(1, f"Invalid JSON response ({type(error).__name__}).\n")
    valid = True
    for error in validator(options.endpoint).iter_errors(document):
        valid = False
        location = "/".join(str(component) for component in error.absolute_path)
        print(f"/{location}: failed {error.validator} validation", file=sys.stderr)
    return 0 if valid else 1


if __name__ == "__main__":
    sys.exit(main())
