"""Validate both receivers against the transmitted bytes, then count bit changes."""

import csv
from pathlib import Path

MODES = 4
WORDS_PER_MODE = 256
WORD_BITS = 8
BYTE_MASK = (1 << WORD_BITS) - 1


def expected_receivers(previous, sample_index):
    """Predict the two register values after one MSB-first sample."""
    word, offset = divmod(sample_index, WORD_BITS)
    # Match the odd stride in tb_rx_activity. The byte wraps every 256 words.
    payload = (73 * word + 19) & BYTE_MASK
    position = WORD_BITS - 1 - offset
    bit = (payload >> position) & 1
    shift, indexed = previous
    return ((shift << 1) | bit) & BYTE_MASK, (indexed & ~(1 << position)) | (
        bit << position
    )


def summarize(trace):
    previous = (0, 0)
    samples = transfers = idle = cycles = 0
    shift_flips = indexed_flips = 0
    for cycles, row in enumerate(csv.reader(trace), 1):
        shift_hex, indexed_hex, done, busy, sample = row
        current = int(shift_hex, 16), int(indexed_hex, 16)
        expected = previous
        if sample == "1":
            expected = expected_receivers(previous, samples)
            samples += 1
        if current != expected:
            raise ValueError(f"cycle {cycles}: expected {expected}, got {current}")
        shift_flips += (previous[0] ^ current[0]).bit_count()
        indexed_flips += (previous[1] ^ current[1]).bit_count()
        previous = current
        idle += busy == "0"
        transfers += done == "1"

    expected_words = MODES * WORDS_PER_MODE
    if (samples, transfers) != (WORD_BITS * expected_words, expected_words):
        raise ValueError(f"incomplete trace: {samples} samples, {transfers} transfers")
    reduction = 100 * (shift_flips - indexed_flips) / shift_flips
    print(f"{cycles} cycles, {idle} idle, {transfers} bytes, {samples} sample edges")
    print(f"RX register bit transitions: shift {shift_flips}, indexed {indexed_flips}")
    print(f"Reduction: {reduction:.2f}%")
    print(f"Logical bit writes: shift {WORD_BITS * samples}, indexed {samples}")


if __name__ == "__main__":
    with Path("build/power/rx.csv").open(newline="") as trace:
        summarize(trace)
