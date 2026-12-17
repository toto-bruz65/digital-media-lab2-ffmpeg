#!/usr/bin/env bash
# Digital Media – Lab 2 : FFmpeg
# Usage :  ./run_lab.sh source/big_buck_bunny_1080p_h264.mov
# Variables optionnelles :
#   DURATION=60   durée en secondes du segment testé (0 = vidéo entière, très long pour VMAF)
#   START=0       début du segment (s)
#   FFMPEG=ffmpeg FFPROBE=ffprobe   (chemins si tu as un build spécifique)
# La source n'est JAMAIS modifiée : on lit un segment via -ss/-t, on n'écrit rien dessus.
set -euo pipefail

SRC="${1:?Usage: $0 <video_source>}"
DURATION="${DURATION:-60}"
START="${START:-0}"
FFMPEG="${FFMPEG:-ffmpeg}"
FFPROBE="${FFPROBE:-ffprobe}"
OUT="out"            # vidéos encodées (non versionnées)
RES="results"        # métriques, logs (versionnés)
THREADS="$( (nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4) | head -1)"

mkdir -p "$OUT" "$RES/vmaf"

# Fenêtre temporelle appliquée à la source (et à la référence lors du scoring)
T=(-ss "$START")
if [ "$DURATION" != "0" ]; then T+=(-t "$DURATION"); fi

# Cherche un Python qui a matplotlib et numpy (sous Windows : "python" ou "py -3.12")
PYCMD=()
for cand in "python3" "python" "py -3.12" "py -3"; do
  read -r -a c <<< "$cand"
  if "${c[@]}" -c "import matplotlib, numpy" >/dev/null 2>&1; then PYCMD=("${c[@]}"); break; fi
done
if [ ${#PYCMD[@]} -eq 0 ]; then
  echo "ERREUR: aucun Python avec matplotlib et numpy trouvé."
  echo "Installe-les :  py -3.12 -m pip install matplotlib numpy   (puis relance)"
  exit 1
fi
echo "Python utilisé : ${PYCMD[*]}"

# Vérifie que le build ffmpeg a bien ce qu'il faut
# (on stocke la sortie avant de grep : "grep -q" + pipefail donnerait de faux négatifs)
ENCODERS="$("$FFMPEG" -hide_banner -encoders 2>/dev/null || true)"
FILTERS="$("$FFMPEG" -hide_banner -filters 2>/dev/null || true)"
for need in libx264 libsvtav1; do
  grep -q "$need" <<< "$ENCODERS" || { echo "ERREUR: $need absent de ce ffmpeg"; exit 1; }
done
grep -q libvmaf <<< "$FILTERS" || { echo "ERREUR: filtre libvmaf absent de ce ffmpeg"; exit 1; }

########################################
# 1. Inspecter la source
########################################
echo "== 1. ffprobe =="
"$FFPROBE" -hide_banner "$SRC" > "$RES/inspect.txt" 2>&1 || true
"$FFPROBE" -v error -select_streams v:0 \
  -show_entries stream=codec_name,profile,width,height,pix_fmt,r_frame_rate,avg_frame_rate,bit_rate,duration,nb_frames \
  -show_entries format=format_name,duration,size,bit_rate \
  -of json "$SRC" > "$RES/inspect.json"
cat "$RES/inspect.txt"

W="$("$FFPROBE" -v error -select_streams v:0 -show_entries stream=width  -of csv=p=0 "$SRC" | head -1)"
H="$("$FFPROBE" -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$SRC" | head -1)"
echo "Résolution source : ${W}x${H}"

########################################
# 2. Quatre échelons H.264 (2 passes, débit moyen ciblé)
########################################
# GOP fixe de 48 images (2 s à 24 fps), sans détection de scène : comme sur une vraie échelle ABR.
enc_h264() {  # nom hauteur kbps
  local name="$1" h="$2" kbps="$3"
  echo "== H.264 $name (${h}p @ ${kbps} kbit/s) =="
  local common=(-an -vf "scale=-2:${h}:flags=lanczos,format=yuv420p"
                -c:v libx264 -preset slow -profile:v high
                -b:v "${kbps}k" -maxrate "$((kbps*3/2))k" -bufsize "$((kbps*2))k"
                -g 48 -keyint_min 48 -sc_threshold 0
                -passlogfile "$OUT/$name")
  "$FFMPEG" -y -hide_banner -loglevel error -stats "${T[@]}" -i "$SRC" "${common[@]}" -pass 1 -f null /dev/null
  "$FFMPEG" -y -hide_banner -loglevel error -stats "${T[@]}" -i "$SRC" "${common[@]}" -pass 2 -movflags +faststart "$OUT/$name.mp4"
}

enc_h264 h264_1080p_6000 1080 6000
enc_h264 h264_1080p_3000 1080 3000
enc_h264 h264_720p_1500   720 1500
enc_h264 h264_480p_800    480  800

########################################
# 3. Un fichier AV1 (SVT-AV1) 1080p ~2 Mbit/s
########################################
echo "== AV1 av1_1080p_2000 (1080p @ 2000 kbit/s, SVT-AV1) =="
"$FFMPEG" -y -hide_banner -loglevel error -stats "${T[@]}" -i "$SRC" \
  -an -vf "scale=-2:1080:flags=lanczos,format=yuv420p" \
  -c:v libsvtav1 -preset 6 -b:v 2000k -g 48 \
  -movflags +faststart "$OUT/av1_1080p_2000.mp4"

########################################
# 4. Scorer chaque fichier : VMAF + PSNR contre la source
########################################
# - le fichier encodé est remis à la résolution de la source (bicubique) avant comparaison
# - ordre libvmaf : [distordu][référence]
# - PSNR calculé par libvmaf (feature psnr → psnr_y, psnr_cb, psnr_cr)
score() {  # nom
  local name="$1"
  echo "== VMAF/PSNR $name =="
  "$FFMPEG" -y -hide_banner -loglevel error -stats \
    -i "$OUT/$name.mp4" "${T[@]}" -i "$SRC" \
    -lavfi "[0:v]scale=${W}:${H}:flags=bicubic,format=yuv420p,setpts=PTS-STARTPTS[d];[1:v]format=yuv420p,setpts=PTS-STARTPTS[r];[d][r]libvmaf=log_fmt=json:log_path=$RES/vmaf/$name.json:n_threads=$THREADS:feature=name=psnr" \
    -f null -
}
for f in "$OUT"/*.mp4; do score "$(basename "${f%.mp4}")"; done

########################################
# 5. Tableau + courbe + README
########################################
"${PYCMD[@]}" analyze.py
echo "Terminé. Voir results/ et README.md"
