#!/usr/bin/env bash
# build_set.sh: 훅별 예문 클립과 강의 클립을 병합해 재생 페이지용 세트를 만든다.
#
# 사용법
#   scripts/build_set.sh <클립 폴더> [--force] [--sets-dir <폴더>]
#
# 입력  <클립 폴더>/set.json 과 거기에 적힌 클립 파일. set.json 틀은 scripts/set.example.json
# 출력  sets/<id>/ 에 훅별 mp3, 전체 mp3, 드릴 mp3, manifest.json. sets/index.json 에도 세트를 등록한다.
#
# 병합 규격
#   훅 파일    예문 → 3초 공백 → 강의 → 1.5초 공백
#   전체 파일  훅 파일을 차례로, 훅마다 뒤에 2초 공백
#   드릴 파일  예문만 차례로, 예문마다 뒤에 5초 공백
#   음량       클립마다 loudnorm I=-16:TP=-1.5:LRA=11 (먼저 재고 나서 맞추는 2패스)
#   형식       44.1kHz mono, mp3 128k
#
# 이미 있는 세트는 --force 를 줘야 덮어쓴다. 파일을 지우지는 않는다.
set -euo pipefail

GAP_EXAMPLE=3    # 예문 뒤(강의 앞)
GAP_LECTURE=1.5  # 강의 뒤
GAP_HOOK=2       # 전체 파일에서 훅 뒤
GAP_DRILL=5      # 드릴 파일에서 예문 뒤
LOUDNORM="I=-16:TP=-1.5:LRA=11"
RATE=44100
BITRATE=128k

die() { printf '오류: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC=""
FORCE=0
SETS_DIR="$ROOT/sets"
while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1 ;;
    --sets-dir) [ $# -ge 2 ] || die "--sets-dir 뒤에 폴더를 적어 주세요."; SETS_DIR="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "알 수 없는 옵션: $1" ;;
    *) [ -z "$SRC" ] || die "클립 폴더는 하나만 받습니다."; SRC="$1" ;;
  esac
  shift
done
[ -n "$SRC" ] || { usage >&2; exit 2; }

for tool in ffmpeg ffprobe jq; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool 이 필요합니다. (brew install ffmpeg jq)"
done
ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libmp3lame || die "ffmpeg에 libmp3lame 인코더가 없습니다."

[ -d "$SRC" ] || die "클립 폴더가 없습니다: $SRC"
META="$SRC/set.json"
[ -f "$META" ] || die "set.json 이 없습니다: $META (틀: scripts/set.example.json)"
jq -e 'type == "object"' "$META" >/dev/null 2>&1 || die "set.json 이 올바른 JSON 객체가 아닙니다: $META"

# ---------- set.json 검사 ----------
PROBLEMS="$(jq -r '
  def filled: type == "string" and length > 0;
  def slug: type == "string" and test("^[a-z0-9][a-z0-9-]*$");
  def clip: if type == "object" then (.file | filled) else false end;
  [ (if (.id | slug) then empty else "id 는 영문 소문자, 숫자, 하이픈만 쓸 수 있습니다." end),
    (if (.title | filled) then empty else "title 이 비어 있습니다." end),
    (if (.hooks | type) == "array" and (.hooks | length) > 0 then empty else "hooks 에 훅이 하나 이상 있어야 합니다." end),
    ( (if (.hooks | type) == "array" then .hooks else [] end) | to_entries[]
      | "hooks[\(.key)]" as $at | .value
      | if type != "object" then "\($at) 는 객체여야 합니다."
        else
          (if (.slug | slug) then empty else "\($at).slug 는 영문 소문자, 숫자, 하이픈만 쓸 수 있습니다." end),
          (if (.title | filled) then empty else "\($at).title 이 비어 있습니다." end),
          (if (.example | clip) then empty else "\($at).example.file 이 없습니다." end),
          (if (.lecture | clip) then empty else "\($at).lecture.file 이 없습니다." end)
        end )
  ] | .[]' "$META")"
[ -z "$PROBLEMS" ] || die "set.json 을 고쳐 주세요.
$PROBLEMS"

ID="$(jq -r '.id' "$META")"
TITLE="$(jq -r '.title' "$META")"
PREFIX="$(jq -r '.file_prefix // .id' "$META")"
[[ "$PREFIX" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "file_prefix 는 영문, 숫자, 점, 밑줄, 하이픈만 쓸 수 있습니다."
N="$(jq '.hooks | length' "$META")"
OUT="$SETS_DIR/$ID"
if [ -e "$OUT/manifest.json" ] && [ "$FORCE" -ne 1 ]; then
  die "이미 있는 세트입니다: $OUT (덮어쓰려면 --force)"
fi

i=0
while [ "$i" -lt "$N" ]; do
  for kind in example lecture; do
    clip="$(jq -r ".hooks[$i].$kind.file" "$META")"
    [ -f "$SRC/$clip" ] || die "클립이 없습니다: $SRC/$clip (hooks[$i].$kind.file)"
  done
  i=$((i + 1))
done

# ---------- 오디오 처리 ----------
WORK="$(mktemp -d "${TMPDIR:-/tmp}/build_set.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/out"
mkdir -p "$STAGE"
: > "$WORK/files.jsonl"
FF=(ffmpeg -hide_banner -nostdin -loglevel error -y)

# normalize <입력 클립> <출력 wav>: 목표 음량에 맞춘 44.1kHz mono WAV를 만든다.
normalize() {
  local in="$1" out="$2" stats filter dur
  local pre="aformat=channel_layouts=mono" post="aresample=${RATE}"
  # loudnorm은 3초보다 짧은 입력을 목표 음량까지 올리지 못한다(약 5 LU 작게 나온다).
  # 짧은 클립은 뒤에 무음을 붙여 4초로 만들어 처리한 뒤 원래 길이로 되돌린다.
  dur="$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$in" 2>/dev/null || true)"
  if [[ "$dur" =~ ^[0-9]+(\.[0-9]+)?$ ]] && awk -v d="$dur" 'BEGIN { exit !(d < 3.5) }'; then
    pre+=",apad=whole_dur=4"
    post+=",atrim=end=${dur}"
  fi
  stats="$(ffmpeg -hide_banner -nostdin -i "$in" -map 0:a:0 \
    -af "${pre},loudnorm=${LOUDNORM}:print_format=json" -f null - 2>&1 \
    | awk '/^\{/{p=1} p{print} /^\}/{p=0}' || true)"
  filter="loudnorm=${LOUDNORM}"
  if jq -e '[.input_i, .input_tp, .input_lra, .input_thresh, .target_offset]
            | all(type == "string" and (test("inf|nan") | not))' >/dev/null 2>&1 <<<"$stats"; then
    filter="$(jq -r --arg ln "$LOUDNORM" '"loudnorm=\($ln):measured_I=\(.input_i):measured_TP=\(.input_tp):measured_LRA=\(.input_lra):measured_thresh=\(.input_thresh):offset=\(.target_offset):linear=true"' <<<"$stats")"
  else
    printf '  참고: %s 는 음량을 미리 재지 못해 1패스로 맞춥니다.\n' "$(basename "$in")" >&2
  fi
  "${FF[@]}" -i "$in" -map 0:a:0 -af "${pre},${filter},${post}" \
    -ac 1 -ar "$RATE" -c:a pcm_s16le "$out" || die "클립을 처리하지 못했습니다: $in"
}

# join <출력 wav> <조각 wav> <뒤 공백(초)> [<조각 wav> <뒤 공백(초)> ...]
join() {
  local out="$1" graph="" labels="" count=0
  local inputs=()
  shift
  while [ $# -ge 2 ]; do
    inputs+=(-i "$1")
    graph+="[${count}:a]apad=pad_dur=${2}[p${count}];"
    labels+="[p${count}]"
    count=$((count + 1))
    shift 2
  done
  "${FF[@]}" "${inputs[@]}" -filter_complex "${graph}${labels}concat=n=${count}:v=0:a=1[out]" \
    -map "[out]" -ar "$RATE" -ac 1 -c:a pcm_s16le "$out"
}

# encode <입력 wav> <출력 mp3> <제목>
encode() {
  "${FF[@]}" -i "$1" -map_metadata -1 -metadata title="$3" -metadata album="$TITLE" \
    -c:a libmp3lame -b:a "$BITRATE" -ar "$RATE" -ac 1 "$2"
}

# record <종류> <mp3>: 파일 이름, 길이, 크기를 적어 둔다(manifest.json 용).
record() {
  jq -cn --arg kind "$1" --arg file "$(basename "$2")" \
    --arg dur "$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$2")" \
    --arg bytes "$(wc -c < "$2" | tr -d ' ')" \
    '{kind: $kind, file: $file, duration: ($dur | tonumber | . * 10 | round / 10), bytes: ($bytes | tonumber)}' \
    >> "$WORK/files.jsonl"
}

full_parts=()
drill_parts=()
i=0
while [ "$i" -lt "$N" ]; do
  n=$((i + 1))
  slug="$(jq -r ".hooks[$i].slug" "$META")"
  title="$(jq -r ".hooks[$i].title" "$META")"
  printf '훅 %d/%d  %s\n' "$n" "$N" "$title"
  normalize "$SRC/$(jq -r ".hooks[$i].example.file" "$META")" "$WORK/ex_$n.wav"
  normalize "$SRC/$(jq -r ".hooks[$i].lecture.file" "$META")" "$WORK/lec_$n.wav"
  join "$WORK/hook_$n.wav" "$WORK/ex_$n.wav" "$GAP_EXAMPLE" "$WORK/lec_$n.wav" "$GAP_LECTURE"
  encode "$WORK/hook_$n.wav" "$STAGE/Hook-${n}_${slug}.mp3" "Hook $n: $title"
  record hook "$STAGE/Hook-${n}_${slug}.mp3"
  full_parts+=("$WORK/hook_$n.wav" "$GAP_HOOK")
  drill_parts+=("$WORK/ex_$n.wav" "$GAP_DRILL")
  i=$n
done

FULL="${PREFIX}_1-${N}_full.mp3"
DRILL="${PREFIX}_drill_examples-only.mp3"
printf '전체 파일과 드릴 파일\n'
join "$WORK/full.wav" "${full_parts[@]}"
encode "$WORK/full.wav" "$STAGE/$FULL" "$TITLE: hooks 1-$N"
record full "$STAGE/$FULL"
join "$WORK/drill.wav" "${drill_parts[@]}"
encode "$WORK/drill.wav" "$STAGE/$DRILL" "$TITLE: examples only"
record drill "$STAGE/$DRILL"

# ---------- manifest.json ----------
jq -n --slurpfile meta "$META" --slurpfile files "$WORK/files.jsonl" \
  --argjson gap_hook "$GAP_HOOK" --argjson gap_drill "$GAP_DRILL" '
  $meta[0] as $m
  | ($files | map(select(.kind == "hook"))) as $hooks
  | ($files | map(select(.kind == "full")) | .[0]) as $full
  | ($files | map(select(.kind == "drill")) | .[0]) as $drill
  | ($m.hooks | length) as $n
  | {
      id: $m.id,
      title: $m.title,
      subtitle: ($m.subtitle // ""),
      lang: ($m.lang // "en-GB"),
      tracks: [ range(0; $n) as $i | $m.hooks[$i] as $h | $hooks[$i] as $f | {
        id: "hook-\($i + 1)",
        label: "Hook \($i + 1)",
        title: $h.title,
        file: $f.file,
        duration: $f.duration,
        bytes: $f.bytes,
        words: ($h.words // []),
        mnemonic: ($h.mnemonic // ""),
        meaning_ko: ($h.meaning_ko // ""),
        script: { example: ($h.example.script // ""), lecture: ($h.lecture.script // "") }
      } ],
      extras: [
        { id: "full", label: "전체",
          title: (if $n > 1 then "Hooks 1–\($n), full" else "Hook 1, full" end),
          file: $full.file, duration: $full.duration, bytes: $full.bytes,
          note_ko: "훅 \($n)개를 이어 붙인 파일, 훅마다 뒤에 \($gap_hook)초 공백" },
        { id: "drill", label: "드릴",
          title: "Examples only",
          file: $drill.file, duration: $drill.duration, bytes: $drill.bytes,
          note_ko: "예문만, 예문마다 \($gap_drill)초 공백" }
      ]
    }' > "$STAGE/manifest.json"

# ---------- 설치 ----------
mkdir -p "$OUT"
cp "$STAGE"/*.mp3 "$STAGE/manifest.json" "$OUT/"

INDEX="$SETS_DIR/index.json"
[ -f "$INDEX" ] || printf '{ "sets": [] }\n' > "$INDEX"
jq --slurpfile meta "$META" '
  $meta[0] as $m
  | { id: $m.id, title: $m.title, subtitle: ($m.subtitle // "") } as $entry
  | .sets = ((.sets // [])
      | if any(.[]; .id == $entry.id) then map(if .id == $entry.id then $entry else . end)
        else . + [$entry] end)' "$INDEX" > "$WORK/index.json"
cp "$WORK/index.json" "$INDEX"

printf '\n완료: %s\n' "$OUT"
jq -r '(.tracks[], .extras[]) | "  \(.duration)s\t\(.file)"' "$OUT/manifest.json"

# 덮어쓴 경우, 새 manifest가 쓰지 않는 예전 mp3가 남아 있으면 알려 준다(지우지는 않는다).
for old in "$OUT"/*.mp3; do
  jq -e --arg f "$(basename "$old")" '[.tracks[].file, .extras[].file] | index($f) != null' "$OUT/manifest.json" >/dev/null \
    || printf '참고: manifest가 쓰지 않는 파일이 남아 있습니다: %s\n' "$old"
done

printf '확인: python3 scripts/serve.py 실행 후 http://localhost:8000/?set=%s\n' "$ID"
