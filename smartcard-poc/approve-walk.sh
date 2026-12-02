#!/bin/bash
# Spoken positions; at each one the Mac asks the watch to approve 3 times
# (RSSI gate on the Mac + watch gates). Prints APPROVED / NOT per attempt.
cd "$(dirname "$0")"
A=Agent/build/WatchUnlockAgent.app/Contents/MacOS/WatchUnlockAgent
for p in "keyboard|Hands on the keyboard." "lap|Hands in your lap." "1m-back|Stand one meter away, back to the Mac." "3m|Go to three or four meters." "next-room|Go to the next room." "back|Come back to the keyboard."; do
  name="${p%%|*}"; say "${p#*|}"; sleep 6
  for i in 1 2 3; do printf "%-10s %s\n" "$name" "$(timeout 40 $A --approve-test 2>&1 | tail -1)"; sleep 1; done
  afplay /System/Library/Sounds/Tink.aiff
done
say "Done."
