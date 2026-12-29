"""Converts the official Real-ESRGAN weights (BSD-3-Clause) to Core ML.

usage: python convert_models.py <weights folder> <output folder>
Weights: https://github.com/xinntao/Real-ESRGAN/releases
"""
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

TILE = 256


class RDB(nn.Module):
    def __init__(self, nf=64, gc=32):
        super().__init__()
        self.conv1 = nn.Conv2d(nf, gc, 3, 1, 1)
        self.conv2 = nn.Conv2d(nf + gc, gc, 3, 1, 1)
        self.conv3 = nn.Conv2d(nf + 2 * gc, gc, 3, 1, 1)
        self.conv4 = nn.Conv2d(nf + 3 * gc, gc, 3, 1, 1)
        self.conv5 = nn.Conv2d(nf + 4 * gc, nf, 3, 1, 1)

    def forward(self, x):
        act = lambda t: F.leaky_relu(t, 0.2)
        x1 = act(self.conv1(x))
        x2 = act(self.conv2(torch.cat((x, x1), 1)))
        x3 = act(self.conv3(torch.cat((x, x1, x2), 1)))
        x4 = act(self.conv4(torch.cat((x, x1, x2, x3), 1)))
        x5 = self.conv5(torch.cat((x, x1, x2, x3, x4), 1))
        return x5 * 0.2 + x


class RRDB(nn.Module):
    def __init__(self):
        super().__init__()
        self.rdb1, self.rdb2, self.rdb3 = RDB(), RDB(), RDB()

    def forward(self, x):
        return self.rdb3(self.rdb2(self.rdb1(x))) * 0.2 + x


class RRDBNet(nn.Module):
    def __init__(self, blocks=23, nf=64):
        super().__init__()
        self.conv_first = nn.Conv2d(3, nf, 3, 1, 1)
        self.body = nn.Sequential(*[RRDB() for _ in range(blocks)])
        self.conv_body = nn.Conv2d(nf, nf, 3, 1, 1)
        self.conv_up1 = nn.Conv2d(nf, nf, 3, 1, 1)
        self.conv_up2 = nn.Conv2d(nf, nf, 3, 1, 1)
        self.conv_hr = nn.Conv2d(nf, nf, 3, 1, 1)
        self.conv_last = nn.Conv2d(nf, 3, 3, 1, 1)

    def forward(self, x):
        act = lambda t: F.leaky_relu(t, 0.2)
        f = self.conv_first(x)
        f = f + self.conv_body(self.body(f))
        f = act(self.conv_up1(F.interpolate(f, scale_factor=2.0, mode="nearest")))
        f = act(self.conv_up2(F.interpolate(f, scale_factor=2.0, mode="nearest")))
        return self.conv_last(act(self.conv_hr(f)))


class SRVGG(nn.Module):
    def __init__(self, nf=64, n=32):
        super().__init__()
        self.body = nn.ModuleList([nn.Conv2d(3, nf, 3, 1, 1), nn.PReLU(nf)])
        for _ in range(n):
            self.body += [nn.Conv2d(nf, nf, 3, 1, 1), nn.PReLU(nf)]
        self.body.append(nn.Conv2d(nf, 48, 3, 1, 1))

    def forward(self, x):
        y = x
        for m in self.body:
            y = m(y)
        return F.pixel_shuffle(y, 4) + F.interpolate(x, scale_factor=4.0, mode="nearest")


class To8Bit(nn.Module):
    """Core ML image outputs expect values in 0...255."""

    def __init__(self, net):
        super().__init__()
        self.net = net

    def forward(self, x):
        return torch.clamp(self.net(x), 0, 1) * 255


def weights(path):
    d = torch.load(path, map_location="cpu", weights_only=True)
    return d.get("params_ema", d.get("params"))


def load_best(folder):
    net = RRDBNet()
    net.load_state_dict(weights(Path(folder) / "RealESRGAN_x4plus.pth"))
    return net.eval()


def load_fast(folder, denoise=0.5):
    a = weights(Path(folder) / "realesr-general-x4v3.pth")
    b = weights(Path(folder) / "realesr-general-wdn-x4v3.pth")
    net = SRVGG()
    net.load_state_dict({k: denoise * a[k] + (1 - denoise) * b[k] for k in a})
    return net.eval()


def convert(net, out):
    x = torch.rand(1, 3, TILE, TILE)
    traced = torch.jit.trace(To8Bit(net).eval(), x)
    m = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=x.shape, scale=1 / 255.0,
                             color_layout=ct.colorlayout.RGB)],
        outputs=[ct.ImageType(name="output", color_layout=ct.colorlayout.RGB)],
        minimum_deployment_target=ct.target.iOS16,
        compute_precision=ct.precision.FLOAT16,
        convert_to="mlprogram",
    )
    m.author = "Xintao Wang et al. (Real-ESRGAN)"
    m.license = "BSD-3-Clause"
    m.save(str(out))


if __name__ == "__main__":
    src, dst = Path(sys.argv[1]), Path(sys.argv[2])
    dst.mkdir(parents=True, exist_ok=True)
    with torch.no_grad():
        convert(load_fast(src), dst / "UpscaleFast.mlpackage")
        convert(load_best(src), dst / "UpscaleBest.mlpackage")
