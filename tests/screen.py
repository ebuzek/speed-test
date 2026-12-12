"""Turn a recorded dashboard session (from script(1)) into plain text.

usage: python3 screen.py RECORDING COLS ROWS
prints: line 1  "frames=N oversize=K"   (K = frames with a line wider than COLS
                                         or more lines than ROWS)
        then the text of every frame, then whatever was printed after exit.
"""
import re
import sys

data = open(sys.argv[1], "rb").read().decode("utf-8", "replace")
cols, rows = int(sys.argv[2]), int(sys.argv[3])
dashboard, _, after = data.partition("\x1b[?1049l")  # leaving the full-screen view
ansi = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
frames = [ansi.sub("", f).replace("\r", "") for f in dashboard.split("\x1b[H")[1:]]
oversize = sum(1 for f in frames
               if len(f.split("\n")) > rows or any(len(l) > cols for l in f.split("\n")))
print("frames=%d oversize=%d" % (len(frames), oversize))
for f in frames:
    print(f)
print("=== after exit ===")
print(ansi.sub("", after).replace("\r", ""))
