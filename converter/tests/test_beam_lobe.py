"""environment.beam_lobe on synthetic projector textures (vehicles round 10-26)."""

import math

import numpy as np

from environment import beam_lobe


def _texture(n: float, size: int = 128, cone_deg: float = 60.0) -> np.ndarray:
    t = ((np.arange(size) + 0.5) / size - 0.5) * 2.0 * math.tan(math.radians(cone_deg))
    a = np.arctan(np.abs(t))
    lum = np.cos(a) ** n
    srgb = (lum ** (1.0 / 2.2) * 255.0).clip(0, 255)
    img = np.repeat(srgb[:, None], size, axis=1)
    return np.repeat(img[..., None], 3, axis=2).astype(np.uint8)


def test_lobe_recovers_the_exponent() -> None:
    for n in (4.0, 12.0, 40.0):
        got = beam_lobe(_texture(n))
        assert abs(got - n) <= max(1.0, 0.1 * n), (n, got)


def test_dark_texture_is_flat() -> None:
    assert beam_lobe(np.zeros((32, 32, 3), np.uint8)) == 1.0
