#!/usr/bin/env python3
"""Generate test vectors for the 4x4 int8 matmul accelerator (Day 5).

Golden model: C[i][j] = relu_sat(sum_k A[i][k] * B[k][j]), where the
inputs are signed int8, the accumulation is exact (32-bit signed), ReLU
clamps negatives to 0, and the result saturates at 127. This is the
SAME math the Verilog accelerator implements; the two are written
independently (Python here, Verilog in rtl/matmul_accel.v), so a shared
misunderstanding of the spec is the only thing a comparison cannot
catch — the directed cases below pin the spec down by hand.

32 cases: 8 directed (each chosen to pin one corner of the spec) +
24 random (fixed seed, so the vectors are reproducible). Each .mem
file holds 128 words: 32 cases x 4 rows, one row per line, byte j of
the row in bits [8j+7:8j] — the same packing the accelerator uses.

  tb/matmul_vectors_a.mem — A rows
  tb/matmul_vectors_b.mem — B rows
  tb/matmul_vectors_c.mem — expected C rows (golden model)

Run from the repo root: python3 tb/gen_matmul_vectors.py
"""

import random

SEED = 20261206
N_CASES = 32
N_DIRECTED = 8


def relu_sat(x):
    """ReLU then saturate to the int8-positive range [0, 127]."""
    if x < 0:
        return 0
    if x > 127:
        return 127
    return x


def matmul_golden(a, b):
    """a, b: 4x4 lists of signed int8. Returns the 4x4 golden C."""
    c = [[0] * 4 for _ in range(4)]
    for i in range(4):
        for j in range(4):
            acc = 0
            for k in range(4):
                acc += a[i][k] * b[k][j]
            c[i][j] = relu_sat(acc)
    return c


def pack_row(row):
    """One 4-byte row -> one 32-bit word, byte j in bits [8j+7:8j]."""
    w = 0
    for j, v in enumerate(row):
        w |= (v & 0xFF) << (8 * j)
    return w


def directed_cases():
    """8 hand-picked cases, each pinning one corner of the spec."""
    ident = [[1 if i == j else 0 for j in range(4)] for i in range(4)]
    b_mixed = [[-5, 7, -100, 3],
               [120, -1, 0, -128],
               [2, 2, 2, 2],
               [-127, 127, -127, 127]]
    zero = [[0] * 4 for _ in range(4)]
    neg128 = [[-128] * 4 for _ in range(4)]
    pos127 = [[127] * 4 for _ in range(4)]
    ones = [[1] * 4 for _ in range(4)]
    neg1 = [[-1] * 4 for _ in range(4)]
    a100 = [[100] * 4 for _ in range(4)]
    b2 = [[2] * 4 for _ in range(4)]
    return [
        # 0: A = identity -> C = relu(B); negatives in B must become 0.
        (ident, b_mixed),
        # 1: A = 0 -> C = 0 whatever B is.
        (zero, b_mixed),
        # 2: (-128)*(-128) = 16384 per product, sum 65536 -> saturate 127.
        (neg128, neg128),
        # 3: 127*(-128) = -16256 per product, sum -65024 -> ReLU 0.
        (pos127, neg128),
        # 4: 127*127 = 16129 per product, sum 64516 -> saturate 127.
        (pos127, pos127),
        # 5: 1*1, sum 4 -> C = 4 everywhere (small positive, no clamp).
        (ones, ones),
        # 6: (-1)*(-1) = 1 per product, sum 4 -> C = 4 (sign handling).
        (neg1, neg1),
        # 7: 100*2 = 200 per product, sum 800 -> saturate 127.
        (a100, b2),
    ]


def random_cases(rng, n):
    """n random cases, values uniform over the full int8 range."""
    cases = []
    for _ in range(n):
        a = [[rng.randint(-128, 127) for _ in range(4)] for _ in range(4)]
        b = [[rng.randint(-128, 127) for _ in range(4)] for _ in range(4)]
        cases.append((a, b))
    return cases


def main():
    rng = random.Random(SEED)
    cases = directed_cases() + random_cases(rng, N_CASES - N_DIRECTED)
    assert len(cases) == N_CASES

    lines_a, lines_b, lines_c = [], [], []
    for idx, (a, b) in enumerate(cases):
        c = matmul_golden(a, b)
        for i in range(4):
            lines_a.append("%08x" % pack_row(a[i]))
            lines_b.append("%08x" % pack_row(b[i]))
            lines_c.append("%08x" % pack_row(c[i]))
        # Sanity: the directed cases must give the hand-computed answers.
        if idx == 0:
            assert c == [[0, 7, 0, 3], [120, 0, 0, 0],
                         [2, 2, 2, 2], [0, 127, 0, 127]], c
        if idx == 1:
            assert c == [[0] * 4 for _ in range(4)], c
        if idx == 2:
            assert c == [[127] * 4 for _ in range(4)], c
        if idx == 3:
            assert c == [[0] * 4 for _ in range(4)], c
        if idx == 4:
            assert c == [[127] * 4 for _ in range(4)], c
        if idx == 5:
            assert c == [[4] * 4 for _ in range(4)], c
        if idx == 6:
            assert c == [[4] * 4 for _ in range(4)], c
        if idx == 7:
            assert c == [[127] * 4 for _ in range(4)], c

    with open("tb/matmul_vectors_a.mem", "w") as f:
        f.write("\n".join(lines_a) + "\n")
    with open("tb/matmul_vectors_b.mem", "w") as f:
        f.write("\n".join(lines_b) + "\n")
    with open("tb/matmul_vectors_c.mem", "w") as f:
        f.write("\n".join(lines_c) + "\n")
    print("wrote 32 cases (%d directed + %d random, seed %d) to "
          "tb/matmul_vectors_{a,b,c}.mem" % (N_DIRECTED,
                                             N_CASES - N_DIRECTED, SEED))


if __name__ == "__main__":
    main()
