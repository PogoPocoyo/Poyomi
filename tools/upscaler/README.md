# Page upscaler model

`Poyomi/Resources/AnimeUpscaler.mlpackage` is Real-ESRGAN's `realesr-animevideov3` (BSD-3-Clause) converted to Core ML.
It takes a 256×256 RGB tile and returns a 1024×1024 RGB tile; `Model/PageUpscaler.swift` cuts pages into tiles and
stitches the results.

To rebuild it (works on Linux; no PyTorch needed, the weights are read straight from the `.pth` file):

```sh
python3 -m venv venv && ./venv/bin/pip install coremltools numpy pillow
curl -LO https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-animevideov3.pth
./venv/bin/python convert.py realesr-animevideov3.pth AnimeUpscaler.mlpackage [test.png]
```

With a test image it also writes a numpy reference upscale and a bicubic one next to the output, to compare by eye.
