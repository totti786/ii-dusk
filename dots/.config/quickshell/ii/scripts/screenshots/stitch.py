#!/usr/bin/env python3
"""Append a downward-scrolled frame to a screenshot with matching overlap."""

import argparse
from pathlib import Path

from PIL import Image, ImageChops, ImageStat

MAX_PIXELS = 64_000_000
MAX_FRAMES = 60


def mean_difference(first, second):
    return ImageStat.Stat(ImageChops.difference(first, second)).mean[0]


def alignment(previous, current):
    if previous.size != current.size or previous.height < 80:
        raise ValueError("The capture size changed or the selection is too short")
    width, height = previous.size
    first = previous.convert("L").resize((min(width, 80), height), Image.Resampling.BOX)
    second = current.convert("L").resize(first.size, Image.Resampling.BOX)
    cols = first.width
    if mean_difference(first, second) < 0.5:
        raise ValueError("Scroll down before adding another frame")

    def edge_height(from_bottom):
        for count in range(0, height // 4, 4):
            y = height - count - 4 if from_bottom else count
            box = (0, y, cols, y + 4)
            if mean_difference(first.crop(box), second.crop(box)) > 2:
                return count
        return 0

    header = edge_height(False)
    footer = edge_height(True)
    bottom = height - footer
    minimum = max(32, (bottom - header) // 5)
    # Rank offsets using a short strip, then check multiple strips for each
    # plausible offset so repeating lines and blank space cannot decide a match.
    strip = second.crop((0, header, cols, header + minimum))
    candidates = []
    for delta in range(6, bottom - header - minimum + 1):
        match = first.crop((0, header + delta, cols, header + delta + minimum))
        distance = mean_difference(strip, match)
        if distance <= 5:
            candidates.append((distance, delta))
    ranked = []
    for _, delta in sorted(candidates)[:16]:
        start = header + delta
        lhs = first.crop((0, start, cols, bottom))
        rhs = second.crop((0, header, cols, bottom - delta))
        if ImageStat.Stat(lhs).stddev[0] < 5:
            continue
        ranked.append((mean_difference(lhs, rhs), delta))
    ranked.sort()
    if not ranked or ranked[0][0] > 3:
        raise ValueError("Could not match frames. Scroll a shorter distance and try again")
    score, delta = ranked[0]
    if any(abs(other - delta) > 4 and error <= score + 0.35 for error, other in ranked[1:]):
        raise ValueError("Overlap is ambiguous. Try again with more distinct content")
    return delta, footer


def append(folder, frame_path):
    current = Image.open(frame_path).convert("RGB")
    result_path = folder / "preview.png"
    previous_path = folder / "previous.png"
    count_path = folder / "count"
    if count_path.exists():
        count = int(count_path.read_text())
        if count >= MAX_FRAMES:
            raise ValueError("Frame limit reached. Finish this capture")
        previous = Image.open(previous_path).convert("RGB")
        result = Image.open(result_path).convert("RGB")
        delta, footer = alignment(previous, current)
        width, height = result.size
        if (height + delta) * width > MAX_PIXELS or height + delta > 32768:
            raise ValueError("Image size limit reached. Finish this capture")
        merged = Image.new("RGB", (width, height + delta))
        merged.paste(result.crop((0, 0, width, height - footer)), (0, 0))
        merged.paste(current.crop((0, current.height - footer - delta, width, current.height)), (0, height - footer))
    else:
        count = 0
        if current.width * current.height > MAX_PIXELS:
            raise ValueError("The selected region is too large")
        merged = current

    pending = folder / "pending.png"
    merged.save(pending, compress_level=2)
    pending.replace(result_path)
    frame_path.replace(previous_path)
    count_path.write_text(str(count + 1))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("frame", type=Path)
    args = parser.parse_args()
    try:
        append(args.directory, args.frame)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
