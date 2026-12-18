#!/usr/bin/env python3
"""Small read-only unzip shim for the Windows packaging scripts.

Implements the Info-ZIP forms used by pack_love.sh:
  unzip -Z1 archive.zip
  unzip -p archive.zip path/inside/archive
"""
import sys
import zipfile


def main(argv):
    if len(argv) == 2 and argv[0] == "-Z1":
        with zipfile.ZipFile(argv[1], "r") as archive:
            for name in archive.namelist():
                print(name)
        return 0

    if len(argv) == 3 and argv[0] == "-p":
        with zipfile.ZipFile(argv[1], "r") as archive:
            sys.stdout.buffer.write(archive.read(argv[2]))
        return 0

    sys.stderr.write("unzip shim: unsupported arguments: %r\\n" % argv)
    return 2


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1:]))
    except (OSError, zipfile.BadZipFile, KeyError) as exc:
        sys.stderr.write("unzip: %s\\n" % exc)
        raise SystemExit(1)
