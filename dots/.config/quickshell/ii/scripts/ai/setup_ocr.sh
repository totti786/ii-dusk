#!/bin/sh
# Local OCR for numbered screen captures (about 600 MB). Remove with: rm -rf ~/.local/share/ii-ocr
# Without it, scripts/ai/screen_marks.py falls back to tesseract.
set -e
dir="${XDG_DATA_HOME:-$HOME/.local/share}/ii-ocr"
mkdir -p "$dir"
[ -x "$dir/venv/bin/python" ] || uv venv -q --python 3.12 "$dir/venv"
VIRTUAL_ENV="$dir/venv" uv pip install -q 'rapidocr[rtl]==3.10.1' openvino onnxruntime pillow
# OpenVINO pulls in a usage reporter that inference does not need.
VIRTUAL_ENV="$dir/venv" uv pip uninstall -q openvino-telemetry
# Fetch the Arabic/Latin models now, not during the first capture.
"$dir/venv/bin/python" -I -c 'import io,subprocess,sys; from PIL import Image; b=io.BytesIO(); Image.new("RGB",(64,32),"white").save(b,"PNG"); subprocess.run([sys.executable,"-I",sys.argv[1]],input=b.getvalue(),check=True)' "$(dirname "$(readlink -f "$0")")/ocr_lines.py"
