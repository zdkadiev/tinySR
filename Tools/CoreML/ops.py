"""Core ML primitives for the acoustic encoder."""

import numpy as np


class CoreML:
    def __init__(self):
        from coremltools.converters.mil import Builder

        self.mb = Builder

    def array(self, x):
        return np.ascontiguousarray(x, dtype=np.float32)

    def linear(self, x, weight, bias):
        return self.mb.linear(x=x, weight=weight, bias=bias)

    def conv(self, x, w, bias, strides, pad, groups):
        return self.mb.conv(
            x=x,
            weight=w,
            bias=bias,
            strides=strides,
            groups=groups,
            pad_type="custom",
            pad=np.repeat(pad, 2).astype(np.int32),
        )

    def reshape(self, x, shape):
        return self.mb.reshape(x=x, shape=shape)

    def permute(self, x, axes):
        return self.mb.transpose(x=x, perm=axes)

    def take(self, x, start, n, axis=0, step=1):
        begin = [0] * len(x.shape)
        end = list(x.shape)
        stride = [1] * len(x.shape)
        begin[axis], end[axis], stride[axis] = (
            start,
            min(start + n * step, end[axis]),
            step,
        )
        return self.mb.slice_by_index(x=x, begin=begin, end=end, stride=stride)

    def concat(self, xs, axis=0):
        return self.mb.concat(values=xs, axis=axis)

    def pad(self, x, widths):
        return self.mb.pad(x=x, pad=np.array(widths, dtype=np.int32).ravel())

    def add(self, x, y):
        return self.mb.add(x=x, y=y)

    def sub(self, x, y):
        return self.mb.sub(x=x, y=y)

    def mul(self, x, y):
        return self.mb.mul(x=x, y=y)

    def matmul(self, x, y):
        return self.mb.matmul(x=x, y=y)

    def softplus(self, x):
        return self.mb.softplus(x=x)

    def tanh(self, x):
        return self.mb.tanh(x=x)

    def sigmoid(self, x):
        return self.mb.sigmoid(x=x)

    def softmax(self, x):
        return self.mb.softmax(x=x, axis=-1)

    def rms_inverse(self, x):
        ms = self.mb.reduce_mean(x=self.mb.square(x=x), axes=[-1], keep_dims=True)
        return self.mb.rsqrt(x=ms, epsilon=0.0)

    def sum_middle(self, x):
        return self.mb.reduce_sum(x=x, axes=[1])

    def limit(self, rows, valid, ds=1):
        """Generate a mask and repeat-last indices for a padded Zipformer stack."""
        mb = self.mb
        if ds != 1:
            valid = mb.floor_div(x=mb.add(x=valid, y=ds - 1), y=ds)
        idx = np.arange(rows, dtype=np.int32)
        invalid = mb.greater_equal(x=idx, y=valid)
        mask = mb.cast(x=invalid, dtype="fp32")
        keep = mb.reshape(x=mb.sub(x=1.0, y=mask), shape=(rows, 1))
        repeat = mb.minimum(x=idx, y=mb.sub(x=valid, y=1))
        return keep, mb.mul(x=mask, y=-1000.0), repeat, valid

    def right_scale(self, factors, valid, rows):
        # Only the last K valid positions use the right edge scale. Row K
        # of the lookup table is zero for out-of-range positions.
        mb = self.mb
        k = factors.shape[-1]
        idx = mb.sub(x=np.arange(rows, dtype=np.int32) + k, y=valid)
        safe = mb.select(
            cond=mb.logical_or(x=mb.less(x=idx, y=0), y=mb.greater_equal(x=idx, y=k)),
            a=np.full(rows, k, dtype=np.int32),
            b=idx,
        )
        table = np.pad(factors[1].T, [(0, 1), (0, 0)])
        return mb.gather(x=table, indices=safe, axis=0)

    def repeat_last(self, x, indices):
        return self.mb.gather(x=x, indices=indices, axis=0)
