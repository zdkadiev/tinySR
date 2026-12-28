"""Zipformer2 acoustic encoder for KeyMic's pinned EN/RU/UK model.

The host provides 80-bin log-mel features and a language index.
One padded input serves all supported full-context lengths.
"""

from functools import lru_cache

import numpy as np
from weights import load


def softmax(values):
    e = np.exp(values - values.max())
    return e / e.sum()


@lru_cache(maxsize=32)
def relative_positions(t, dim):
    v = np.arange(1 - t, t, dtype=np.float32)[:, None]
    scale = np.float32(np.sqrt(dim))
    compressed = scale * np.sign(v) * np.log1p(np.abs(v) / scale)
    angles = np.arctan(compressed * (2 * np.pi / dim)) * np.arange(
        1, dim // 2 + 1, dtype=np.float32
    )
    result = np.stack((np.cos(angles), np.sin(angles)), axis=-1).reshape(len(v), dim)
    result[:, -1] = 1
    return result


class Encoder:
    def __init__(self, op):
        self.op = op
        self.cfg, self.text, raw = load()
        self.w = {k: op.array(v) for k, v in raw.items()}
        self.down = {
            k: op.array(softmax(v).reshape(1, -1, 1))
            for k, v in raw.items()
            if k.endswith(("downsample.bias", "downsample_output.bias"))
        }
        self.scales = {
            k: op.array(np.exp(v)) for k, v in raw.items() if k.endswith(".log_scale")
        }
        self.edge = {k: v for k, v in raw.items() if k.endswith("chunkwise_conv_scale")}

    def stack(self, index):
        return tuple(
            self.cfg[f"{name}.{index}"]
            for name in [
                "encoder_dim",
                "downsampling_factor",
                "num_heads",
                "cnn_module_kernel",
                "num_encoder_layers",
            ]
        )

    def linear(self, x, name):
        return self.op.linear(x, self.w[name + ".weight"], self.w[name + ".bias"])

    def conv(self, x, name, stride, pad, groups=1):
        return self.op.conv(
            x, self.w[name + ".weight"], self.w[name + ".bias"], stride, pad, groups
        )

    def swoosh(self, x, left=False):
        op = self.op
        shift, offset = (4.0, 0.035) if left else (1.0, 0.3132617)
        return op.sub(op.sub(op.softplus(op.sub(x, shift)), op.mul(x, 0.08)), offset)

    def norm(self, x, name):
        op = self.op
        scale = op.rms_inverse(op.sub(x, self.w[name + ".bias"]))
        return op.mul(x, op.mul(scale, self.scales[name + ".log_scale"]))

    def bypass(self, x, y, name):
        return self.op.add(
            x, self.op.mul(self.op.sub(y, x), self.w[name + ".bypass_scale"])
        )

    def front(self, features, language, bounds):
        op = self.op
        x = op.reshape(features, (1, 1, features.shape[0], 80))
        for index, stride, pad in [
            (0, (1, 1), (0, 1)),
            (4, (2, 2), (0, 0)),
            (7, (1, 2), (0, 0)),
        ]:
            x = self.swoosh(self.conv(x, f"encoder_embed.conv.{index}", stride, pad))
        t = x.shape[2]
        x = op.mul(x, op.reshape(bounds[0], (1, 1, t, 1)))
        residual = x
        pad = (3, 3)
        prefix = "encoder_embed.convnext."
        x = self.conv(x, prefix + "depthwise_conv", (1, 1), pad, 128)
        x = self.swoosh(self.conv(x, prefix + "pointwise_conv1", (1, 1), (0, 0)), True)
        x = op.add(residual, self.conv(x, prefix + "pointwise_conv2", (1, 1), (0, 0)))
        x = op.reshape(op.permute(x, (0, 2, 1, 3)), (t, 128 * 19))
        x = self.norm(self.linear(x, "encoder_embed.out"), "encoder_embed.out_norm")
        return op.add(
            x, op.matmul(language, self.op.take(self.w["lang_embed.weight"], 0, 3))
        )

    def downsample(self, x, factor, key):
        op = self.op
        n, d = x.shape
        pad = -n % factor
        if pad:
            x = op.concat([x] + [op.take(x, n - 1, 1)] * pad)
        groups = op.reshape(x, ((n + pad) // factor, factor, d))
        return op.sum_middle(op.mul(groups, self.down[key]))

    def split(self, x, widths):
        start = 0
        slices = []
        for width in widths:
            slices.append(self.op.take(x, start, width, 1))
            start += width
        assert start == x.shape[1]
        return slices

    def heads(self, x, h):
        return self.op.permute(
            self.op.reshape(x, (x.shape[0], h, x.shape[1] // h)), (1, 0, 2)
        )

    def attention(self, x, name, heads, mask, pe):
        op = self.op
        t = x.shape[0]
        q, k, pq = self.split(
            self.linear(x, name + ".in_proj"), [32 * heads, 32 * heads, 4 * heads]
        )
        scores = op.matmul(
            self.heads(q, heads), op.permute(self.heads(k, heads), (0, 2, 1))
        )
        proj = self.w[name + ".linear_pos.weight"]
        pos = op.matmul(pe, op.permute(proj, (1, 0)))
        relative = op.matmul(
            self.heads(pq, heads), op.permute(self.heads(pos, heads), (0, 2, 1))
        )
        # Relative column for query i and key j is t-1-i+j. Drop one element
        # of stride per query by reinterpreting a contiguous slice.
        if t > 1:
            width = 2 * t - 2
            flat = op.reshape(relative, (heads, t * (width + 1)))
            shifted = op.reshape(op.take(flat, t - 1, t * width, 1), (heads, t, width))
            relative = op.take(shifted, 0, t, 2)
        scores = op.add(scores, relative)
        scores = op.add(scores, mask)
        return op.softmax(scores)

    def convolution(self, x, name, kernel, bounds):
        op = self.op
        t, d = x.shape
        a, b = self.split(self.linear(x, name + ".in_proj"), [d, d])
        g = op.mul(a, op.sigmoid(b))
        g = op.mul(g, bounds[0])
        left = kernel // 2
        past = op.pad(g, [(left, 0), (0, 0)])
        base = name + ".depthwise_conv."

        def depthwise(z, key, pad):
            channels = op.reshape(op.permute(z, (1, 0)), (1, d, z.shape[0]))
            result = self.conv(channels, base + key, (1,), (pad,), d)
            return op.permute(op.reshape(result, (d, t)), (1, 0))

        causal = depthwise(past, "causal_conv", 0)
        local = depthwise(g, "chunkwise_conv", left)
        factors = self.edge[base + "chunkwise_conv_scale"]
        scale = np.ones((t, d), np.float32)
        count = min(t, kernel)
        scale[:count] += factors[0, :, :count].T
        scale = op.add(op.array(scale), op.right_scale(factors, bounds[3], t))
        y = self.swoosh(op.add(causal, op.mul(local, scale)))
        return op.add(x, self.linear(y, name + ".out_proj"))

    def layer(self, x, name, h, kernel, mask, pe, bounds):
        op = self.op
        t, d = x.shape

        def ff(z, index):
            base = f"{name}.feed_forward{index}"
            y = self.swoosh(self.linear(z, base + ".in_proj"), True)
            return op.add(z, self.linear(y, base + ".out_proj"))

        def attend(z, index):
            base = f"{name}.self_attn{index}"
            v = self.linear(z, base + ".in_proj")
            context = op.matmul(att, self.heads(v, h))
            rows = op.reshape(op.permute(context, (1, 0, 2)), (t, 12 * h))
            return op.add(z, self.linear(rows, base + ".out_proj"))

        orig = x
        att = self.attention(x, name + ".self_attn_weights", h, mask, pe)
        x = ff(x, 1)
        base = name + ".nonlin_attention"
        a, b, c = self.split(self.linear(x, base + ".in_proj"), [3 * d // 4] * 3)
        v = op.mul(b, op.tanh(a))
        first = op.reshape(op.take(att, 0, 1), (t, t))
        y = op.mul(op.matmul(first, v), c)
        x = op.add(x, self.linear(y, base + ".out_proj"))
        x = attend(x, 1)
        x = self.convolution(x, name + ".conv_module1", kernel, bounds)
        x = ff(x, 2)
        x = self.bypass(orig, x, name + ".bypass_mid")
        x = attend(x, 2)
        x = self.convolution(x, name + ".conv_module2", kernel, bounds)
        x = self.norm(ff(x, 3), name + ".norm")
        return self.bypass(orig, x, name + ".bypass")

    def __call__(self, features, language, valid):
        op = self.op
        n = (features.shape[0] - 7) // 2
        limits = {ds: op.limit((n + ds - 1) // ds, valid, ds) for ds in (1, 2, 4, 8)}
        x = self.front(features, language, limits[1])
        t = x.shape[0]
        outputs = []
        for i in range(self.cfg["n_stacks"]):
            d, ds, h, kernel, layers = self.stack(i)
            base = f"encoder.encoders.{i}"
            if d > x.shape[1]:
                x = op.pad(x, [(0, 0), (0, d - x.shape[1])])
            elif d < x.shape[1]:
                x = op.take(x, 0, d, 1)
            orig = x
            if ds != 1:
                x = op.repeat_last(x, limits[1][2])
                x = self.downsample(x, ds, base + ".downsample.bias")
            bounds = limits[ds]
            mask = bounds[1]
            pe = op.array(relative_positions(x.shape[0], self.cfg["pos_dim"]))
            prefix = base + (".encoder" if ds != 1 else "")
            for j in range(layers):
                x = self.layer(x, f"{prefix}.layers.{j}", h, kernel, mask, pe, bounds)
            if ds != 1:
                repeated = op.mul(
                    op.reshape(x, (x.shape[0], 1, d)), op.array(np.ones((1, ds, 1)))
                )
                up = op.reshape(repeated, (x.shape[0] * ds, d))
                x = self.bypass(orig, op.take(up, 0, t), base + ".out_combiner")
            outputs.append(x)
        combined = [outputs[-1]]
        width = combined[0].shape[1]
        for stage in reversed(outputs[:-1]):
            if stage.shape[1] > width:
                combined.append(op.take(stage, width, stage.shape[1] - width, 1))
                width = stage.shape[1]
        combined = op.concat(combined, 1)
        combined = op.repeat_last(combined, limits[1][2])
        return self.downsample(combined, 2, "encoder.downsample_output.bias")
