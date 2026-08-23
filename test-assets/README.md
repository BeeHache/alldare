# Alldare Platform Test Media Assets

This directory contains standardized test media assets across various **audio**, **video**, and **image** formats for verifying upload ingestion, S3 storage, audio extraction, transcoding, and UI renderers across `alldare-media`, `alldare-podcasts`, and `alldare-phase0-ui`.

---

## 1. Audio Formats (`test-assets/audio/`)

| File Name | Format | Codec | Sample Rate / Bitrate | Usage / Purpose |
| :--- | :--- | :--- | :--- | :--- |
| `sample.mp3` | `.mp3` | MPEG Audio Layer III | 44.1 kHz, 128 kbps | Standard MP3 audio test asset |
| `sample-5s.mp3` | `.mp3` | MPEG Audio Layer III | 44.1 kHz, 192 kbps | 5-second podcast episode sample |
| `sample.wav` | `.wav` | Uncompressed PCM | 44.1 kHz, 16-bit | High-fidelity uncompressed audio test |
| `sample.m4a` | `.m4a` | AAC (Advanced Audio) | 44.1 kHz, AAC-LC | Apple native M4A audio stream |
| `sample.ogg` | `.ogg` | Ogg Vorbis | 44.1 kHz Vorbis | Open-source audio container test |
| `sample.flac` | `.flac` | FLAC | Lossless 44.1 kHz | Free Lossless Audio Codec test |

---

## 2. Video Formats (`test-assets/video/`)

| File Name | Format | Video Codec | Audio Codec | Resolution | Purpose |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `sample-720p.mp4` | `.mp4` | H.264 / AVC | AAC-LC | 1280x720 (HD) | Standard podcast video & audio extraction test |
| `sample-1080p.mp4` | `.mp4` | H.264 / AVC | AAC-LC | 1920x1080 (FHD) | High definition vodcast video upload test |
| `sample.webm` | `.webm` | VP8 | Vorbis | 1280x720 (HD) | Web-optimized open video format |
| `sample.mkv` | `.mkv` | H.264 | Vorbis | 1280x720 (HD) | Matroska container format |
| `sample.mov` | `.mov` | H.264 | N/A | 1280x720 (HD) | Apple QuickTime MOV video test |
| `sample.avi` | `.avi` | Motion JPEG | N/A | 640x480 (SD) | Legacy AVI container video test |

---

## 3. Image Formats (`test-assets/image/`)

| File Name | Format | Dimensions | Specs / Requirements | Usage |
| :--- | :--- | :--- | :--- | :--- |
| `podcast-cover-1400x1400.jpg` | `.jpg` | 1400 x 1400 | Apple Podcasts Min Spec (1:1 RGB) | Primary show artwork minimum test |
| `podcast-cover-3000x3000.png` | `.png` | 3000 x 3000 | Apple Podcasts Max Spec (1:1 RGB) | Primary show artwork maximum test |
| `sample.jpg` | `.jpg` | 800 x 600 | Standard JPEG | Avatar and general image upload |
| `sample.png` | `.png` | 800 x 600 | PNG with Alpha Channel | Transparent logo and graphics test |
| `sample.webp` | `.webp` | 800 x 600 | Google WebP | Web-optimized compressed image |
| `sample.svg` | `.svg` | 800 x 600 | Scalable Vector Graphics | UI icon and vector illustration test |
| `sample.gif` | `.gif` | 400 x 400 | GIF Format | Image thumbnail test |
| `sample.bmp` | `.bmp` | 600 x 400 | Uncompressed Bitmap | Windows Bitmap legacy image test |
| `sample.tiff` | `.tiff` | 600 x 400 | Tagged Image File | Lossless TIFF image upload test |

---

## Regenerating Test Assets

To regenerate or customize test media assets at any time, run:
```bash
python3 scripts/generate-test-media.py
```
