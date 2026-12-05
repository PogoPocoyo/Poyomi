"""Builds the Core ML upscaler from Real-ESRGAN's realesr-animevideov3 weights, and checks them with a numpy reference."""
import sys, numpy as np
sys.path.insert(0, sys.argv[0].rsplit("/", 1)[0])
from load_pth import load

TILE = 256
SCALE = 4

def layers(sd):
    sd = sd.get("params", sd)
    convs, alphas = [], []
    i = 0
    while f"body.{i}.weight" in sd:
        w = sd[f"body.{i}.weight"]
        if w.ndim == 4:
            convs.append((w, sd[f"body.{i}.bias"]))
        else:
            alphas.append(w)
        i += 1
    return convs, alphas

def np_forward(x, convs, alphas):
    """x: (3,H,W) float32 in 0..1. Reference forward pass."""
    def conv(x, w, b):
        c, h, wd = x.shape
        p = np.pad(x, ((0, 0), (1, 1), (1, 1)))
        cols = np.stack([p[:, dy:dy + h, dx:dx + wd] for dy in range(3) for dx in range(3)], axis=1)  # c,9,h,w
        wk = w.reshape(w.shape[0], c, 9)
        return np.einsum("okn,knhw->ohw", wk, cols, optimize=True) + b[:, None, None]
    out = x
    for idx, (w, b) in enumerate(convs):
        out = conv(out, w, b)
        if idx < len(alphas):
            a = alphas[idx][:, None, None]
            out = np.where(out >= 0, out, a * out)
    c, h, wd = out.shape
    r = SCALE
    out = out.reshape(3, r, r, h, wd).transpose(0, 3, 1, 4, 2).reshape(3, h * r, wd * r)  # pixel shuffle
    base = x.repeat(r, axis=1).repeat(r, axis=2)
    return out + base

def build(convs, alphas, out_path):
    import coremltools as ct
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.mil import types

    @mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, TILE, TILE), dtype=types.fp32)],
                opset_version=ct.target.iOS17)
    def prog(image):
        out = image
        for idx, (w, b) in enumerate(convs):
            out = mb.conv(x=out, weight=w, bias=b, pad_type="custom", pad=[1, 1, 1, 1], name=f"conv{idx}")
            if idx < len(alphas):
                out = mb.prelu(x=out, alpha=alphas[idx], name=f"prelu{idx}")
        out = mb.pixel_shuffle(x=out, upscale_factor=SCALE, name="shuffle")
        base = mb.upsample_nearest_neighbor(x=image, scale_factor_height=SCALE, scale_factor_width=SCALE, name="base")
        out = mb.add(x=out, y=base, name="residual")
        out = mb.mul(x=out, y=255.0, name="to_bytes")
        out = mb.clip(x=out, alpha=0.0, beta=255.0, name="upscaled")
        return out

    model = ct.convert(
        prog,
        inputs=[ct.ImageType(name="image", shape=(1, 3, TILE, TILE), scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
        outputs=[ct.ImageType(name="upscaled", color_layout=ct.colorlayout.RGB)],
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT16,
    )
    model.author = "Xintao Wang et al. (Real-ESRGAN, BSD-3-Clause); converted for Poyomi"
    model.license = "BSD-3-Clause"
    model.short_description = f"Real-ESRGAN realesr-animevideov3: {TILE}x{TILE} RGB tile in, x{SCALE} RGB tile out."
    model.save(out_path)
    print(model.get_spec().description)

def image_output(path):
    """coremltools leaves a MIL program's output as a tensor; mark it as an RGB image so Core ML hands back a pixel buffer."""
    import coremltools as ct, os
    from coremltools.proto import FeatureTypes_pb2 as ft
    model = ct.models.MLModel(path, skip_model_load=True)
    spec = model.get_spec()
    out = spec.description.output[0]
    out.type.imageType.width = TILE * SCALE
    out.type.imageType.height = TILE * SCALE
    out.type.imageType.colorSpace = ft.ImageFeatureType.RGB
    # Only the description changes, so rewrite the spec in place and keep the weights file as it is.
    with open(os.path.join(path, "Data/com.apple.CoreML/model.mlmodel"), "wb") as f:
        f.write(spec.SerializeToString())
    return spec

if __name__ == "__main__":
    pth, out = sys.argv[1], sys.argv[2]
    convs, alphas = layers(load(pth))
    print(len(convs), "convs", len(alphas), "prelus")
    if len(sys.argv) > 3:
        from PIL import Image
        img = Image.open(sys.argv[3]).convert("RGB")
        x = np.asarray(img, dtype=np.float32).transpose(2, 0, 1) / 255
        y = np_forward(x, convs, alphas)
        Image.fromarray((np.clip(y, 0, 1) * 255).round().astype(np.uint8).transpose(1, 2, 0)).save(out + ".reference.png")
        img.resize((img.width * SCALE, img.height * SCALE), Image.BICUBIC).save(out + ".bicubic.png")
    build(convs, alphas, out)
    image_output(out)
