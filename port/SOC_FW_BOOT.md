# Round 39: SPARC firmware console, boot handoff and multithread control

This round turns the round-32/34/37 small-SoC Boot ROM into a small
standalone firmware environment and adds the remaining small-SoC thread
control seams needed before an OS/Linux payload can be considered.

## 1. Firmware image and console (`port/scripts/soc_boot.s`)

The committed `port/rtl/t1_boot_rom.v` is still generated from
`port/scripts/soc_boot.s` by `make -C port soc-rom`.  The boot self-test
(UART loopback, timer, cacheable DRAM/AXI RMW, IRQ/ERR policy) is
unchanged and writes status word 1 at the same cycle count as round 37.
After that status store the firmware enters a polling console instead of
halting:

* UART TX polling: TXSTAT bit0 (busy), TXDATA write.
* UART RX polling: RXDATA bit8 (valid, read clears), bit7:0 data.
* Console line input is packed into registers (MSB-first bytes) with a
  maximum of seven printable characters; no stack frame or DRAM scratch
  buffer is needed.
* Echo is returned with CRLF; CR or LF terminates a line; backspace/DEL
  are ignored; over-long input is ignored.
* Commands (exact match): `help`, `status`, `version`, `boot`.
* The banner/status strings are in `.rodata`; `soc_boot.ld` aligns the
  `.data`/`.rodata` output section to 8 bytes so `diag2hex.py` writes
  packed strings at their linked addresses without a 4-byte shift.

The firmware console is a bring-up/debug interface, not a POSIX tty:
the UART has one received byte of buffering, so the testbench inserts
idle-line time between stimulus bytes to match the firmware's polled
echo loop at the short simulation `BIT_CLKS=8` baud rate.

## 2. sun4v-style boot handoff subset

The reset path already establishes the T1 hyperprivileged boot state
(`%hpstate` RED clear, `%tba`/`%htba` trap vector base, `%tl=0`,
`%pstate`, `%ccr`, `%asi`, and the 0x200-entry vector table).  The
`boot` command adds a small explicit handoff descriptor at PA
`0x00f0000000` (64 bytes):

| word | offset | field |
|---|---|---|
| 0 | 0x00 | magic `0x5431534f43310000` (`"T1SOC1\0\0"`) |
| 1 | 0x08 | version = 1 |
| 2 | 0x10 | entry PC (canonical low address) |
| 3 | 0x18 | memory base PA |
| 4 | 0x20 | memory size (bytes, nonzero) |
| 5 | 0x28 | console MMIO PA (`0xfff0021000`) |
| 6 | 0x30 | flags (bit0 = console present) |
| 7 | 0x38 | XOR checksum of words 0..6 |

Validation checks magic, version, XOR checksum, nonzero memory size, and
entry in `[base, base+size)`.  Invalid descriptors print
`boot bad` and return to the prompt.  A valid descriptor
prints `boot ok` and jumps with:

* `%o0` = descriptor pointer
* `%o1` = memory base
* `%o2` = memory size

This is a deliberately small sun4v-style handoff interface (privileged
vector table plus explicit boot descriptor/entry argument convention).
It is **not** a full sun4v hypervisor: there is no hvapi/machine-description
service set, vdev/vcons transport, or Linux kernel image in this tree.
The payload used by the self-test (`port/tb/soc_fw_payload.s`) verifies
the handoff registers and writes status word 2 to the SoC status sink.

## 3. Thread control and interrupt target (RTL)

`port/rtl/t1_iob.v` adds:

* IRQ page word 6 (`0xfff0023030`) `IRQ_TARGET` (RW [1:0], default 0):
  target thread id used in CPX hardware-interrupt `INT_RET` packets.
  Existing thread-0 behaviour is unchanged when left at reset value.
* MMIO page `0xfff0024000` (`THREAD_CTL`):

| word | offset | name | description |
|---|---|---|---|
| 0 | 0x00 | `THREAD_RESET` | W [3:0] queue CPX INT_RET type 01 reset; R pending |
| 1 | 0x08 | `THREAD_WAKE`  | W [3:0] queue CPX INT_RET type 11 resume; R pending |
| 2 | 0x10 | `THREAD_NUKE`  | W [3:0] queue CPX INT_RET type 10 nuke/idle; R pending |
| 3 | 0x18 | `THREAD_PENDING` | R `{nuke[3:0], wake[3:0], reset[3:0]}` |
| 4 | 0x20 | `THREAD_LAST` | R `{59'b0, valid, last_tid[1:0], last_type[1:0]}` |
| 5 | 0x28 | `THREAD_SENT` | R [15:0] saturating delivered packet count |

Commands are accepted only after the initial boot reset packet is
retired.  The responder emits one thread-control packet per idle cycle,
priority reset > wake > nuke > hardware interrupt, and a pending bit
clears when its packet is driven on the CPX seam.

## 4. Tests

* `make -C port soc-fw-sim` builds `tb_soc_fw` + preloaded payload:
  drives the UART pins separately, waits for banner/prompt, exercises
  `help`, `version`, an unknown command, rejects the stale DRAM word as
  a bad boot descriptor, installs a valid descriptor via the SRAM
  backdoor, issues `boot`, and requires payload status 2 plus the
  `SOC FW PASS` marker.
* `make -C port soc-mt-sim` builds `soc_mt_boot.s` as a test Boot ROM and
  runs it on the real SMT4 core (`tb_soc_mt`):
  thread 0 queues reset and wake packets for threads 1 and 2 through
  `THREAD_CTL`, sets `IRQ_TARGET=1`, arms the timer interrupt, and each
  thread reports status to `thread_status_mem`; the bench requires
  tid1/tid2 alive (0x101/0x102), tid1/tid2 wake (0x201/0x202), tid1
  targeted IRQ handler (0x301), and tid0 done (0x001), with ordering
  checks.  No DRAM/AXI traffic is generated.

## 5. Honest scope and follow-ups

* The console is polled and single-byte-buffered; no interrupt-driven
  RX FIFO, ANSI escape handling, or multiple simultaneous consoles.
* The boot handoff is a small local ABI; actual Linux/sun4v boot still
  needs the full hypervisor trap/service layer, virtual console/device
  interfaces, TLB walker integration and a kernel/userland payload.
* The shared full T1 FPU backend is still not instantiated in this
  minimal SoC (`t1_soc_top` contains the core + IOB + AXI memory
  bridge); FP instructions currently reach the IOB/unhandled path.  The
  FPGA board configuration is intentionally FPU-less to preserve area.
* Multithread reset/wake was tested on the SMT4 simulation core; the
  board bitstream uses the SMT1 real-size core (thread 0 only), while
  the same MMIO/CPX path is present in `t1_iob`.

## 6. Validation evidence (round 39)

```
make -C port soc-rom          # exit 0, 838 ROM words, 1 outside word ignored, diff clean
make -C port soc-sim          # exit 0: status cyc=8715 / PASS 8736,
                              # exact AXI census, SOC PASS
make -C port soc-mt-sim       # exit 0: MT PASS reset/wake tids 1+2,
                              # targeted timer IRQ tid1, tid0 done (cycles=7297)
make -C port soc-fw-sim       # exit 0: banner/prompt, help/version/unknown,
                              # bad descriptor rejected, boot ok + payload
                              # status 2, SOC FW BOOT PASS, SOC FW PASS
make -C port soc-sim-memimpl  # exit 0: behavioral vs fpga logs byte-identical
make -C port regress-unit     # exit 0: 18/18 autodiff + all unit lanes PASS
```
