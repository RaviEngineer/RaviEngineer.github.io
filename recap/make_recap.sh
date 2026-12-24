#!/usr/bin/env bash
# Build a 9:16 "2026 recap" Reel from a folder of photos.
#
#   recap/make_recap.sh [photo_folder] [output.mp4]
#
# Defaults: photos from footage/, video to recap/2026-recap.mp4.
# Photos are used in name order (name them 01.jpg, 02.jpg ... to set the order).
# Optional: put recap/captions.txt next to this script, one line of on-screen
# text per photo (a blank line means no text on that photo).
#
# Style: "2026" intro card, a slow zoom on every photo, quick white-flash cuts,
# bold text at the bottom, and a "Thank you 2026" end card. Audio is silent so
# you can add trending music in Edits or Instagram when you post.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="${1:-$HERE/../footage}"
OUT="${2:-$HERE/2026-recap.mp4}"
CAPTIONS="$HERE/captions.txt"

W=1080 H=1920 FPS=30
PHOTO_SEC=1.6     # how long each photo stays on screen
CARD_SEC=2.0      # intro and end cards
FLASH=0.25        # length of the white-flash transition
FONT=/usr/share/fonts/opentype/inter/Inter-ExtraBold.otf
FONT_LIGHT=/usr/share/fonts/opentype/inter/Inter-Medium.otf

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Collect photos, fix phone rotation, and convert HEIC/PNG/WebP to JPEG.
mapfile -t PHOTOS < <(find "$SRC" -maxdepth 1 -type f \
  \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' -o -iname '*.heic' \) | sort -V)
[ "${#PHOTOS[@]}" -gt 0 ] || { echo "No photos found in $SRC" >&2; exit 1; }
echo "Using ${#PHOTOS[@]} photos from $SRC"

i=0
for p in "${PHOTOS[@]}"; do
  i=$((i + 1))
  convert "$p" -auto-orient -resize "${W}x${H}^" -gravity center -extent "${W}x${H}" \
    -quality 92 "$WORK/p$(printf %03d $i).jpg"
done

caption_for() {  # caption_for N -> file with that photo's text (may be empty)
  local f="$WORK/cap$1.txt"
  if [ -f "$CAPTIONS" ]; then sed -n "${1}p" "$CAPTIONS" | tr -d '\r' > "$f"; else : > "$f"; fi
  echo "$f"
}

ENC=(-c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p -r $FPS)

# 2. Title cards.
card() {  # card out.mp4 big_text small_text [big_font_size]
  printf '%s' "$2" > "$WORK/big.txt"; printf '%s' "$3" > "$WORK/small.txt"
  ffmpeg -loglevel error -y -f lavfi -i "color=c=0x0b0b0f:s=${W}x${H}:r=$FPS:d=$CARD_SEC" -vf "\
drawtext=fontfile=$FONT:textfile=$WORK/big.txt:fontsize=${4:-300}:fontcolor=white:x=(w-tw)/2:y=(h-th)/2-80:\
alpha='min(1,t/0.4)',\
drawtext=fontfile=$FONT_LIGHT:textfile=$WORK/small.txt:fontsize=64:fontcolor=0xffb347:x=(w-tw)/2:y=h/2+140:\
alpha='min(1,max(0,(t-0.3)/0.4))'" "${ENC[@]}" "$1"
}
card "$WORK/s000.mp4" "2026" "my year in moments"

# 3. One clip per photo: slow zoom (alternating in and out) plus its caption.
N=${#PHOTOS[@]}
FRAMES=$(python3 -c "print(round($PHOTO_SEC*$FPS))")
for i in $(seq 1 "$N"); do
  cap="$(caption_for "$i")"
  if [ $((i % 2)) -eq 1 ]; then Z="1+0.12*on/$FRAMES"; else Z="1.12-0.12*on/$FRAMES"; fi
  TEXT=""
  if [ -s "$cap" ]; then
    TEXT=",drawtext=fontfile=$FONT:textfile=$cap:fontsize=86:fontcolor=white:borderw=6:bordercolor=black@0.55:\
x=(w-tw)/2:y=h-th-300:alpha='min(1,t/0.25)'"
  fi
  ffmpeg -loglevel error -y -loop 1 -framerate $FPS -i "$WORK/p$(printf %03d $i).jpg" -vf "\
scale=$((W * 2)):$((H * 2)),zoompan=z='$Z':x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':d=$FRAMES:s=${W}x${H}:fps=$FPS,\
eq=contrast=1.06:saturation=1.12$TEXT" -frames:v "$FRAMES" "${ENC[@]}" "$WORK/s$(printf %03d $i).mp4"
  echo "  photo $i/$N done"
done

card "$WORK/s$(printf %03d $((N + 1))).mp4" "THANK YOU" "ready for 2027" 170
# Make the end card say 2026 in big orange under THANK YOU.
printf '2026' > "$WORK/yr.txt"
ffmpeg -loglevel error -y -i "$WORK/s$(printf %03d $((N + 1))).mp4" -vf "\
drawtext=fontfile=$FONT:textfile=$WORK/yr.txt:fontsize=200:fontcolor=0xffb347:x=(w-tw)/2:y=h/2-380:alpha='min(1,t/0.4)'" \
  "${ENC[@]}" "$WORK/end.mp4"
mv "$WORK/end.mp4" "$WORK/s$(printf %03d $((N + 1))).mp4"

# 4. Join everything with white-flash transitions and add a silent audio track.
mapfile -t SEGS < <(ls "$WORK"/s*.mp4 | sort)
INPUTS=() ; FILTER="" ; prev="0:v" ; offset=0
durs=("$CARD_SEC") ; for _ in $(seq 1 "$N"); do durs+=("$PHOTO_SEC"); done ; durs+=("$CARD_SEC")
for k in "${!SEGS[@]}"; do INPUTS+=(-i "${SEGS[$k]}"); done
for k in $(seq 1 $(( ${#SEGS[@]} - 1 ))); do
  offset=$(python3 -c "print(round($offset + ${durs[$((k - 1))]} - $FLASH, 3))")
  FILTER+="[$prev][$k:v]xfade=transition=fadewhite:duration=$FLASH:offset=$offset[v$k];"
  prev="v$k"
done
TOTAL=$(python3 -c "print(round($offset + ${durs[-1]}, 3))")
ffmpeg -loglevel error -y "${INPUTS[@]}" -f lavfi -i "anullsrc=r=44100:cl=stereo" \
  -filter_complex "${FILTER%;}" -map "[$prev]" -map "${#SEGS[@]}:a" -t "$TOTAL" \
  "${ENC[@]}" -c:a aac -b:a 128k -movflags +faststart "$OUT"
echo "Done: $OUT (${TOTAL}s)"
