"""Count RX register transitions and check each sample against the test pattern."""
import csv

previous = (0, 0)
samples = transfers = idle = cycles = 0
shift = indexed = 0
with open("build/power/rx.csv", newline="") as trace:
    for cycles, row in enumerate(csv.reader(trace), 1):
        a, b, done, busy, sample = row
        current = (int(a, 16), int(b, 16))
        expected = previous
        if sample == "1":
            word, offset = divmod(samples, 8)
            data = (73 * word + 19) % 256
            pos = 7 - offset
            bit = (data >> pos) & 1
            expected = ((2 * previous[0] + bit) & 255,
                        (previous[1] & ~(1 << pos)) | (bit << pos))
            samples += 1
        if current != expected:
            raise ValueError(f"cycle {cycles}: expected {expected}, got {current}")
        shift += (previous[0] ^ current[0]).bit_count()
        indexed += (previous[1] ^ current[1]).bit_count()
        previous = current
        idle += busy == "0"
        transfers += done == "1"

if (samples, transfers) != (8192, 1024):
    raise ValueError(f"incomplete trace: {samples} samples, {transfers} transfers")
print(f"{cycles} cycles, {idle} idle, {transfers} bytes, {samples} sample edges")
print(f"RX register bit transitions: shift {shift}, indexed {indexed}")
print(f"Reduction: {100 * (shift - indexed) / shift:.2f}%")
print(f"Logical bit writes: shift {8 * samples}, indexed {samples}")
