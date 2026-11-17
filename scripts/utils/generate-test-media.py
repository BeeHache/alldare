#!/usr/bin/env python3
import os
import subprocess
import sys
from PIL import Image, ImageDraw, ImageFont

BASE_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "test-assets"))

AUDIO_DIR = os.path.join(BASE_DIR, "audio")
VIDEO_DIR = os.path.join(BASE_DIR, "video")
IMAGE_DIR = os.path.join(BASE_DIR, "image")

for d in [AUDIO_DIR, VIDEO_DIR, IMAGE_DIR]:
    os.makedirs(d, exist_ok=True)

print(f"Creating test media assets in: {BASE_DIR}")

# ---------------------------------------------------------
# 1. IMAGE FORMATS
# ---------------------------------------------------------
print("\n--- Generating Image Formats ---")

def create_image(filename, width, height, format_name, bg_color, title, subtitle="", alpha=False):
    filepath = os.path.join(IMAGE_DIR, filename)
    mode = "RGBA" if alpha else "RGB"
    img = Image.new(mode, (width, height), color=bg_color)
    draw = ImageDraw.Draw(img)
    
    # Outer border
    border_margin = int(min(width, height) * 0.05)
    draw.rectangle(
        [border_margin, border_margin, width - border_margin, height - border_margin],
        outline=(255, 255, 255, 255 if alpha else 255),
        width=int(min(width, height) * 0.015)
    )
    
    # Draw simple banner box
    box_top = int(height * 0.35)
    box_bottom = int(height * 0.65)
    draw.rectangle([border_margin * 2, box_top, width - border_margin * 2, box_bottom], fill=(0, 0, 0, 160 if alpha else 250))
    
    # Add text using default font or basic positioning
    draw.text((border_margin * 3, box_top + 30), f"ALLDARE PLATFORM TEST", fill=(236, 72, 153))
    draw.text((border_margin * 3, box_top + 70), title, fill=(255, 255, 255))
    if subtitle:
        draw.text((border_margin * 3, box_top + 110), subtitle, fill=(168, 85, 247))
        
    img.save(filepath, format=format_name)
    print(f"  ✓ {filename} ({width}x{height}, {format_name})")

create_image("sample.jpg", 800, 600, "JPEG", (30, 41, 59), "JPEG Format Image")
create_image("sample.png", 800, 600, "PNG", (15, 23, 42, 200), "PNG Format Image with Alpha", alpha=True)
create_image("sample.webp", 800, 600, "WEBP", (88, 28, 135), "WebP Format Image")
create_image("sample.gif", 400, 400, "GIF", (190, 18, 60), "GIF Format Image")
create_image("sample.bmp", 600, 400, "BMP", (3, 105, 161), "BMP Format Image")
create_image("sample.tiff", 600, 400, "TIFF", (6, 95, 70), "TIFF Format Image")

# Apple Podcasts Compliant Covers
create_image("podcast-cover-1400x1400.jpg", 1400, 1400, "JPEG", (124, 58, 237), "Podcast Cover Art", "Apple Podcasts Compliant (1400x1400)")
create_image("podcast-cover-3000x3000.png", 3000, 3000, "PNG", (219, 39, 119), "Podcast Cover Art", "Apple Podcasts Max Specs (3000x3000)")

# Vector SVG
svg_path = os.path.join(IMAGE_DIR, "sample.svg")
with open(svg_path, "w") as f:
    f.write('''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 600" width="800" height="600">
  <rect width="800" height="600" fill="#0f172a"/>
  <circle cx="400" cy="300" r="200" fill="url(#grad)" stroke="#a855f7" stroke-width="8"/>
  <defs>
    <linearGradient id="grad" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#9333ea" />
      <stop offset="100%" stop-color="#ec4899" />
    </linearGradient>
  </defs>
  <text x="400" y="290" font-family="sans-serif" font-size="32" font-weight="bold" fill="#ffffff" text-anchor="middle">Alldare Vector Test</text>
  <text x="400" y="330" font-family="sans-serif" font-size="20" fill="#f472b6" text-anchor="middle">SVG Format (800x600)</text>
</svg>''')
print(f"  ✓ sample.svg (Vector SVG)")


# ---------------------------------------------------------
# 2. AUDIO FORMATS
# ---------------------------------------------------------
print("\n--- Generating Audio Formats ---")

def run_gst(cmd, outfile):
    result = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if result.returncode == 0 and os.path.exists(outfile):
        size_kb = os.path.getsize(outfile) / 1024
        print(f"  ✓ {os.path.basename(outfile)} ({size_kb:.1f} KB)")
    else:
        print(f"  ✗ Failed to generate {os.path.basename(outfile)}: {result.stderr}")

# MP3 (128kbps test sine wave)
run_gst(
    f"gst-launch-1.0 -e audiotestsrc wave=sine freq=440 num-buffers=150 ! audioconvert ! lamemp3enc target=quality bitrate=128 ! filesink location={os.path.join(AUDIO_DIR, 'sample.mp3')}",
    os.path.join(AUDIO_DIR, 'sample.mp3')
)

# MP3 5-second podcast sample
run_gst(
    f"gst-launch-1.0 -e audiotestsrc wave=ticks freq=440 num-buffers=250 ! audioconvert ! lamemp3enc bitrate=192 ! filesink location={os.path.join(AUDIO_DIR, 'sample-5s.mp3')}",
    os.path.join(AUDIO_DIR, 'sample-5s.mp3')
)

# WAV (16-bit 44.1kHz PCM)
run_gst(
    f"gst-launch-1.0 -e audiotestsrc wave=sine freq=880 num-buffers=150 ! audioconvert ! wavenc ! filesink location={os.path.join(AUDIO_DIR, 'sample.wav')}",
    os.path.join(AUDIO_DIR, 'sample.wav')
)

# M4A / AAC
run_gst(
    f"gst-launch-1.0 -e audiotestsrc wave=sine freq=440 num-buffers=150 ! audioconvert ! voaacenc ! qtmux ! filesink location={os.path.join(AUDIO_DIR, 'sample.m4a')}",
    os.path.join(AUDIO_DIR, 'sample.m4a')
)

# OGG Vorbis
run_gst(
    f"gst-launch-1.0 -e audiotestsrc wave=sine freq=440 num-buffers=150 ! audioconvert ! vorbisenc ! oggmux ! filesink location={os.path.join(AUDIO_DIR, 'sample.ogg')}",
    os.path.join(AUDIO_DIR, 'sample.ogg')
)

# FLAC
run_gst(
    f"gst-launch-1.0 -e audiotestsrc wave=sine freq=440 num-buffers=150 ! audioconvert ! flacenc ! filesink location={os.path.join(AUDIO_DIR, 'sample.flac')}",
    os.path.join(AUDIO_DIR, 'sample.flac')
)


# ---------------------------------------------------------
# 3. VIDEO FORMATS
# ---------------------------------------------------------
print("\n--- Generating Video Formats ---")

# MP4 (720p H.264 + AAC)
run_gst(
    f"gst-launch-1.0 -e videotestsrc pattern=smpte num-buffers=90 ! video/x-raw,width=1280,height=720,framerate=30/1 ! x264enc ! mp4mux name=mux ! filesink location={os.path.join(VIDEO_DIR, 'sample-720p.mp4')} audiotestsrc num-buffers=150 ! audioconvert ! voaacenc ! mux.",
    os.path.join(VIDEO_DIR, 'sample-720p.mp4')
)

# MP4 (1080p H.264 + AAC)
run_gst(
    f"gst-launch-1.0 -e videotestsrc pattern=ball num-buffers=90 ! video/x-raw,width=1920,height=1080,framerate=30/1 ! x264enc ! mp4mux name=mux ! filesink location={os.path.join(VIDEO_DIR, 'sample-1080p.mp4')} audiotestsrc num-buffers=150 ! audioconvert ! voaacenc ! mux.",
    os.path.join(VIDEO_DIR, 'sample-1080p.mp4')
)

# WebM (720p VP8 + Vorbis)
run_gst(
    f"gst-launch-1.0 -e videotestsrc pattern=snow num-buffers=90 ! video/x-raw,width=1280,height=720,framerate=30/1 ! vp8enc ! webmmux name=mux ! filesink location={os.path.join(VIDEO_DIR, 'sample.webm')} audiotestsrc num-buffers=150 ! audioconvert ! vorbisenc ! mux.",
    os.path.join(VIDEO_DIR, 'sample.webm')
)

# MKV (720p H.264 + Vorbis)
run_gst(
    f"gst-launch-1.0 -e videotestsrc pattern=smpte num-buffers=90 ! video/x-raw,width=1280,height=720,framerate=30/1 ! x264enc ! matroskamux name=mux ! filesink location={os.path.join(VIDEO_DIR, 'sample.mkv')} audiotestsrc num-buffers=150 ! audioconvert ! vorbisenc ! mux.",
    os.path.join(VIDEO_DIR, 'sample.mkv')
)

# MOV (QuickTime H.264)
run_gst(
    f"gst-launch-1.0 -e videotestsrc pattern=colors num-buffers=90 ! video/x-raw,width=1280,height=720,framerate=30/1 ! x264enc ! qtmux ! filesink location={os.path.join(VIDEO_DIR, 'sample.mov')}",
    os.path.join(VIDEO_DIR, 'sample.mov')
)

# AVI (JPEG Video + PCM Audio)
run_gst(
    f"gst-launch-1.0 -e videotestsrc pattern=smpte75 num-buffers=90 ! video/x-raw,width=640,height=480,framerate=30/1 ! jpegenc ! avimux ! filesink location={os.path.join(VIDEO_DIR, 'sample.avi')}",
    os.path.join(VIDEO_DIR, 'sample.avi')
)

print("\n--- Test Media Asset Generation Complete ---")
