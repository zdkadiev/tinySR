"""Decode the pinned en-ru-uk TZF3 pack, without modifying TinyASR's checkout."""

import hashlib
import math
import struct
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / ".deps/models/en-ru-uk.tzf"


def load():
    blob = PACK.read_bytes()
    expected = (ROOT / "Resources/Models.sha256").read_text().split()[0]
    if hashlib.sha256(blob).hexdigest() != expected or blob[:4] != b"TZF3":
        raise ValueError("Expected the pinned EN/RU/UK model")
    cursor = 4

    def take(size):
        nonlocal cursor
        offset = cursor
        cursor += size
        if cursor > len(blob):
            raise ValueError("truncated TZF pack")
        return offset

    def u32():
        return struct.unpack_from("<I", blob, take(4))[0]

    def string():
        length = struct.unpack_from("<H", blob, take(2))[0]
        offset = take(length)
        return blob[offset : offset + length].decode()

    def tensor(n, dtype):
        take(-cursor % 4)
        return np.frombuffer(blob, dtype, n, take(n * np.dtype(dtype).itemsize))

    cfg = {string(): u32() for _ in range(u32())}
    text = {string(): string() for _ in range(u32())}
    weights = {}
    for _ in range(u32()):
        name = string()
        integer, rank = struct.unpack_from("<BB", blob, take(2))
        shape = tuple(u32() for _ in range(rank))
        count = math.prod(shape)
        if integer:
            bits, group, half = struct.unpack_from("<BIB", blob, take(6))
            rows, cols = shape[0], count // shape[0]
            padded = math.ceil(cols / group) * group
            if bits == 4:
                packed = tensor((rows * padded + 1) // 2, np.uint8)
                codes = np.stack((packed & 15, packed >> 4), axis=1).reshape(-1)[
                    : rows * padded
                ]
                codes = codes.astype(np.int8) - 8
            elif bits == 8:
                codes = tensor(rows * padded, np.int8)
            else:
                raise ValueError(bits)
            scales = tensor(rows * padded // group, "<f2" if half else "<f4")
            values = codes.reshape(-1, group) * scales.astype(np.float32)[:, None]
            values = values.reshape(rows, padded)[:, :cols]
        else:
            values = tensor(count, "<f4")
        if name.startswith(("encoder.", "encoder_embed.", "lang_embed.")):
            weights[name] = np.ascontiguousarray(values.reshape(shape))
    pieces = [string() for _ in range(u32())]
    assert cursor == len(blob) and len(pieces) == cfg["vocab"]
    return cfg, text, weights
