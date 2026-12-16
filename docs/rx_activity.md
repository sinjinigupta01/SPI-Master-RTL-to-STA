# SPI master receive switching activity

Run `scripts/rx_activity.sh` from the repository with Verilator 5, a C++20
compiler, Make and Python 3.10 or later. The script generates
`build/power/rx.csv` and checks the trace against the expected bit sequence.
Measured with Verilator 5.054, default 8 bit words, 100 MHz system clock,
CLK_DIV 4, and 16 extra idle cycles before each start.

| Metric | Default shift | Indexed receive |
| --- | ---: | ---: |
| RX storage bit transitions | 32,744 | 5,014 |
| Logical bit writes | 65,536 | 8,192 |
| Matching loopback transfers | 1,024 | 1,024 |

The indexed register had **84.69% fewer bit transitions** for this byte order.
The default shifts all eight bits on each sample. With `RX_INDEXED=1`, the
master uses the SPI edge count to select one destination bit per sample.
That reduces logical write width by 87.5%. Both implementations keep the
same clock and commit the completed byte at the same time.

Each master loops its own MOSI back to MISO. Each mode transmits all 256
byte values in order (73 × i + 19) modulo 256. The bench compares every
output each falling system clock edge after reset and checks received bytes.
Across 92,160 cycles (17,408 with busy low), the trace records both RX
values, done, busy and the sample enable from the preceding rising edge.
Python sums the bit counts of successive XORs from reset and validates
both register values, including holds, across 8,192 samples.

Results depend on byte order and data correlation. Counts cover only the
eight rx_shift outputs. They exclude decoder activity, glitches, routing,
and clock distribution. This is an RTL activity comparison, not a power
estimate or evidence of physical clock gating. The existing timing and
area reports apply to the default implementation only.
