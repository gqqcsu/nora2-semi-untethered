#!/usr/bin/env python3
"""Append one structured line to test_log.md for every console test."""

import argparse
import datetime
import os

HERE = os.path.dirname(os.path.abspath(__file__))
LOG = os.path.join(HERE, "test_log.md")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state", default="fresh boot", help="console/process state")
    parser.add_argument("--variable", default="none", help="single variable under test")
    parser.add_argument("--stage", required=True, help="stage or command")
    parser.add_argument("--result", required=True, help="result summary")
    parser.add_argument("--last-line", default="unknown", help="last screen line")
    parser.add_argument("--restart", default="no", choices=["no", "HOME", "hard power 15s"])
    parser.add_argument("--c3", default="", help="cmd 1009 counter[3] buffer-manager level")
    parser.add_argument("--c6", default="", help="cmd 1009 counter[6] allocation delta")
    parser.add_argument("--aim", default="", help="aim / marker offset")
    parser.add_argument("--dose", default="", help="guard dose")
    parser.add_argument("--readback", default="", help="readback verdict")
    args = parser.parse_args()

    stamp = datetime.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S")
    extras = []
    for key, value in (("c3", args.c3), ("c6", args.c6), ("aim", args.aim),
                       ("dose", args.dose), ("readback", args.readback)):
        if value:
            extras.append(key + "=" + str(value))
    result = args.result if not extras else args.result + " [" + ", ".join(extras) + "]"
    fields = [stamp, args.state, args.variable, args.stage, result,
              args.last_line, args.restart]
    line = " | ".join(str(x).replace("|", "/").replace("\n", " ") for x in fields)

    if not os.path.exists(LOG):
        with open(LOG, "w", encoding="utf-8") as fh:
            fh.write("# Nora 2 on-device test log\n\n```text\n")
            fh.write(line + "\n```\n")
        return

    text = open(LOG, encoding="utf-8").read()
    if "```text" in text:
        # append before the final closing fence
        idx = text.rfind("```")
        text = text[:idx].rstrip() + "\n" + line + "\n" + text[idx:]
        open(LOG, "w", encoding="utf-8").write(text)
    else:
        with open(LOG, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")


if __name__ == "__main__":
    main()
