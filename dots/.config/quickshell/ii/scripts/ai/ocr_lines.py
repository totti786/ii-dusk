#!/usr/bin/env python3
"""Read text lines and their boxes from images. Local models only.

Run by the interpreter in ~/.local/share/ii-ocr/venv (scripts/ai/setup_ocr.sh),
so the shell's own Python never loads the models. PP-OCRv6 tiny finds the lines;
PP-OCRv5 Arabic reads both Arabic and Latin text.

Without arguments: one image on stdin, one JSON array on the last line.
With --serve: stays loaded. Each request is a decimal byte count, a newline and
the image; each answer is one JSON array on one line. A line whose pixels were
read before is not read again. Exits when stdin closes or after IDLE seconds.
"""
import collections
import hashlib
import io
import json
import os
import select
import sys

import numpy as np
from PIL import Image
from rapidocr import EngineType, LangRec, ModelType, OCRVersion, RapidOCR

IDLE = 60  # seconds the loaded models are kept: across the steps of one task, not forever
CACHED_LINES = 3000
MIN_SCORE = .5  # RapidOCR's own default


def load():
    return RapidOCR(params={
        "Global.log_level": "error", "Global.use_cls": False,
        # Lines are found with ONNX Runtime and read with OpenVINO. OpenVINO for both was
        # no faster and held 900 MB, which ran an 8 GB machine out; ONNX Runtime for both
        # holds 200 MB but reads a text-heavy screen half as fast. This holds about 400 MB.
        "Det.engine_type": EngineType.ONNXRUNTIME, "Rec.engine_type": EngineType.OPENVINO,
        # Screen text survives this, and finding lines gets about a third faster.
        "Det.limit_type": "max", "Det.limit_side_len": 1280,
        "Det.ocr_version": OCRVersion.PPOCRV6, "Det.model_type": ModelType.TINY,
        "EngineConfig.onnxruntime.intra_op_num_threads": 4,
        "EngineConfig.onnxruntime.inter_op_num_threads": 1,
        # More threads only burn CPU here: two read as fast as all of them.
        "EngineConfig.openvino.inference_num_threads": 2,
        "Rec.ocr_version": OCRVersion.PPOCRV5, "Rec.model_type": ModelType.MOBILE,
        "Rec.lang_type": LangRec.ARABIC,
    })


def cut(image, quad):
    """One line as an upright rectangle. Screen text is not rotated, and this costs nothing."""
    xs, ys = [p[0] for p in quad], [p[1] for p in quad]
    left, top = max(0, int(min(xs))), max(0, int(min(ys)))
    return np.ascontiguousarray(image[top:int(max(ys)) + 1, left:int(max(xs)) + 1])


def read(engine, data, cache):
    whole = hashlib.blake2b(data, digest_size=16).digest()
    if whole in cache:  # nothing on screen changed
        cache.move_to_end(whole)
        return cache[whole]
    image = np.array(Image.open(io.BytesIO(data)).convert("RGB"))[:, :, ::-1]  # the models expect BGR
    found = engine(image, use_det=True, use_cls=False, use_rec=False)
    boxes = getattr(found, "boxes", None)
    if boxes is None or not len(boxes):
        return []
    crops = [cut(image, quad) for quad in boxes]
    keys = [(crop.shape, hashlib.blake2b(crop.tobytes(), digest_size=16).digest()) for crop in crops]
    missing = {key: crop for key, crop in zip(keys, crops) if key not in cache}
    if missing:
        result = engine.recognize_txt(list(missing.values()))
        for key, text, score in zip(missing, result.txts, result.scores):
            cache[key] = (text, float(score))
    lines = []
    for key, quad in zip(keys, boxes):
        text, score = cache[key]
        cache.move_to_end(key)
        if text.strip() and score >= MIN_SCORE:
            xs, ys = [p[0] for p in quad], [p[1] for p in quad]
            lines.append({"text": text, "score": round(score, 3),
                          "box": [int(min(xs)), int(min(ys)), int(max(xs) - min(xs)), int(max(ys) - min(ys))]})
    cache[whole] = lines
    while len(cache) > CACHED_LINES:
        cache.popitem(last=False)
    return lines


def receive(buffer, want):
    """Bytes from stdin until `want(buffer)` says enough, or None at EOF or after IDLE seconds."""
    while not want(buffer):
        if not select.select([0], [], [], IDLE)[0]:
            return None
        chunk = os.read(0, 1 << 20)
        if not chunk:
            return None
        buffer += chunk
    return buffer


def serve():
    engine, cache, buffer = load(), collections.OrderedDict(), bytearray()
    # The first read compiles the models; do it now, while nobody is waiting.
    blank = io.BytesIO()
    Image.new("RGB", (320, 64), "white").save(blank, "PPM")
    read(engine, blank.getvalue(), cache)
    while True:
        if receive(buffer, lambda b: b"\n" in b) is None:
            return
        head, _, rest = bytes(buffer).partition(b"\n")
        size, buffer = int(head), bytearray(rest)
        if receive(buffer, lambda b: len(b) >= size) is None:
            return
        data, buffer = bytes(buffer[:size]), buffer[size:]
        try:
            answer = read(engine, data, cache)
        except Exception:
            answer = None  # the caller falls back to a one-shot read
        print(json.dumps(answer, ensure_ascii=False), flush=True)


def main():
    if sys.argv[1:] == ["--serve"]:
        serve()
    else:
        print(json.dumps(read(load(), sys.stdin.buffer.read(), collections.OrderedDict()), ensure_ascii=False))


if __name__ == "__main__":
    main()
