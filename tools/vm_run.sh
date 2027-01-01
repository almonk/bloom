#!/bin/sh
# FROM=FOLDER gives the import walk other photos to bring in.
# Inside the test VM: runs each GR_LABTEST walk named, on a fresh roll and state. Pictures land in /tmp/gr-*-shots.
cd "$(dirname "$0")"; A="$PWD/Bloom.app"
for w in "$@"; do
  for r in gr-roll gr-loupe-roll gr-keys-roll gr-shelf-roll; do rm -rf /tmp/$r; cp -Rc gr-shelf-roll /tmp/$r; done
  rm -rf /tmp/gr-*-state /tmp/gr-labtest
  [ "$w" != sheets ] || ./sheet_roll.sh gr-shelf-roll/*/*.JPG
  if [ "$w" = import ]; then # a folder of photos that aren't on the roll, and a card that is really a disk image
    f="$HOME/Pictures/Spring trip"; [ ! -e "$f" ] || { echo "import | failed: there is a $f already"; continue; }; rm -rf /tmp/gr-card*; mkdir -p "$f/Deeper" /tmp/gr-card/DCIM/100RICOH; k=0
    for p in "${FROM:-gr-shelf-roll/100RICOH}"/*; do k=$((k+1)); [ $k -gt 12 ] || { cp "$p" "$f/Trip $k.JPG"; printf "$k" >> "$f/Trip $k.JPG"; }; done
    g="$HOME/Pictures/Long trip"; [ ! -e "$g" ] || { echo "import | failed: there is a $g already"; continue; }; mkdir "$g"; k=0
    while [ $k -lt 400 ]; do k=$((k+1)); cp -c "$f/Trip $((k % 12 + 1)).JPG" "$g/$(printf 'L%04d' $k).JPG"; done
    for k in 1 2 3; do cp "$f/Trip $k.JPG" /tmp/gr-card/DCIM/100RICOH/R000000$k.JPG; done
    hdiutil create -quiet -volname "GR card" -srcfolder /tmp/gr-card /tmp/gr-card.dmg && hdiutil attach -quiet /tmp/gr-card.dmg
  fi
  # Opened like Finder does, so it comes to the front: macOS keeps clicks on the title bar of a window that isn't.
  rm -f "$w.log"; touch "$w.log"
  open -n -W --env GR_CARD=1 --env GR_LABTEST=$w --stdout "$PWD/$w.log" --stderr "$PWD/$w.log" "$A" & p=$!; n=0
  while kill -0 $p 2>/dev/null && [ $n -lt 150 ]; do sleep 1; n=$((n+1)); done
  kill $p 2>/dev/null && { pkill -f "$A/Contents/MacOS/bloom"; echo "$w | failed: timed out"; }
  [ "$w" != import ] || { hdiutil detach -quiet "/Volumes/GR card"; rm -rf "$HOME/Pictures/Spring trip" "$HOME/Pictures/Long trip" /tmp/gr-card*; }
  grep -o 'gr: .*' "$w.log" | grep -E 'failed|finished|skipped' | sed "s/^/$w | /"; echo "$w | ${n}s"
done
