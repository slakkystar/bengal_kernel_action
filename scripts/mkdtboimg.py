#!/usr/bin/env python3
import argparse
import struct
import sys

MAGIC = 0xD7B7AB1E
HEADER_SIZE = 32
ENTRY_SIZE = 32
ENTRIES_OFFSET = HEADER_SIZE
VERSION = 0


def create(args):
    inputs = []
    for path in args.input:
        with open(path, "rb") as f:
            inputs.append(f.read())

    data_offset = ENTRIES_OFFSET + ENTRY_SIZE * len(inputs)
    total_size = data_offset + sum(len(dtb) for dtb in inputs)

    if args.pad_size and total_size > args.pad_size:
        raise SystemExit("dtbo image is larger than the requested pad size")

    with open(args.output, "wb") as out:
        out.write(struct.pack(
            ">8I", MAGIC, total_size, HEADER_SIZE, ENTRY_SIZE,
            len(inputs), ENTRIES_OFFSET, args.page_size, VERSION))

        offset = data_offset
        for dtb in inputs:
            out.write(struct.pack(">4I", len(dtb), offset, 0, 0))
            out.write(b"\0" * (ENTRY_SIZE - 16))
            offset += len(dtb)

        for dtb in inputs:
            out.write(dtb)

        if not args.pad_size:
            pad_size = (-total_size) % args.page_size
        else:
            pad_size = args.pad_size - total_size
        out.write(b"\0" * pad_size)


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)

    create_parser = sub.add_parser("create")
    create_parser.add_argument("-o", "--output", required=True)
    create_parser.add_argument("--page-size", type=int, default=4096)
    create_parser.add_argument("--pad-size", type=int)
    create_parser.add_argument("input", nargs="+")
    create_parser.set_defaults(func=create)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    sys.exit(main())
