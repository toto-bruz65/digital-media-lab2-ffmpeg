#!/usr/bin/env python3
"""Lit les logs VMAF/PSNR + les fichiers encodés, produit :
   results/results.csv, results/results.md, results/rd_curve_vmaf.png,
   results/rd_curve_psnr.png et README.md
"""
import csv
import json
import os
import subprocess
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

FFPROBE = os.environ.get("FFPROBE", "ffprobe")
SOURCE_NAME = os.environ.get("SOURCE_NAME", "Big Buck Bunny (Blender Foundation, CC-BY 3.0)")
OUT, RES = Path("out"), Path("results")

# nom -> (codec, hauteur, débit cible kbit/s)
LADDER = {
    "h264_1080p_6000": ("H.264", 1080, 6000),
    "h264_1080p_3000": ("H.264", 1080, 3000),
    "h264_720p_1500": ("H.264", 720, 1500),
    "h264_480p_800": ("H.264", 480, 800),
    "av1_1080p_2000": ("AV1 (SVT-AV1)", 1080, 2000),
}


def probe(path):
    r = subprocess.run(
        [FFPROBE, "-v", "error", "-select_streams", "v:0",
         "-show_entries", "stream=width,height,nb_frames,codec_name",
         "-show_entries", "format=size,duration", "-of", "json", str(path)],
        capture_output=True, text=True, check=True)
    d = json.loads(r.stdout)
    size, dur = int(d["format"]["size"]), float(d["format"]["duration"])
    s = d["streams"][0]
    return {"w": s["width"], "h": s["height"], "kbps": size * 8 / dur / 1000, "size_mb": size / 1e6}


rows = []
for name, (codec, h, target) in LADDER.items():
    mp4, log = OUT / f"{name}.mp4", RES / "vmaf" / f"{name}.json"
    if not (mp4.exists() and log.exists()):
        print(f"[!] {name} manquant, ignoré")
        continue
    p = probe(mp4)
    pm = json.load(open(log, encoding="utf-8"))["pooled_metrics"]
    rows.append({
        "name": name, "codec": codec, "resolution": f'{p["w"]}x{p["h"]}',
        "target_kbps": target, "actual_kbps": round(p["kbps"]),
        "size_mb": round(p["size_mb"], 2),
        "vmaf_mean": round(pm["vmaf"]["mean"], 2),
        "vmaf_min": round(pm["vmaf"]["min"], 2),
        "psnr_y": round(pm["psnr_y"]["mean"], 2),
    })

if not rows:
    raise SystemExit("Aucun résultat trouvé : lance d'abord run_lab.sh")

# ---- Avertissement si le débit réel s'écarte trop de la cible
for r in rows:
    ecart = r["actual_kbps"] / r["target_kbps"] - 1
    if abs(ecart) > 0.15:
        print(f'[!] {r["name"]} : débit réel {r["actual_kbps"]} kbit/s, {ecart:+.0%} par rapport à la cible '
              f'{r["target_kbps"]}. Si l\'écart est important, relance l\'encodage (segment plus long, ou ajuste -b:v) '
              "et mentionne-le dans le README.")

# ---- CSV + tableau Markdown
with open(RES / "results.csv", "w", newline="", encoding="utf-8") as f:
    w = csv.DictWriter(f, fieldnames=rows[0].keys())
    w.writeheader()
    w.writerows(rows)

table = ["| Fichier | Codec | Résolution | Débit cible (kbit/s) | Débit réel (kbit/s) | Taille (Mo) | VMAF moyen | VMAF min | PSNR-Y (dB) |",
         "|---|---|---|---|---|---|---|---|---|"]
for r in rows:
    table.append(f'| {r["name"]} | {r["codec"]} | {r["resolution"]} | {r["target_kbps"]} | {r["actual_kbps"]} | '
                 f'{r["size_mb"]} | {r["vmaf_mean"]} | {r["vmaf_min"]} | {r["psnr_y"]} |')
table_md = "\n".join(table)
(RES / "results.md").write_text(table_md + "\n", encoding="utf-8")

# ---- Courbes débit / qualité
h264 = sorted([r for r in rows if r["codec"] == "H.264"], key=lambda r: r["actual_kbps"])
av1 = [r for r in rows if r["codec"].startswith("AV1")]


def plot(key, ylabel, fname):
    fig, ax = plt.subplots(figsize=(7, 4.5))
    ax.plot([r["actual_kbps"] / 1000 for r in h264], [r[key] for r in h264],
            "o-", color="tab:blue", label="H.264 (x264, 2 passes)")
    for r in h264:
        ax.annotate(f'{r["resolution"].split("x")[1]}p', (r["actual_kbps"] / 1000, r[key]),
                    textcoords="offset points", xytext=(6, -12), fontsize=8)
    for r in av1:
        ax.plot(r["actual_kbps"] / 1000, r[key], "*", ms=15, color="tab:red", label="AV1 (SVT-AV1) 1080p")
    ax.set_xlabel("Débit réel (Mbit/s)")
    ax.set_ylabel(ylabel)
    ax.set_title(f"Débit vs qualité – {SOURCE_NAME.split('(')[0].strip()}")
    ax.grid(alpha=0.3)
    ax.legend()
    fig.tight_layout()
    fig.savefig(RES / fname, dpi=150)
    plt.close(fig)


plot("vmaf_mean", "VMAF moyen", "rd_curve_vmaf.png")
plot("psnr_y", "PSNR-Y moyen (dB)", "rd_curve_psnr.png")

# ---- Analyse chiffrée H.264 vs AV1 (interpolation en log-débit sur la courbe H.264)
analysis = ""
if av1 and len(h264) >= 2:
    a = av1[0]
    x = np.log([r["actual_kbps"] for r in h264])
    v = np.array([r["vmaf_mean"] for r in h264])
    lo, hi = h264[0]["actual_kbps"], h264[-1]["actual_kbps"]
    parts = []
    if lo <= a["actual_kbps"] <= hi:
        v_h264 = float(np.interp(np.log(a["actual_kbps"]), x, v))
        parts.append(f'À débit équivalent (~{a["actual_kbps"]} kbit/s), la courbe H.264 donne un VMAF d\'environ '
                     f'{v_h264:.1f} contre **{a["vmaf_mean"]}** pour l\'AV1 (écart {a["vmaf_mean"] - v_h264:+.1f}).')
    order = np.argsort(v)
    if v[order][0] <= a["vmaf_mean"] <= v[order][-1]:
        kb_h264 = float(np.exp(np.interp(a["vmaf_mean"], v[order], x[order])))
        parts.append(f'Pour atteindre le même VMAF que l\'AV1, le H.264 aurait besoin d\'environ {kb_h264:.0f} kbit/s, '
                     f'soit {100 * (1 - a["actual_kbps"] / kb_h264):.0f} % de débit en moins pour l\'AV1 '
                     f'(le H.264 demande {100 * (kb_h264 / a["actual_kbps"] - 1):.0f} % de plus).')
    else:
        parts.append("Le VMAF de l'AV1 sort de la plage couverte par les échelons H.264 : pas d'interpolation fiable.")
    analysis = " ".join(parts)

# ---- README
inspect_txt = (RES / "inspect.txt").read_text(encoding="utf-8", errors="replace").strip() if (RES / "inspect.txt").exists() else "(voir results/inspect.json)"
readme = f"""# Digital Media – Lab 2 : FFmpeg

Source : **{SOURCE_NAME}**, utilisée sans modification (les encodages lisent un segment via `-ss/-t`).

## Reproduire

```bash
./run_lab.sh source/<fichier_source>      # DURATION=60 par défaut ; DURATION=0 pour tout
```

Nécessite un build ffmpeg avec `libx264`, `libsvtav1` et `libvmaf` (`ffmpeg -filters | grep libvmaf`), Python 3 + matplotlib + numpy.

## 1. Inspection de la source (ffprobe)

```
{inspect_txt}
```

## 2–3. Encodages

| Fichier | Codec | Hauteur | Débit cible |
|---|---|---|---|
| h264_1080p_6000 | libx264, preset slow, 2 passes | 1080p | 6 Mbit/s |
| h264_1080p_3000 | libx264, preset slow, 2 passes | 1080p | 3 Mbit/s |
| h264_720p_1500 | libx264, preset slow, 2 passes | 720p | 1,5 Mbit/s |
| h264_480p_800 | libx264, preset slow, 2 passes | 480p | 0,8 Mbit/s |
| av1_1080p_2000 | libsvtav1, preset 6 | 1080p | 2 Mbit/s |

GOP fixe de 48 images, sans détection de scène, audio supprimé (`-an`), `yuv420p`.

## 4. Scores (contre la source)

Chaque fichier est remis à la résolution de la source (bicubique) puis comparé avec `libvmaf` (modèle par défaut) ; PSNR calculé sur la luma (PSNR-Y) via la même passe.

{table_md}

## 5. Courbe débit / VMAF

![Débit vs VMAF](results/rd_curve_vmaf.png)

![Débit vs PSNR](results/rd_curve_psnr.png)

## Analyse

{analysis}

La qualité augmente avec le débit mais avec des rendements décroissants : le passage de 3 à 6 Mbit/s en 1080p apporte bien moins que celui de 0,8 à 1,5 Mbit/s. Les échelons 720p et 480p sont pénalisés par le ré-agrandissement avant la mesure, ce qui est voulu : on mesure ce que verrait un spectateur sur un écran 1080p.

## Limites

- Un seul contenu et un segment de {os.environ.get("DURATION", "60")} s : les résultats dépendent de la complexité de la scène.
- VMAF est un modèle perceptuel entraîné pour du 1080p ; il reste une estimation, pas un test subjectif.
- Encodage AV1 avec un seul preset (6) : un preset plus lent améliorerait encore le rapport débit/qualité.
"""
Path("README.md").write_text(readme, encoding="utf-8")
print(table_md)
print("\n" + analysis)
