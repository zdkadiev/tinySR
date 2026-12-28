"""Sample machine-wide GPU load under a CPU-only and GPU-enabled Core ML run."""

import re
import subprocess
import threading
import time
from statistics import median

import coremltools as ct
import numpy as np
from export import CAPACITY, PACKAGE


def measure(mode):
    model = (
        ct.models.MLModel(str(PACKAGE), compute_units=ct.ComputeUnit[mode])
        if mode
        else None
    )
    x = np.random.default_rng(42).standard_normal((CAPACITY, 80), dtype=np.float32)
    data = {
        "features": x,
        "language": np.array([[1, 0, 0]], dtype=np.float32),
        "valid": np.array([(CAPACITY - 7) // 2], dtype=np.int32),
    }
    samples = []

    def monitor():
        for _ in range(14):
            time.sleep(0.25)
            output = subprocess.check_output(
                ["ioreg", "-r", "-c", "IOAccelerator", "-d", "1"]
            )
            samples.append(int(re.search(rb'"Device Utilization %"=(\d+)', output)[1]))

    if model:
        model.predict(data)
    worker = threading.Thread(target=monitor)
    worker.start()
    start = time.perf_counter()
    count = 0
    while worker.is_alive():
        if model:
            model.predict(data)
            count += 1
        else:
            time.sleep(0.05)
    elapsed = time.perf_counter() - start
    print(
        mode,
        "median GPU %",
        median(samples[4:]),
        "ms per call",
        round(elapsed * 1000 / count, 2) if count else None,
        samples,
        flush=True,
    )


if __name__ == "__main__":
    for mode in (None, "CPU_ONLY", "CPU_AND_GPU", None):
        measure(mode)
