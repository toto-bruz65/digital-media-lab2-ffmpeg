# Digital Media – Lab 2 : FFmpeg

Source : **Big Buck Bunny (Blender Foundation, CC-BY 3.0)**, utilisée sans modification (les encodages lisent un segment via `-ss/-t`).

## Reproduire

```bash
./run_lab.sh source/<fichier_source>      # DURATION=60 par défaut ; DURATION=0 pour tout
```

Nécessite un build ffmpeg avec `libx264`, `libsvtav1` et `libvmaf` (`ffmpeg -filters | grep libvmaf`), Python 3 + matplotlib + numpy.

## 1. Inspection de la source (ffprobe)

```
Input #0, mov,mp4,m4a,3gp,3g2,mj2, from 'source/big_buck_bunny_1080p_h264.mov':
  Metadata:
    major_brand     : qt  
    minor_version   : 537199360
    compatible_brands: qt  
    creation_time   : 2008-05-27T18:40:35.000000Z
    com.apple.quicktime.player.movie.audio.gain: 1.000000
    com.apple.quicktime.player.movie.audio.treble: 0.000000
    com.apple.quicktime.player.movie.audio.bass: 0.000000
    com.apple.quicktime.player.movie.audio.balance: 0.000000
    com.apple.quicktime.player.movie.audio.pitchshift: 0.000000
    com.apple.quicktime.player.movie.audio.mute: 
    com.apple.quicktime.player.movie.visual.brightness: 0.000000
    com.apple.quicktime.player.movie.visual.color: 1.000000
    com.apple.quicktime.player.movie.visual.tint: 0.000000
    com.apple.quicktime.player.movie.visual.contrast: 1.000000
    com.apple.quicktime.player.version: 7.4.1 (14)
    com.apple.quicktime.version: 7.4.1 (14) 0x7418000 (Mac OS X, 10.5.2, 9C31)
    timecode        : 00:00:00:00
  Duration: 00:09:56.46, start: 0.000000, bitrate: 9725 kb/s
  Stream #0:0[0x1](eng): Video: h264 (Main) (avc1 / 0x31637661), yuv420p(tv, bt709, progressive), 1920x1080, 9282 kb/s, 24 fps, 24 tbr, 2400 tbn (default)
    Metadata:
      creation_time   : 2008-05-27T18:40:35.000000Z
      handler_name    : Apple Video Media Handler
      vendor_id       : appl
      encoder         : H.264
    Side data:
      Display Matrix: rotation of -0.00 degrees
  Stream #0:1[0x2](eng): Data: none (tmcd / 0x64636D74) (default)
    Metadata:
      creation_time   : 2008-05-27T18:40:35.000000Z
      handler_name    : Time Code Media Handler
      timecode        : 00:00:00:00
  Stream #0:2[0x3](eng): Audio: aac (LC) (mp4a / 0x6134706D), 48000 Hz, 5.1, fltp, 437 kb/s (default)
    Metadata:
      creation_time   : 2008-05-27T18:40:35.000000Z
      handler_name    : Apple Sound Media Handler
      vendor_id       : [0][0][0][0]
Unsupported codec with id 0 for input stream 1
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

| Fichier | Codec | Résolution | Débit cible (kbit/s) | Débit réel (kbit/s) | Taille (Mo) | VMAF moyen | VMAF min | PSNR-Y (dB) |
|---|---|---|---|---|---|---|---|---|
| h264_1080p_6000 | H.264 | 1920x1080 | 6000 | 6000 | 45.0 | 96.57 | 83.82 | 45.84 |
| h264_1080p_3000 | H.264 | 1920x1080 | 3000 | 2993 | 22.45 | 93.18 | 82.59 | 42.3 |
| h264_720p_1500 | H.264 | 1280x720 | 1500 | 1496 | 11.22 | 86.71 | 72.35 | 38.58 |
| h264_480p_800 | H.264 | 854x480 | 800 | 801 | 6.01 | 75.25 | 56.04 | 35.44 |
| av1_1080p_2000 | AV1 (SVT-AV1) | 1920x1080 | 2000 | 1861 | 13.96 | 93.37 | 63.51 | 42.71 |

## 5. Courbe débit / VMAF

![Débit vs VMAF](results/rd_curve_vmaf.png)

![Débit vs PSNR](results/rd_curve_psnr.png)

## Analyse

À débit équivalent (~1861 kbit/s), la courbe H.264 donne un VMAF d'environ 88.7 contre **93.37** pour l'AV1 (écart +4.6). Pour atteindre le même VMAF que l'AV1, le H.264 aurait besoin d'environ 3112 kbit/s, soit 40 % de débit en plus que l'AV1.

La qualité augmente avec le débit mais avec des rendements décroissants : le passage de 3 à 6 Mbit/s en 1080p apporte bien moins que celui de 0,8 à 1,5 Mbit/s. Les échelons 720p et 480p sont pénalisés par le ré-agrandissement avant la mesure, ce qui est voulu : on mesure ce que verrait un spectateur sur un écran 1080p.

## Limites

- Un seul contenu et un segment de 60 s : les résultats dépendent de la complexité de la scène.
- VMAF est un modèle perceptuel entraîné pour du 1080p ; il reste une estimation, pas un test subjectif.
- Encodage AV1 avec un seul preset (6) : un preset plus lent améliorerait encore le rapport débit/qualité.

## Remarque sur l'encodage AV1

Avec `-b:v 2000k`, SVT-AV1 (mode VBR) a produit un fichier à ~1,48 Mbit/s sur ce segment. L'AV1 a donc été réencodé avec `-b:v 2700k` pour atteindre environ 1,86 Mbit/s réels (commande : `libsvtav1 -preset 6 -b:v 2700k -g 48`).
