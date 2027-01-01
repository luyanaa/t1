ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
TOP ?= sparc
SMT ?= 4
FPU ?= 1
# R11: core count.  CORES=1 is the frozen default (RTL_SPARC0 only, every
# pre-R11 build artifact bit-identical); CORES=2 compiles sparc1 into a
# SEPARATE build tree (BUILD_ID gains -c2) so the coherence lane can never
# perturb the single-core baselines.
CORES ?= 1
# G1b VIS 2.0 subset integration knob.  Default 0 preserves the R45/R47
# baseline images exactly (all VIS2 RTL edits are inside ifdef
# T1_VIS2_SUBSET); target-specific builds use a separate BUILD_ID and
# include the port/rtl helper files below.
VIS2_SUBSET ?= 0
ifneq ($(filter-out 0 1,$(VIS2_SUBSET)),)
$(error VIS2_SUBSET must be 0 or 1)
endif
# Round 35: memory-core implementation for simulation/synthesis filelists.
# behavioral = design/sys/iop/srams/rtl/t1mem_*_core.v (simulation
#              models, default);
# fpga       = port/fpga/mem/t1mem_*_core_fpga.v inference models
#              (same module interfaces, FPGA memory primitives).
MEM_IMPL ?= behavioral
ifneq ($(filter-out behavioral fpga,$(MEM_IMPL)),)
$(error MEM_IMPL must be behavioral or fpga)
endif

# R2-P0-1: build-cache configuration isolation.  BUILD used to be one
# flat port/build, so back-to-back `make SMT=4 FPU=1` then
# `make SMT=1 FPU=0` silently reused the first run's core1_rtl.f,
# config.v and the 224MB cmp_top_env.vvp: TOP/SMT/FPU change the
# gen_filelist invocation and none of them appeared as prerequisite
# VALUES, only as prerequisite file sets.  The build directory now keys
# on every path-safe generator knob, and the remaining flag tuple
# (DIMM/IOBDG/L2MEM/EXTRA_*/ENV_SRC/tool version) is covered by the
# .cmp_env.args fingerprint stamp on the vvp rule: coexistence from the
# directory, correctness from the stamp.
BUILD_ID ?= $(TOP)-smt$(SMT)-fpu$(FPU)$(if $(filter 2,$(CORES)),-c2,)$(if $(filter fpga,$(MEM_IMPL)),-memfpga,)$(if $(filter 1,$(VIS2_SUBSET)),-vis2,)$(if $(filter 1,$(MEM_SPARSE)),-sparsemem,)
BUILD := $(ROOT)/port/build/$(BUILD_ID)

ifneq ($(filter-out 1 2 4,$(SMT)),)
$(error SMT must be 1, 2, or 4)
endif
# SMT=2 uses the multi-thread datapath (the Sun RTL has no separate
# two-thread logic); threads 2 and 3 simply stay idle.
ifneq ($(filter-out 0 1,$(FPU)),)
$(error FPU must be 0 or 1)
endif
# 6.1: CORES range check.  Support matrix is CORES 1/2 only - before
# this guard CORES=4 (or any other value) silently generated the
# single-core system because RTL_SPARC1 was the only knob and nothing
# counted what actually elaborated.
ifneq ($(filter-out 1 2,$(CORES)),)
$(error CORES must be 1 or 2 (support matrix: CORES 1/2 x SMT 1/2/4 x FPU 0/1, L2 banks fixed 4))
endif

# Compile-time configuration for the core.  SMT=1 selects the existing
# FPGA_SYN_1THREAD path; FPU=0 disables the shared FPU (FP instructions
# trap FP_DISABLED).  TID stays 2 bits for PCX/CPX compatibility.
SMT_DEFS := $(if $(filter 1,$(SMT)),-DSPARC_1THREAD,$(if $(filter 2,$(SMT)),-DSPARC_2THREAD,))
CORES_DEFS := $(if $(filter 2,$(CORES)),-DRTL_SPARC1,)
FPU_DEFS := $(if $(filter 0,$(FPU)),-DSPARC_NO_FPU,)
VIS2_DEFS := $(if $(filter 1,$(VIS2_SUBSET)),-DT1_VIS2_SUBSET,)
VIS2_SRCS := $(if $(filter 1,$(VIS2_SUBSET)),port/rtl/t1_vis2_decode.v port/rtl/t1_vis2_int.v,)
CONFIG_DEFS := $(SMT_DEFS) $(FPU_DEFS) $(CORES_DEFS) $(VIS2_DEFS)
CONFIG_NAMES := $(patsubst -D%,%,$(CONFIG_DEFS))
# Round 38 full-SoC FPGA image configuration: the board bring-up
# bitstream uses the real SMT1 physical sizing (letting the 75k-LUT
# memory-macro budget fit the GW5AST-138) unless overridden.
SOC_FPGA_SMT ?= 1
ifneq ($(filter-out 1 2 4,$(SOC_FPGA_SMT)),)
$(error SOC_FPGA_SMT must be 1, 2, or 4)
endif
SOC_FPGA_SMT_DEF := $(if $(filter 1,$(SOC_FPGA_SMT)),-DSPARC_1THREAD,$(if $(filter 2,$(SOC_FPGA_SMT)),-DSPARC_2THREAD,))
SOC_FPGA_CONFIG_NAMES := $(patsubst -D%,%,$(SOC_FPGA_SMT_DEF) $(FPU_DEFS) $(CORES_DEFS))
# Simulation-only: flops model a defined power-up state (RTL_FF_POR_INIT in
# swrvr_clib.v) so benches no longer need to force unreset thread-state
# flops.  Never defined for synthesis.
SIM_DEFS := -DRTL_FF_POR_INIT

PYTHON ?= python3
# Chip-level headers (iop.h, sparc_config.h) for the benches; iverilog only
# honours +incdir for files listed inside a -f library, not for the sources
# named on the command line.
RTL_INC := -I$(ROOT)/design/sys/iop/include
IVERILOG ?= iverilog
VVP ?= vvp
VERILATOR ?= verilator
YOSYS ?= yosys
JOBS ?= $(shell nproc 2>/dev/null || echo 2)

# Toolchain search order: /opt/oss-cad-suite (this machine's install),
# then the legacy /shared path.  Round 29: the committed /shared default
# was dead on the development machine; both are overrideable.
ifeq ($(wildcard /opt/oss-cad-suite/bin/yosys),)
OSS_CAD_SUITE ?= /shared/oss-cad-suite/bin
else
OSS_CAD_SUITE ?= /opt/oss-cad-suite/bin
endif
FPGA_TARGET ?= gowin
ifneq ($(filter-out gowin,$(FPGA_TARGET)),)
$(error FPGA_TARGET must be gowin for the Tang Mega 138K board flow)
endif
FPGA_YOSYS ?= $(if $(wildcard $(OSS_CAD_SUITE)/yosys),$(OSS_CAD_SUITE)/yosys,$(YOSYS))
NEXTPNR ?= $(OSS_CAD_SUITE)/nextpnr-himbaechel
GOWIN_PACK ?= $(OSS_CAD_SUITE)/gowin_pack
FPGA_DEVICE ?= GW5AST-LV138FPG676AC1/I0
FPGA_FAMILY ?= GW5AST-138C
FPGA_CST ?= $(ROOT)/port/fpga/tang_mega_138k.cst
# The full core reaches ~76% LUT utilization; timing-driven analytic
# placement is prohibitively slow at that density.  The heap placer is the
# cheapest legalization attempt (it can still fail at this utilisation).
FPGA_PNR_FLAGS ?= --placer heap --no-tmdriv --freq 50 --timing-allow-fail
FPGA_BUILD := $(BUILD)/fpga
ASIC_DIR := $(ROOT)/port/asic

.PHONY: all icarus verilator yosys smoke smoke-verilator diag-smoke fpu-smoke fpu-unit proto-unit regress clean filelist-force \
	cmp-env-build cmp-env-run cmp-diag cmp-diag-neg regress-core regress-memif regress-cmp regress-axi regress-all \
	regress-store regress-store-negative regress-ccx regress-memif-legacy \
	regress-modern regress-legacy regress-system \
	fpga-flist fpga-sim fpga-synth fpga-pnr fpga-bitstream fpga fpga-smoke \
	soc-boot soc-rom soc-sim soc-sim-memimpl soc-xport soc-err soc-ecc-atomic soc-diags soc-lint soc-synth \
	soc-tsb-hw soc-tsb-core soc-tsb-smp \
	soc-pnr soc-timing-signoff soc-bitstream soc-fpga soc-fpga-sim soc-fpga-board-io soc-fpga-gl-reset-sim soc-flist \
	soc-fw-sim soc-mt-sim \
	tsb-walker-unit tsb-walker-formal tsb-tlu-bridge-unit tsb-tlu-bridge-formal \
	tsb-pcx-unit tsb-tlu-unit-unit tsb-ps1-ecc-unit \
	tsb-tlb-fill-unit tsb-tlb-fill-fpga-unit \
	l2-geometry-audit l2-16way-unit l2-16way-core-build l2-16way-diag \
	l2-16way-soc-flist l2-16way-soc-synth l2-16way-soc-pnr \
	l2-16way-soc-timing-signoff l2-16way-l2-synth vis2-unit \
	vuad-hi-unit vuad-hi-integ-unit mbist-vuad-hi-unit \
	l2-bank4 regress-bank4 \
	vis2-g2-diag vis2-g2-ecc-diag vis2-g2-l2t16-diag \
	ospg-diag ospg-unit regress-ospg \
	vis2-diag vis2-diag-target \
	uart-cdc-unit axi-ecc-policy-unit frf-audit \
	axi-mem-store-unit axi-mem-store-overflow \
	frf-full-unit frf-post-synth-unit \
	sram-autodiff \
	asic-smoke asic-config asic-synth \
	playback playback-nop playback-simple_br playback-smoke \
	diag-build cmp-build cmp-run FORCE \
	diag diag-run memimage l2mem-unit dimm-unit

# R4: delete a partially-written target when its recipe dies - an
# interrupted iverilog used to leave a truncated .vvp that looked
# fresh to the next make.
.DELETE_ON_ERROR:

all: icarus verilator yosys

# Regenerate the $readmemh L2 preload image (test l2_buf) from the C-array
# memory image in the diag firmware source. Output is committed under
# port/stim/l2_buf.mem; @addr units are 64-bit words (pa/8).
MEMIMAGE_SRC := $(ROOT)/port/firmware/mbfw_diag_memimage.c
STIM_DIR := $(ROOT)/port/stim

memimage: $(STIM_DIR)/l2_buf.mem

$(STIM_DIR)/l2_buf.mem: $(MEMIMAGE_SRC) $(ROOT)/port/scripts/memimage2hex.py
	$(PYTHON) $(ROOT)/port/scripts/memimage2hex.py \
		--src $(MEMIMAGE_SRC) --out $@

# Assemble a legacy "direct"-style diag into a $readmemh memory image for
# the open-source testbench.  Usage:
#   make -C port diag-build DIAG=verif/diag/assembly/IFU/priv_ch_dlyslt.s
# Output: $(BUILD)/diag/<name>/<name>.mem (see build_diag.py for the
# toolchain, per-diag defines and the memory map).  The regression
# prereqs below call the script directly with -o into the same layout;
# build_diag.py keeps its flat scratch/work dir for the intermediates.
diag-build:
	@mkdir -p $(BUILD)/diag/$(basename $(notdir $(DIAG)))
	$(PYTHON) $(ROOT)/port/scripts/build_diag.py $(DIAG) \
		-o $(BUILD)/diag/$(basename $(notdir $(DIAG)))/$(basename $(notdir $(DIAG))).mem

# core1_rtl.f is a REAL file target (it used to be the phony `filelist`):
# a phony prereq is always "newer", so the 224MB cmp_top_env.vvp rebuilt on
# EVERY make - three wasted netlist builds per regression run, TMPDIR
# pressure (iverilog stages through it), and the concurrent-make netlist
# corruption all trace back to this.  Regenerates when the generator, the
# config, the Makefile (TOP/CONFIG_NAMES), or any design source changes.
# R2-P0-1: headers too (.vh/.h).  A header edit does not change the
# filelist contents, but it changes every netlist that includes it, so
# touching a header must force the .f (and through it the vvp) to rebuild.
DESIGN_SRCS := $(shell find $(ROOT)/design \( -name '*.v' -o -name '*.vh' -o -name '*.h' \) 2>/dev/null)

$(BUILD)/core1_rtl.f: $(ROOT)/port/scripts/gen_filelist.py \
		$(ROOT)/port/scripts/flist_common.py \
		$(wildcard $(ROOT)/port/config/*.config) \
		$(ROOT)/port/Makefile $(DESIGN_SRCS) \
		$(addprefix $(ROOT)/,$(VIS2_SRCS)) \
		$(ROOT)/lib/u1/u1.behV $(ROOT)/lib/m1/m1.behV
	@mkdir -p $(BUILD)
	$(PYTHON) $(ROOT)/port/scripts/gen_filelist.py \
		--mode rtl \
		--top $(TOP) \
		--mem-impl $(MEM_IMPL) \
		$(foreach d,$(CONFIG_NAMES),--define $(d)) \
		$(foreach f,$(VIS2_SRCS),--extra-src $(ROOT)/$(f)) \
		-o $(BUILD)/core1_rtl.f \
		--config-v $(BUILD)/config.v \
		--yosys $(BUILD)/core1_rtl.ys

# Convenience alias for the aggregate dev targets below.
filelist: $(BUILD)/core1_rtl.f

# Escape hatch: drop the generated filelist so the next make regenerates it.
filelist-force:
	rm -f $(BUILD)/core1_rtl.f

icarus: filelist
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s $(TOP) \
		-f $(BUILD)/core1_rtl.f \
		-o $(BUILD)/core1_rtl.vvp

verilator: filelist
	cd $(ROOT) && $(VERILATOR) --lint-only --language 1364-2001 \
		--no-timing --top-module $(TOP) -Wno-fatal \
		-f $(BUILD)/core1_rtl.f

yosys: filelist
	cd $(ROOT) && $(YOSYS) -q -s $(BUILD)/core1_rtl.ys

smoke: filelist
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_core_smoke $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f \
		design/sys/iop/rtl/iop_fpga.v \
		port/tb/tb_core_smoke.v \
		-o $(BUILD)/core1_smoke.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/core1_smoke.vvp > $(BUILD)/smoke_icarus.log 2>&1 || \
		{ cat $(BUILD)/smoke_icarus.log; exit 1; }
	@grep -q "SMOKE PASS" $(BUILD)/smoke_icarus.log || \
		{ cat $(BUILD)/smoke_icarus.log; echo "SMOKE FAIL (Icarus)"; exit 1; }
	@cat $(BUILD)/smoke_icarus.log
	@echo "SMOKE PASS (Icarus)"

smoke-verilator: filelist
	cd $(ROOT) && $(VERILATOR) --binary --timing $(SIM_DEFS) \
		--language 1364-2001 -Wno-fatal \
		--top-module tb_core_smoke --build-jobs $(JOBS) \
		-CFLAGS "-O0" \
		--Mdir $(BUILD)/obj_smoke -o vsmoke \
		-f $(BUILD)/core1_rtl.f \
		+define+INNO_MUXEX \
		design/sys/iop/rtl/iop_fpga.v \
		port/tb/tb_core_smoke.v
	$(BUILD)/obj_smoke/vsmoke > $(BUILD)/smoke_verilator.log 2>&1 || \
		{ cat $(BUILD)/smoke_verilator.log; exit 1; }
	@grep -q "SMOKE PASS" $(BUILD)/smoke_verilator.log || \
		{ cat $(BUILD)/smoke_verilator.log; echo "SMOKE FAIL (Verilator)"; exit 1; }
	@cat $(BUILD)/smoke_verilator.log
	@echo "SMOKE PASS (Verilator)"

# Multi-thread boot smoke: every thread comes out of reset, asks the trap
# handler for its thread id and reports a good trap.  Covers the per-TID
# reset/IFILL/status paths that tb_core_smoke.v cannot reach (trap
# handlers, th_fork, per-thread status collection).
#   THREADS follows SMT so SMT=1 runs the single-thread variant.
DIAG_SMoke := $(ROOT)/port/diag/mt_boot_smoke.s
diag-smoke: $(BUILD)/tb_diag.vvp
	$(PYTHON) $(ROOT)/port/scripts/build_diag.py $(DIAG_SMoke)
	$(MAKE) -C $(ROOT)/port diag \
		MEM=$$($(PYTHON) $(ROOT)/port/scripts/build_diag.py \
			--mem-path-only $(DIAG_SMoke)) \
		THREADS=$(if $(SMT),$(SMT),4)
	@echo "DIAG PASS (mt_boot_smoke, $(if $(SMT),$(SMT),4) thread(s))"

# ---------------------------------------------------------------
# FPU smoke: tb_diag + the real shared FPU block
# ---------------------------------------------------------------
# Same harness as `diag`, but the testbench also instantiates
# design/sys/iop/fpu/rtl/fpu.v (-DFPU_SMOKE) and routes the PCX request
# types 5'h0a/5'h0b to it, so FP instructions really execute.  With FPU=0
# the core sets fpen=0 and the same image takes FP_DISABLED instead.
FPU_DIAG ?= $(ROOT)/port/diag/fpu_smoke.s

$(BUILD)/tb_fpu.vvp: $(BUILD)/core1_rtl.f $(ROOT)/port/tb/tb_diag.v \
		$(ROOT)/design/sys/iop/rtl/iop_fpga.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_diag $(SIM_DEFS) -DFPU_SMOKE \
		-f $(BUILD)/core1_rtl.f \
		design/sys/iop/rtl/iop_fpga.v \
		port/tb/tb_diag.v \
		-o $@

fpu-smoke: $(BUILD)/tb_fpu.vvp
	$(PYTHON) $(ROOT)/port/scripts/build_diag.py $(FPU_DIAG)
	cd $(ROOT) && $(VVP) $(BUILD)/tb_fpu.vvp \
		+memfile=$$($(PYTHON) $(ROOT)/port/scripts/build_diag.py \
			--mem-path-only $(FPU_DIAG)) \
		+threads=$(if $(SMT),$(SMT),4) $(FPU_PLUSARGS) \
		> $(BUILD)/fpu_smoke.log 2>&1 || \
		{ cat $(BUILD)/fpu_smoke.log; exit 1; }
	@grep -q "DIAG PASS" $(BUILD)/fpu_smoke.log || \
		{ echo "FPU SMOKE FAIL - see $(BUILD)/fpu_smoke.log"; exit 1; }
	@echo "FPU SMOKE PASS"

# ---------------------------------------------------------------
# FPU block unit test: drives the real design/sys/iop/fpu/rtl/fpu.v
# over its PCX/CPX ports with the packets the core's FFU/LSU produce.
# Needs the FPU in the netlist, so it is only meaningful with FPU=1.
# ---------------------------------------------------------------
$(BUILD)/tb_fpu_unit.vvp: $(BUILD)/core1_rtl.f $(ROOT)/port/tb/tb_fpu_unit.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_fpu_unit $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f \
		port/tb/tb_fpu_unit.v \
		-o $@

fpu-unit: $(BUILD)/tb_fpu_unit.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_fpu_unit.vvp \
		> $(BUILD)/fpu_unit.log 2>&1 || { cat $(BUILD)/fpu_unit.log; exit 1; }
	@grep -q "FPU-UNIT PASS" $(BUILD)/fpu_unit.log || \
		{ cat $(BUILD)/fpu_unit.log; exit 1; }
	@tail -2 $(BUILD)/fpu_unit.log

# -----------------------------------------------------------------------
# L2 memory model unit test: the dram_l2mem_ch line-transaction semantics
# (rd_ack as a capture credit, critical-chunk-first fills, wr_ack as a
# write-buffer reservation before any data, explicit address map).  This
# runs in a couple of seconds and pins down the contract an AXI4 master
# has to reproduce later.
# -----------------------------------------------------------------------
$(BUILD)/tb_l2mem.vvp: $(ROOT)/port/tb/tb_l2mem.v $(ROOT)/design/sys/iop/dram/rtl/dram_l2mem.v \
		$(ROOT)/lib/m1/m1.behV
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005-sv -DRTL_L2MEM_DRAM \
		-o $@ port/tb/tb_l2mem.v design/sys/iop/dram/rtl/dram_l2mem.v \
		lib/m1/m1.behV

l2mem-unit: $(BUILD)/tb_l2mem.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_l2mem.vvp > $(BUILD)/l2mem_unit.log 2>&1 || \
		{ cat $(BUILD)/l2mem_unit.log; exit 1; }
	@grep -q "L2MEM TB PASS" $(BUILD)/l2mem_unit.log || \
		{ cat $(BUILD)/l2mem_unit.log; exit 1; }
	@tail -2 $(BUILD)/l2mem_unit.log

# -----------------------------------------------------------------------
# TODO 7.1 unit test: the AXI memory adapter stack
# (t1_l2mem_axi_ch + t1_axi_line_master + axi_sram_model).  Same sctag
# contract as tb_l2mem plus the AXI-specific hard requirements: pending
# write capture, RAW/WAR ordering, RRESP->mecc, BRESP->sticky wr_err.
# -----------------------------------------------------------------------
$(BUILD)/tb_axi_l2mem.vvp: $(ROOT)/port/tb/tb_axi_l2mem.v \
		$(ROOT)/port/rtl/t1_l2mem_axi_ch.v $(ROOT)/port/rtl/t1_axi_line_master.v \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/lib/m1/m1.behV
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 \
		-o $@ port/tb/tb_axi_l2mem.v port/rtl/t1_l2mem_axi_ch.v \
		port/rtl/t1_axi_line_master.v port/env/axi_sram_model.v \
		lib/m1/m1.behV

axi-l2mem-unit: $(BUILD)/tb_axi_l2mem.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_l2mem.vvp > $(BUILD)/axi_l2mem_unit.log 2>&1 || \
		{ cat $(BUILD)/axi_l2mem_unit.log; exit 1; }
	@grep -q "TB_AXI_L2MEM PASS" $(BUILD)/axi_l2mem_unit.log || \
		{ cat $(BUILD)/axi_l2mem_unit.log; exit 1; }
	@tail -2 $(BUILD)/axi_l2mem_unit.log

# -----------------------------------------------------------------------
# P0: AXI main-memory STORE semantics (port/env/axi_sram_model.v).
#
# The model simulates MAIN memory, not a cache: it is keyed by the FULL
# 40-bit line PA (chained hash, no eviction), so two distinct lines can
# never alias, a write can never destroy an unrelated line, and a fresh
# line never inherits a dead line's bytes or ECC.  If the line pool ever
# runs out the model stops with a FATAL overflow instead of dropping the
# write silently.
#
# tb_axi_mem_store.v proves:
#   A. 64 distinct lines that ALL share the pre-P0 set index (PA[15:6])
#      are all retained with their own data and ECC (the old 8-way model
#      kept at most 8 of them - the bench fails on it).
#   B. several lines in the SAME hash bucket stay independent (chain
#      lookup).
#   C. a line allocated after another line was written reads back ZERO in
#      every byte the caller did not write and carries the ECC of zeros.
#   D. with +axi_max_lines=N the (N+1)-th line trips a FATAL overflow.
# -----------------------------------------------------------------------
$(BUILD)/tb_axi_mem_store.vvp: $(ROOT)/port/tb/tb_axi_mem_store.v \
		$(ROOT)/port/env/axi_sram_model.v
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 \
		-o $@ port/tb/tb_axi_mem_store.v port/env/axi_sram_model.v

$(BUILD)/tb_axi_mem_partial_neg.vvp: $(ROOT)/port/tb/tb_axi_mem_partial_neg.v \
		$(ROOT)/port/env/axi_sram_model.v
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 \
		-o $@ port/tb/tb_axi_mem_partial_neg.v port/env/axi_sram_model.v

# round-62: the full-line write contract must kill every violation class
# with its named fatal - AWLEN/AWSIZE/AWBURST/WSTRB/WLAST/alignment.
axi-mem-contract-neg: $(BUILD)/tb_axi_mem_partial_neg.vvp
	@echo "== axi-mem write-contract negative matrix =="
	@for v in wstrb awlen awsize awburst wlast align; do \
		cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_mem_partial_neg.vvp +viol=$$v \
			> $(BUILD)/axi_mem_neg_$$v.log 2>&1; \
		rc=$$?; \
		if [ $$rc -eq 0 ]; then \
			cat $(BUILD)/axi_mem_neg_$$v.log; \
			echo "axi-mem-contract-neg FAIL: $$v accepted silently"; exit 1; \
		fi; \
		grep -q "write contract violation" $(BUILD)/axi_mem_neg_$$v.log || \
			{ cat $(BUILD)/axi_mem_neg_$$v.log; \
			  echo "axi-mem-contract-neg FAIL: no contract message for $$v"; exit 1; }; \
		if grep -q "TB-NEG-UNENFORCED" $(BUILD)/axi_mem_neg_$$v.log; then \
			echo "axi-mem-contract-neg FAIL: $$v reached the unenforced end"; exit 1; \
		fi; \
	done
	@echo "AXI-MEM-CONTRACT-NEG PASS (wstrb+awlen+awsize+awburst+wlast+align all fatal)"

axi-mem-store-unit: $(BUILD)/tb_axi_mem_store.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_mem_store.vvp > $(BUILD)/axi_mem_store_unit.log 2>&1 || \
		{ cat $(BUILD)/axi_mem_store_unit.log; exit 1; }
	@grep -q "TB_AXI_MEM_STORE PASS" $(BUILD)/axi_mem_store_unit.log || \
		{ cat $(BUILD)/axi_mem_store_unit.log; exit 1; }
	@tail -3 $(BUILD)/axi_mem_store_unit.log

# negative case: the overflow must be FATAL (non-zero exit), never a
# silently dropped write.
axi-mem-store-overflow: $(BUILD)/tb_axi_mem_store.vvp
	@echo "== axi-mem-store: overflow must be FATAL =="
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_mem_store.vvp +axi_max_lines=8 > $(BUILD)/axi_mem_store_overflow.log 2>&1; \
		rc=$$?; \
		if [ $$rc -eq 0 ]; then \
			cat $(BUILD)/axi_mem_store_overflow.log; \
			echo "axi-mem-store-overflow FAIL: overflow did not trip the FATAL"; exit 1; \
		fi; \
		grep -q "FATAL: main-memory line table overflow" $(BUILD)/axi_mem_store_overflow.log || \
			{ cat $(BUILD)/axi_mem_store_overflow.log; \
			  echo "axi-mem-store-overflow FAIL: no FATAL overflow message"; exit 1; }
	@tail -2 $(BUILD)/axi_mem_store_overflow.log

# -----------------------------------------------------------------------
# Round-30 constrained-random stress validation of the AXI memory stack
# (port/tb/tb_axi_stress.v): independent line-granular oracle, multi-FBID
# flooding, RAW/WAR/WAW cross pressure, coverage minimums.  The default
# run is stress-free; the axi-stress-configs target adds the review's
# signoff configurations: random AXI backpressure, multi-RID interleave,
# RRESP/BRESP random injection (bounded-retry recovery), and the
# permanent-error fatal wedge.  All seeded deterministic.
# -----------------------------------------------------------------------
$(BUILD)/tb_axi_stress.vvp: $(ROOT)/port/tb/tb_axi_stress.v \
		$(ROOT)/port/rtl/t1_l2mem_axi_ch.v $(ROOT)/port/rtl/t1_axi_line_master.v \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/lib/m1/m1.behV
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 \
		-o $@ port/tb/tb_axi_stress.v port/rtl/t1_l2mem_axi_ch.v \
		port/rtl/t1_axi_line_master.v port/env/axi_sram_model.v \
		lib/m1/m1.behV

axi-stress-unit: $(BUILD)/tb_axi_stress.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_stress.vvp > $(BUILD)/axi_stress_unit.log 2>&1 || \
		{ cat $(BUILD)/axi_stress_unit.log; exit 1; }
	@grep -q "TB_AXI_STRESS PASS" $(BUILD)/axi_stress_unit.log || \
		{ cat $(BUILD)/axi_stress_unit.log; exit 1; }
	@tail -4 $(BUILD)/axi_stress_unit.log

axi-stress-configs: $(BUILD)/tb_axi_stress.vvp
	@echo "== axi-stress: interleave =="
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_stress.vvp +seed=11 +axi_seed=99 +axi_interleave > $(BUILD)/axi_stress_interleave.log 2>&1 || \
		{ cat $(BUILD)/axi_stress_interleave.log; exit 1; }
	@grep -q "TB_AXI_STRESS PASS" $(BUILD)/axi_stress_interleave.log || \
		{ cat $(BUILD)/axi_stress_interleave.log; exit 1; }
	@tail -3 $(BUILD)/axi_stress_interleave.log
	@echo "== axi-stress: heavy backpressure (all stalls 40) =="
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_stress.vvp +seed=7 +axi_seed=7 \
		+axi_ar_stall=40 +axi_r_stall=40 +axi_aw_stall=40 +axi_w_stall=40 +axi_b_stall=40 > $(BUILD)/axi_stress_stall40.log 2>&1 || \
		{ cat $(BUILD)/axi_stress_stall40.log; exit 1; }
	@grep -q "TB_AXI_STRESS PASS" $(BUILD)/axi_stress_stall40.log || \
		{ cat $(BUILD)/axi_stress_stall40.log; exit 1; }
	@tail -3 $(BUILD)/axi_stress_stall40.log
	@echo "== axi-stress: mixed (stalls 25, rerr/werr 10, interleave) =="
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_stress.vvp +seed=42 +axi_seed=42 \
		+axi_ar_stall=25 +axi_r_stall=25 +axi_aw_stall=25 +axi_w_stall=25 +axi_b_stall=25 \
		+axi_rerr_pct=10 +axi_werr_pct=10 +axi_interleave +allow_fatal > $(BUILD)/axi_stress_mixed.log 2>&1 || \
		{ cat $(BUILD)/axi_stress_mixed.log; exit 1; }
	@grep -q "TB_AXI_STRESS PASS" $(BUILD)/axi_stress_mixed.log || \
		{ cat $(BUILD)/axi_stress_mixed.log; exit 1; }
	@tail -3 $(BUILD)/axi_stress_mixed.log
	@echo "== axi-stress: permanent write error (werr 100, fatal wedge expected) =="
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_stress.vvp +seed=5 +axi_seed=5 \
		+axi_werr_pct=100 +expect_fatal > $(BUILD)/axi_stress_fatal.log 2>&1 || \
		{ cat $(BUILD)/axi_stress_fatal.log; exit 1; }
	@grep -q "TB_AXI_STRESS PASS-FATAL" $(BUILD)/axi_stress_fatal.log || \
		{ cat $(BUILD)/axi_stress_fatal.log; echo "axi-stress-configs FAIL: fatal config did not PASS-FATAL"; exit 1; }
	@tail -3 $(BUILD)/axi_stress_fatal.log
	@echo "AXI-STRESS-CONFIGS PASS"

# -----------------------------------------------------------------------
# R3-P1-1: directed saturation unit test for the protocol responder
# (port/env/tb_lsu_protocol.v).  Plays the CCX side at the pins: burst
# captures with TX grants withheld drive the response FIFO to exactly
# 8/8, pcx_stall is checked HIGH across 12+ cycles at the credit
# boundary, then a grant-on drain must empty the FIFO with the census
# intact (captured == tx == granted).  A second burst plus one extra
# packet fires each tripwire EXACTLY once (unsupported rq, fifo full,
# unexpected grant) - none of them has ever fired in a system run, so
# this is the only place they are proven live.  Compiles
# tb_lsu_protocol.v with -DPROTO_UNIT_TB: local boot-image shadow
# arrays instead of the cmp_top.* XMRs, +proto_probe section compiled
# out.  The full-chip build never defines the macro, so the shipped
# netlist is unchanged.
# -----------------------------------------------------------------------
$(BUILD)/tb_proto_unit.vvp: $(ROOT)/port/tb/tb_proto_unit.v \
		$(ROOT)/port/env/tb_lsu_protocol.v
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_proto_unit -DPROTO_UNIT_TB \
		-o $@ port/tb/tb_proto_unit.v port/env/tb_lsu_protocol.v

$(BUILD)/tb_proto_dual.vvp: $(ROOT)/port/tb/tb_proto_dual.v \
		$(ROOT)/port/env/tb_lsu_protocol.v
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_proto_dual -DPROTO_UNIT_TB -DRTL_SPARC1 \
		-o $@ port/tb/tb_proto_dual.v port/env/tb_lsu_protocol.v

proto-unit-dual: $(BUILD)/tb_proto_dual.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_proto_dual.vvp > $(BUILD)/proto_dual.log 2>&1 || \
		{ cat $(BUILD)/proto_dual.log; exit 1; }
	@grep -q "PROTO DUAL TB PASS" $(BUILD)/proto_dual.log || \
		{ cat $(BUILD)/proto_dual.log; exit 1; }
	@echo "PROTO-UNIT-DUAL PASS (cpuid echo + dual-destination matrix)"

proto-unit: $(BUILD)/tb_proto_unit.vvp proto-unit-dual
	cd $(ROOT) && $(VVP) $(BUILD)/tb_proto_unit.vvp > $(BUILD)/proto_unit.log 2>&1 || \
		{ cat $(BUILD)/proto_unit.log; exit 1; }
	@grep -q "PROTO TB PASS" $(BUILD)/proto_unit.log || \
		{ cat $(BUILD)/proto_unit.log; exit 1; }
	@test $$(grep -c 'ERROR fifo full' $(BUILD)/proto_unit.log) -eq 1 || \
		{ echo "proto-unit: fifo-full tripwire must fire exactly once"; \
		  cat $(BUILD)/proto_unit.log; exit 1; }
	@test $$(grep -c 'ERROR unexpected grant' $(BUILD)/proto_unit.log) -eq 1 || \
		{ echo "proto-unit: unexpected-grant tripwire must fire exactly once"; \
		  cat $(BUILD)/proto_unit.log; exit 1; }
	@test $$(grep -c 'ERROR unsupported' $(BUILD)/proto_unit.log) -eq 1 || \
		{ echo "proto-unit: unsupported-rq tripwire must fire exactly once"; \
		  cat $(BUILD)/proto_unit.log; exit 1; }
	@grep "\[TBPROTO\] COVERAGE" $(BUILD)/proto_unit.log
	@tail -2 $(BUILD)/proto_unit.log

# ---------------------------------------------------------------
# Regression suites.  Every target greps for its own PASS marker and fails
# loudly, so a green regression means the check ran - not that nothing
# complained.  Split by what a change can break:
#
#   make regress-core    architecture smoke, no memory image   (~minutes)
#   make regress-memif   L2 memory interface: model unit test + full-chip
#                        image runs through the real L2, protocol
#                        responder (R2 item 4: +tb_lsu_protocol is the
#                        cmp-diag default now)
#   make regress-memif-legacy  the same memif diags with the frozen
#                        legacy responder (CMP_MODE=legacy): the
#                        original DDR/JBus/SJM boot comparison
#   make regress-store   LSU store-buffer diags through the P0-1/P0-2
#                        protocol responder
#   make regress-store-negative  negative runner: st_badchk must DIAG FAIL
#                        and the runner must catch the verdict
#   make regress-ccx     CCX/PCX arbitration: protocol responder plain,
#                        +proto_tx_stall backpressure, 4-thread, legacy
#                        twin, SCB census cross-check
#   make regress-modern  the modern CMP profile: core + memif + store +
#                        store-negative + ccx
#   make regress-legacy  frozen legacy responder comparison (memif diags
#                        in CMP_MODE=legacy)
#   make regress-cmp     full-chip integration smoke (DDR + SJM)
#   make regress-axi     reserved: exits non-zero until an AXI4 backend exists
#   make regress-system  reserved: exits non-zero until the
#                        reset/FPU/MMU/SMP/boot profile is assembled
#   make regress-all     core + memif + store + ccx + cmp
#   make regress         alias for regress-all
# ---------------------------------------------------------------
ifeq ($(FPU),1)
regress-core: smoke smoke-verilator diag-smoke fpu-unit l2mem-unit
	@echo "REGRESSION PASS (core: smoke x2 simulators + multi-thread diag + FPU unit + L2 model unit)"
else
regress-core: smoke smoke-verilator diag-smoke l2mem-unit
	@echo "REGRESSION PASS (core: smoke x2 simulators + multi-thread diag + L2 model unit)"
endif

regress-cmp: cmp-env-run
	@echo "REGRESSION PASS (cmp: full chip + DDR + SJM 4/5 + POR)"

# R2 item 4: memif now runs the protocol responder (the cmp-diag
# default).  mem_img/mem_line stay OUT of the modern profile until it
# owns the diag set.  R6 moved them INTO the legacy profile: their
# default-mode wedge (the four-cycle forced-ST_ACK hold delivered four
# duplicate DFQ acks for one store) is closed this round, and they are
# the only consecutive-IO-store firmware - the legacy responder's
# ST_ACK path has no other coverage (see DIAG_STATUS.md R6).
regress-memif: l2mem-unit \
		$(BUILD)/diag/mem_dump/mem_dump.mem \
		$(BUILD)/diag/mem_evict/mem_evict.mem \
		$(BUILD)/diag/mem_evict_mb/mem_evict_mb.mem \
		$(BUILD)/diag/mem_pat/mem_pat.mem \
		$(BUILD)/diag/ifill_l2/ifill_l2.mem \
		$(BUILD)/diag/atomic_l2/atomic_l2.mem \
		$(BUILD)/diag/mmu_xlate/mmu_xlate.mem \
		$(BUILD)/diag/mmu_wprot/mmu_wprot.mem \
		$(BUILD)/diag/mmu_nfo/mmu_nfo.mem \
		$(BUILD)/diag/mmu_priv/mmu_priv.mem \
		$(BUILD)/diag/mmu_pagesz/mmu_pagesz.mem \
		$(BUILD)/diag/mmu_ctx/mmu_ctx.mem \
		$(BUILD)/diag/mmu_pgszill/mmu_pgszill.mem \
		$(BUILD)/diag/mmu_lock/mmu_lock.mem \
		$(BUILD)/diag/mmu_smt/mmu_smt.mem \
		$(BUILD)/diag/mmu_ra/mmu_ra.mem \
		$(BUILD)/diag/mmu_pid/mmu_pid.mem
	@mkdir -p $(REGRESS_C1)
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_dump/mem_dump.mem \
		CMP_LOG=$(REGRESS_C1)/mem_dump.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1200
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_evict/mem_evict.mem \
		CMP_LOG=$(REGRESS_C1)/mem_evict.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_evict_mb/mem_evict_mb.mem \
		CMP_LOG=$(REGRESS_C1)/mem_evict_mb.log \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=3600
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_pat/mem_pat.mem \
		CMP_LOG=$(REGRESS_C1)/mem_pat.log \
		CMP_MAXCYCLE=40000 CMP_TIMEOUT=2700
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/ifill_l2/ifill_l2.mem \
		CMP_LOG=$(REGRESS_C1)/ifill_l2.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/atomic_l2/atomic_l2.mem \
		CMP_LOG=$(REGRESS_C1)/atomic_l2.log \
		CMP_MAXCYCLE=40000 CMP_TIMEOUT=2400
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_xlate/mmu_xlate.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_xlate.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1600
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_wprot/mmu_wprot.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_wprot.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_nfo/mmu_nfo.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_nfo.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_priv/mmu_priv.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_priv.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_pagesz/mmu_pagesz.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_pagesz.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_ctx/mmu_ctx.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_ctx.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_pgszill/mmu_pgszill.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_pgszill.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_lock/mmu_lock.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_lock.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_smt/mmu_smt.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_smt.log \
		CMP_THREADS=4 CMP_MAXCYCLE=52000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_ra/mmu_ra.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_ra.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_pid/mmu_pid.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_pid.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800
	@echo "REGRESSION PASS (memif: L2 model unit + mem_dump + mem_evict + mem_pat + ifill_l2 + atomic_l2 + mmu_xlate + mmu_wprot + mmu_nfo + mmu_priv + mmu_pagesz + mmu_ctx + mmu_pgszill + mmu_lock + mmu_smt + mmu_ra + mmu_pid through the real L2, protocol responder)"

# Frozen-legacy twin of regress-memif (R2 item 4): the same diags with
# CMP_MODE=legacy keep the original force-based boot responder exercised
# and comparable - drift between the two modes is caught by the ccx SCB
# census cross-check.  R6 adds mem_img/mem_line (legacy-only until the
# modern profile owns the diag set): the only consecutive-IO-store
# firmware, pinning the fixed one-cycle ST_ACK presentation.  R7 adds
# ifill_l2: its cached fills bypass both responders by design, but the
# diag keeps the legacy boot/IO ifill path exercised at its boundaries.
regress-memif-legacy: l2mem-unit \
		$(BUILD)/diag/mem_img/mem_img.mem \
		$(BUILD)/diag/mem_line/mem_line.mem \
		$(BUILD)/diag/mem_dump/mem_dump.mem \
		$(BUILD)/diag/mem_evict/mem_evict.mem \
		$(BUILD)/diag/mem_evict_mb/mem_evict_mb.mem \
		$(BUILD)/diag/mem_pat/mem_pat.mem \
		$(BUILD)/diag/ifill_l2/ifill_l2.mem \
		$(BUILD)/diag/atomic_l2/atomic_l2.mem \
		$(BUILD)/diag/mmu_xlate/mmu_xlate.mem \
		$(BUILD)/diag/mmu_wprot/mmu_wprot.mem \
		$(BUILD)/diag/mmu_nfo/mmu_nfo.mem \
		$(BUILD)/diag/mmu_priv/mmu_priv.mem \
		$(BUILD)/diag/mmu_pagesz/mmu_pagesz.mem \
		$(BUILD)/diag/mmu_ctx/mmu_ctx.mem \
		$(BUILD)/diag/mmu_pgszill/mmu_pgszill.mem \
		$(BUILD)/diag/mmu_lock/mmu_lock.mem \
		$(BUILD)/diag/mmu_smt/mmu_smt.mem \
		$(BUILD)/diag/mmu_ra/mmu_ra.mem \
		$(BUILD)/diag/mmu_pid/mmu_pid.mem
	@mkdir -p $(REGRESS_C1)
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_img/mem_img.mem \
		CMP_LOG=$(REGRESS_C1)/mem_img_legacy.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1200 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_line/mem_line.mem \
		CMP_LOG=$(REGRESS_C1)/mem_line_legacy.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1200 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_dump/mem_dump.mem \
		CMP_LOG=$(REGRESS_C1)/mem_dump_legacy.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1200 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_evict/mem_evict.mem \
		CMP_LOG=$(REGRESS_C1)/mem_evict_legacy.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_evict_mb/mem_evict_mb.mem \
		CMP_LOG=$(REGRESS_C1)/mem_evict_mb_legacy.log \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=3600 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_pat/mem_pat.mem \
		CMP_LOG=$(REGRESS_C1)/mem_pat_legacy.log \
		CMP_MAXCYCLE=40000 CMP_TIMEOUT=2700 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/ifill_l2/ifill_l2.mem \
		CMP_LOG=$(REGRESS_C1)/ifill_l2_legacy.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/atomic_l2/atomic_l2.mem \
		CMP_LOG=$(REGRESS_C1)/atomic_l2_legacy.log \
		CMP_MAXCYCLE=40000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_xlate/mmu_xlate.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_xlate_legacy.log \
		CMP_MAXCYCLE=32000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_wprot/mmu_wprot.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_wprot_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_nfo/mmu_nfo.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_nfo_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_priv/mmu_priv.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_priv_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_pagesz/mmu_pagesz.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_pagesz_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_ctx/mmu_ctx.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_ctx_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_pgszill/mmu_pgszill.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_pgszill_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_lock/mmu_lock.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_lock_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_smt/mmu_smt.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_smt_legacy.log \
		CMP_THREADS=4 CMP_MAXCYCLE=52000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_ra/mmu_ra.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_ra_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mmu_pid/mmu_pid.mem \
		CMP_LOG=$(REGRESS_C1)/mmu_pid_legacy.log \
		CMP_MAXCYCLE=28000 CMP_TIMEOUT=1800 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (memif-legacy: mem_img + mem_line + mem_dump + mem_evict + mem_pat + ifill_l2 + atomic_l2 + mmu_xlate + mmu_wprot + mmu_nfo + mmu_priv + mmu_pagesz + mmu_ctx + mmu_pgszill + mmu_lock + mmu_smt + mmu_ra + mmu_pid through the frozen legacy responder)"

regress-modern: regress-core regress-memif regress-store regress-store-negative regress-ccx
	@echo "REGRESSION PASS (modern: core + protocol-mode memif + store + store-negative + ccx)"

# The original DDR/JBus/SJM comparison: the frozen legacy responder on
# the same bench.  The full DDR+SJM integration smoke stays regress-cmp
# (independently known-red, DIAG_STATUS item 5) and is NOT part of this
# profile.
regress-legacy: regress-memif-legacy
	@echo "REGRESSION PASS (legacy: frozen legacy responder comparison)"

# ---------------------------------------------------------------------------
# 6.2 layered regression profiles.  Every composite is assembled ONLY from
# lanes that already exist above; the layer discipline is cost-based:
#   unit      - minutes, no cmp-diag at all
#   directed  - one focused integration concern per profile
#   system    - the full directed integration sweep (both memory modes)
# regress-mmu / regress-smp / regress-core / regress-memory are the
# named directed profiles from the TODO; -legacy twins run the same
# lanes through the frozen legacy responder.
# ---------------------------------------------------------------------------
.PHONY: regress-unit regress-mmu regress-mmu-legacy \
	regress-system regress-system-legacy regress-legacy-profile \
	regress-generator
# Round 35: include the round-29 SRAM auto-diff + committed-golden lane
# and the round-30 AXI memory stress lanes in the unit profile.
regress-unit: fpu-unit l2mem-unit proto-unit dimm-unit \
		axi-l2mem-unit axi-mem-store-unit axi-mem-store-overflow axi-mem-contract-neg \
		axi-stress-unit axi-stress-configs sram-autodiff \
		uart-cdc-unit axi-ecc-policy-unit frf-full-unit frf-post-synth-unit \
		tsb-walker-unit tsb-tlu-bridge-unit tsb-pcx-unit tsb-tlu-unit-unit \
		tsb-ps1-ecc-unit tsb-tlb-fill-unit tsb-tlb-fill-fpga-unit
	@echo "REGRESSION PASS (unit: fpu+l2mem+proto+dimm+axi-l2mem+axi-mem-store+axi-stress+sram-autodiff+uart-cdc+axi-ecc-policy+frf-full+frf-post-synth+tsb+tlu)"

regress-mmu: regress-shoot
	@echo "REGRESSION PASS (mmu directed: shoot proto)"
regress-mmu-legacy: regress-shoot-legacy
	@echo "REGRESSION PASS (mmu directed: shoot legacy)"

regress-smp: regress-smp-xcore regress-smp52 regress-smp53
	@echo "REGRESSION PASS (smp directed: xcore+5.2+5.3 proto)"
regress-smp-legacy: regress-smp-xcore-legacy regress-smp52-legacy regress-smp53-legacy
	@echo "REGRESSION PASS (smp directed: xcore+5.2+5.3 legacy)"

# regress-system: the full directed integration sweep.  MMU shootdowns,
# dual-core SMP coherence/litmus traffic, interrupts+IPI, RAS error
# injection, and the FP-on-CMP battery, all on the protocol responder;
# the -legacy twin repeats it against the frozen legacy responder.
regress-system: regress-mmu regress-smp regress-ipi regress-intr regress-ras regress-fp54
	@echo "REGRESSION PASS (system: mmu+smp+ipi+intr+ras+fp54 proto)"
regress-system-legacy: regress-mmu-legacy regress-smp-legacy regress-ipi-legacy regress-intr-legacy regress-ras-legacy regress-fp54-legacy
	@echo "REGRESSION PASS (system: mmu+smp+ipi+intr+ras+fp54 legacy)"

# regress-axi: rounds 12-14 bring-up of the AXI4 memory backend (AXI_DRAM=1)
# is complete and the system sweep is green against it.  These targets re-run
# the system sweep (proto and legacy responders) with AXI_DRAM=1 and logs
# segregated into regress-axi/ so default-memory regression logs are never
# clobbered.
regress-axi:
	@$(MAKE) -C $(ROOT)/port regress-system AXI_DRAM=1 \
		REGRESS_C1=$(BUILD)/regress-axi REGRESS_C2=$(SMPBUILD)/regress-axi
	@echo "REGRESSION PASS (axi: system sweep proto on the AXI memory backend)"

regress-axi-legacy:
	@$(MAKE) -C $(ROOT)/port regress-system-legacy AXI_DRAM=1 \
		REGRESS_C1=$(BUILD)/regress-axi REGRESS_C2=$(SMPBUILD)/regress-axi
	@echo "REGRESSION PASS (axi: system sweep legacy on the AXI memory backend)"

# Round-30 memory-path stress signoff lanes (review item A.3):
# unit-level constrained-random + oracle coverage is axi-stress-unit /
# axi-stress-configs; these are the SYSTEM-level lanes through the real
# L2.  mem_evict is the writeback vehicle (16 dirty evictions per run):
#   1. random AXI backpressure: all five stall knobs at 30 - the memory
#      system must deliver correct data under stall, DIAG PASS required;
#   2. random transient BRESP/RRESP injection: werr 20/rerr 10 - bounded
#      retry must recover every write, DIAG PASS required, and the
#      MEMRETRY instrument must show nonzero counts (proof the retry
#      path was actually exercised, not vacuously green);
#   3. permanent write error: werr 100 - bounded retry exhausts, the
#      fatal wedge must fire the exported error interface and the
#      machine must NOT pass (cmp-diag-memfatal harness semantics).
regress-axi-stress: $(BUILD)/cmp_top_env.vvp $(BUILD)/diag/mem_evict/mem_evict.mem \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi $(ROOT)/port/pli/dispmon.vpi
	@mkdir -p $(BUILD)/regress-axi-stress
	@echo "== axi-stress 1/3: mem_evict under random AXI backpressure =="
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_evict/mem_evict.mem \
		CMP_LOG=$(BUILD)/regress-axi-stress/mem_evict_stall30.log \
		CMP_MAXCYCLE=40000 CMP_TIMEOUT=2700 \
		EXTRA_PLUSARGS='+axi_seed=11 +axi_ar_stall=30 +axi_r_stall=30 +axi_aw_stall=30 +axi_w_stall=30 +axi_b_stall=30'
	@echo "== axi-stress 2/3: mem_evict under transient BRESP/RRESP injection (retry recovery) =="
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_evict/mem_evict.mem \
		CMP_LOG=$(BUILD)/regress-axi-stress/mem_evict_werr20.log \
		CMP_MAXCYCLE=40000 CMP_TIMEOUT=2700 \
		EXTRA_PLUSARGS='+axi_seed=23 +axi_werr_pct=20 +axi_rerr_pct=10'
	@grep -q "MEMRETRY ch=" $(BUILD)/regress-axi-stress/mem_evict_werr20.log || \
		{ echo "AXI-STRESS FAIL: no MEMRETRY lines - retry path not exercised, lane vacuous"; exit 1; }
	@echo "   retry recovery exercised: $$(grep 'MEMRETRY ch=' $(BUILD)/regress-axi-stress/mem_evict_werr20.log | tr '\n' ' ')"
	@echo "== axi-stress 3/3: mem_evict under permanent write error (fatal wedge) =="
	@$(MAKE) -C $(ROOT)/port cmp-diag-memfatal \
		CMP_MEM=$(BUILD)/diag/mem_evict/mem_evict.mem \
		CMP_LOG=$(BUILD)/regress-axi-stress/mem_evict_werr100.log \
		CMP_MAXCYCLE=20000 CMP_TIMEOUT=1800 \
		EXTRA_PLUSARGS='+axi_seed=5 +axi_werr_pct=100'
	@echo "REGRESSION PASS (axi-stress: backpressure + retry recovery + fatal wedge, system level)"

# 6.1/6.2 generator profile: compile the cmp environment for every legal
# (CORES, SMT, FPU) combination and let check_elab.py verify the ACTUAL
# elaborated instance counts in each netlist.  Expensive (12 parallel
# env compiles, tens of minutes wall even with nproc scaling) - this is
# a generator-change gate, not a per-change lane.
regress-generator:
	@$(ROOT)/port/scripts/gen_matrix.sh
	@echo "REGRESSION PASS (generator: 12-cell config matrix elaborate)"

# ---------------------------------------------------------------
# LSU store-buffer regression (P0-1/P0-2).  Every st_* diag runs through
# the protocol responder (the cmp-diag default since R2 item 4), so its
# instruction fetch AND its stores cross the real CCX arbitration, the
# credit-based PCX backpressure and the grant-based capture.  A
# CMP_MODE=legacy run would leave the protocol responder inert (P0-2
# split) and only re-prove the frozen legacy path.
# ---------------------------------------------------------------
ST_DIAGS := st_cold st_warm st_same8 st_same16 st_same64 st_diff64 \
	st_gap st_mix st_sync st_load

regress-store: $(BUILD)/cmp_top_env.vvp \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi \
		$(foreach s,$(ST_DIAGS),$(BUILD)/diag/$(s)/$(s).mem)
	@mkdir -p $(REGRESS_C1)
	@for s in $(ST_DIAGS); do \
		$(MAKE) -C $(ROOT)/port cmp-diag \
			CMP_MEM=$(BUILD)/diag/$$s/$$s.mem \
			CMP_LOG=$(REGRESS_C1)/$$s.log \
			CMP_MAXCYCLE=60000 CMP_TIMEOUT=2700 || \
			{ echo "REGRESS-STORE FAIL: $$s (log $(REGRESS_C1)/$$s.log)"; exit 1; }; \
	done
	@echo "REGRESSION PASS (store: $(words $(ST_DIAGS)) st_* diags through the protocol responder)"

# Negative twin: st_badchk stores two words, loads back the first and
# compares against the second, so the compare can only pass if the store
# buffer lost a store.  It must DIAG FAIL and the runner must catch it.
regress-store-negative: $(BUILD)/cmp_top_env.vvp \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi \
		$(BUILD)/diag/st_badchk/st_badchk.mem
	@mkdir -p $(REGRESS_C1)
	@$(MAKE) -C $(ROOT)/port cmp-diag-neg \
		CMP_MEM=$(BUILD)/diag/st_badchk/st_badchk.mem \
		CMP_LOG=$(REGRESS_C1)/st_badchk_neg.log \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=2700
	@echo "REGRESSION PASS (store-negative: st_badchk DIAG FAIL caught by the runner)"

# ---------------------------------------------------------------
# CCX/PCX arbitration regression (P0-1/P0-2, R3 acceptance closure):
#   (a) proto-unit - directed responder saturation: response FIFO to
#       exactly 8/8, pcx_stall held high at the credit boundary, drain
#       census, and every tripwire fired exactly once (the only place
#       they fire - no system run has ever hit one)
#   (b) mem_2st through the protocol responder (cmp-diag default), plain
#       - continuous PCX requests arbitrated against the L2 by the real CCX
#   (c) mem_2st +proto_tx_stall=8 - a slow IOB fills the response FIFO;
#       the P0-1 credit backpressure must hold the PCX grants without
#       losing a request ("fifo full" / "unexpected grant" are errors)
#   (d) mt_mem, 4 threads, protocol responder - concurrent PCX requesters
#   (e) mt_uncached, 4 threads, plain and +proto_tx_stall=8 - concurrent
#       uncached IOB loads, the only system traffic that can stack the
#       responder FIFO past the latency-bound single request; backpressure
#       coverage re-measured in DIAG_STATUS.md
#   (f) mem_2st CMP_MODE=legacy - the frozen legacy responder must stay
#       green
#   (g) mt_litmus CMP_MODE=legacy - 4-thread CAS contention through the
#       legacy responder; the R9 injection transit shadow (cmp_top_env.v)
#       is what makes this leg green at all, and it must stay green
#   (h) SCB census cross-check - (b) and (f) must agree: the P0-2
#       observation/responder split must not change what the bench records
# ---------------------------------------------------------------
regress-ccx: l2mem-unit proto-unit \
		$(BUILD)/diag/mem_2st/mem_2st.mem \
		$(BUILD)/diag/mt_mem/mt_mem.mem \
		$(BUILD)/diag/mt_uncached/mt_uncached.mem \
		$(BUILD)/diag/mt_litmus/mt_litmus.mem
	@mkdir -p $(REGRESS_C1)
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_2st/mem_2st.mem \
		CMP_LOG=$(REGRESS_C1)/mem_2st_proto.log \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=2700
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_2st/mem_2st.mem \
		CMP_LOG=$(REGRESS_C1)/mem_2st_txstall.log \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=2700 \
		EXTRA_PLUSARGS=+proto_tx_stall=8
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mt_mem/mt_mem.mem \
		CMP_LOG=$(REGRESS_C1)/mt_mem_proto.log \
		CMP_THREADS=4 \
		CMP_MAXCYCLE=120000 CMP_TIMEOUT=3600
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mt_litmus/mt_litmus.mem \
		CMP_LOG=$(REGRESS_C1)/mt_litmus_proto.log \
		CMP_THREADS=4 \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=2700
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mt_uncached/mt_uncached.mem \
		CMP_LOG=$(REGRESS_C1)/mt_uncached_proto.log \
		CMP_THREADS=4 \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=2700
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mt_uncached/mt_uncached.mem \
		CMP_LOG=$(REGRESS_C1)/mt_uncached_txstall.log \
		CMP_THREADS=4 \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=2700 \
		EXTRA_PLUSARGS=+proto_tx_stall=8
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mem_2st/mem_2st.mem \
		CMP_LOG=$(REGRESS_C1)/mem_2st_legacy.log \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=2700 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/mt_litmus/mt_litmus.mem \
		CMP_LOG=$(REGRESS_C1)/mt_litmus_legacy.log \
		CMP_THREADS=4 \
		CMP_MAXCYCLE=60000 CMP_TIMEOUT=5400 \
		CMP_MODE=legacy
	@grep -h "SCB SUMMARY" $(REGRESS_C1)/mem_2st_proto.log \
		$(REGRESS_C1)/mem_2st_legacy.log
	@if [ "$$(grep -h 'SCB SUMMARY' $(REGRESS_C1)/mem_2st_proto.log | sed 's/.*SUMMARY //')" != \
	      "$$(grep -h 'SCB SUMMARY' $(REGRESS_C1)/mem_2st_legacy.log | sed 's/.*SUMMARY //')" ]; then \
		echo "REGRESS-CCX FAIL: SCB SUMMARY differs between protocol and legacy modes"; exit 1; fi
	@echo "REGRESSION PASS (ccx: proto-unit saturation + proto + tx-stall + mt_mem + mt_litmus + uncached-mt x2 + legacy mem_2st + legacy mt_litmus, SCB census cross-checked)"

regress-all: regress-core regress-memif regress-store regress-store-negative regress-ccx regress-cmp
	@echo "REGRESSION PASS (all)"

# ---------------------------------------------------------------------------
# R11 regress-smp: dual-core coherence lane.  Runs in the SEPARATE -c2 build
# tree (BUILD_ID suffix, see the CORES knob): the sparc1-compiled netlist can
# never perturb the frozen single-core baselines.  8 threads = 2 cores x 4;
# smp_xcore uses global thread ids 0 (writer, core0) and 4 (observer, core1).
# ---------------------------------------------------------------------------
SMPBUILD := $(ROOT)/port/build/$(TOP)-smt$(SMT)-fpu$(FPU)-c2
REGRESS_C1 ?= $(BUILD)/regress
REGRESS_C2 ?= $(SMPBUILD)/regress

.PHONY: regress-smp-xcore regress-smp-xcore-legacy regress-shoot regress-shoot-legacy
regress-smp-xcore: $(BUILD)/diag/smp_xcore/smp_xcore.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_xcore/smp_xcore.mem \
		CMP_LOG=$(REGRESS_C2)/smp_xcore.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@echo "REGRESSION PASS (smp: dual-core coherence proto)"

regress-smp-xcore-legacy: $(BUILD)/diag/smp_xcore/smp_xcore.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_xcore/smp_xcore.mem \
		CMP_LOG=$(REGRESS_C2)/smp_xcore_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (smp: dual-core coherence legacy)"

# P0-1 acceptance lane: cacheable store bursts + membar ordering +
# load-back compare on BOTH cores against disjoint DRAM lines - the
# flow whose CPX ST_ACKs must echo the requesting cpuid.
regress-st-xcore: $(BUILD)/diag/st_xcore/st_xcore.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/st_xcore/st_xcore.mem \
		CMP_LOG=$(REGRESS_C2)/st_xcore.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@echo "REGRESSION PASS (st-xcore: per-core ST_ACK cpuid acceptance proto)"

regress-st-xcore-legacy: $(BUILD)/diag/st_xcore/st_xcore.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/st_xcore/st_xcore.mem \
		CMP_LOG=$(REGRESS_C2)/st_xcore_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (st-xcore: per-core ST_ACK cpuid acceptance legacy)"

# TODO P0-1b reproducer (NOT part of regress-all, currently red by a
# pre-existing sim-only artifact): io-routed store+load traffic.
regress-mmio-xcore: $(BUILD)/diag/mmio_xcore/mmio_xcore.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/mmio_xcore/mmio_xcore.mem \
		CMP_LOG=$(REGRESS_C2)/mmio_xcore.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@echo "REGRESSION PASS (mmio-xcore: io-routed per-core store/load proto)"

regress-mmio-xcore-legacy: $(BUILD)/diag/mmio_xcore/mmio_xcore.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/mmio_xcore/mmio_xcore.mem \
		CMP_LOG=$(REGRESS_C2)/mmio_xcore_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (mmio-xcore: io-routed per-core store/load legacy)"
regress-mmio-sub: $(BUILD)/diag/mmio_sub/mmio_sub.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/mmio_sub/mmio_sub.mem \
		CMP_LOG=$(REGRESS_C2)/mmio_sub.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@echo "REGRESSION PASS (mmio-sub: io shadow subword store semantics proto)"
regress-mmio-sub-legacy: $(BUILD)/diag/mmio_sub/mmio_sub.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/mmio_sub/mmio_sub.mem \
		CMP_LOG=$(REGRESS_C2)/mmio_sub_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (mmio-sub: io shadow subword store semantics legacy)"
# R12/validation-5.1-round-4: cross-core TLB shootdown sequence lane.
# mmu_shoot proves the software-emulation transport chain end to end:
# stale translation observed on the sharer, INDR IPI delivery core0 ->
# core1 (tt 0x60), handler demap + INVR ack, post-shootdown miss on the
# master, refilled NEW translation with exact data.  8 threads (2 cores
# x 4); the diag uses global tid 0 (master) and 4 (core1 sharer).
regress-shoot: $(BUILD)/diag/mmu_shoot/mmu_shoot.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/mmu_shoot/mmu_shoot.mem \
		CMP_LOG=$(REGRESS_C2)/mmu_shoot.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@echo "REGRESSION PASS (shoot: cross-core TLB shootdown sequence proto)"

regress-shoot-legacy: $(BUILD)/diag/mmu_shoot/mmu_shoot.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/mmu_shoot/mmu_shoot.mem \
		CMP_LOG=$(REGRESS_C2)/mmu_shoot_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (shoot: cross-core TLB shootdown sequence legacy)"

# ---------------------------------------------------------------------------
# R13/validation-5.2: SMP coherence traffic lanes.  Five diags probing the
# real back-invalidation machinery end to end (see DIAG_STATUS.md round 7):
#   smp_stinv    - store-ack multicast invalidates a sharer's D$ copy
#   smp_invgran  - invalidation granularity is victim-exact
#   smp_crossmod - ST_ACK ICV invalidation: cross-core code patch visible
#   smp_evictinv - L2 eviction EVICT_REQ invalidates sharers' copies
#   smp_wrwr     - write-write serialization: converged final value
# All run 8 threads (2 cores x 4), global tids 0/4.  CMP_MAXCYCLE=60000 is
# budget only; every diag exits on verdict.
# ---------------------------------------------------------------------------
.PHONY: regress-smp52 regress-smp52-legacy

regress-smp52: $(BUILD)/diag/smp_stinv/smp_stinv.mem \
		$(BUILD)/diag/smp_invgran/smp_invgran.mem \
		$(BUILD)/diag/smp_crossmod/smp_crossmod.mem \
		$(BUILD)/diag/smp_evictinv/smp_evictinv.mem \
		$(BUILD)/diag/smp_wrwr/smp_wrwr.mem
	@mkdir -p $(REGRESS_C2)
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_stinv/smp_stinv.mem \
		CMP_LOG=$(REGRESS_C2)/smp_stinv.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_invgran/smp_invgran.mem \
		CMP_LOG=$(REGRESS_C2)/smp_invgran.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_crossmod/smp_crossmod.mem \
		CMP_LOG=$(REGRESS_C2)/smp_crossmod.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_evictinv/smp_evictinv.mem \
		CMP_LOG=$(REGRESS_C2)/smp_evictinv.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_wrwr/smp_wrwr.mem \
		CMP_LOG=$(REGRESS_C2)/smp_wrwr.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@echo "REGRESSION PASS (smp52: stinv+invgran+crossmod+evictinv+wrwr proto)"

regress-smp52-legacy: $(BUILD)/diag/smp_stinv/smp_stinv.mem \
		$(BUILD)/diag/smp_invgran/smp_invgran.mem \
		$(BUILD)/diag/smp_crossmod/smp_crossmod.mem \
		$(BUILD)/diag/smp_evictinv/smp_evictinv.mem \
		$(BUILD)/diag/smp_wrwr/smp_wrwr.mem
	@mkdir -p $(REGRESS_C2)
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_stinv/smp_stinv.mem \
		CMP_LOG=$(REGRESS_C2)/smp_stinv_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_invgran/smp_invgran.mem \
		CMP_LOG=$(REGRESS_C2)/smp_invgran_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_crossmod/smp_crossmod.mem \
		CMP_LOG=$(REGRESS_C2)/smp_crossmod_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_evictinv/smp_evictinv.mem \
		CMP_LOG=$(REGRESS_C2)/smp_evictinv_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_wrwr/smp_wrwr.mem \
		CMP_LOG=$(REGRESS_C2)/smp_wrwr_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (smp52: stinv+invgran+crossmod+evictinv+wrwr legacy)"

# ---------------------------------------------------------------------------
# R14/validation-5.2e+5.3: false sharing, 8-thread CAS storm, TSO litmus.
#   smp_fshare       - 16B-subline concurrent writes, exact final merge
#   smp_casx         - 8-thread casxa fetch-add storm, count exactly 256
#   smp_tso          - store-buffering litmus WITH fence (forbidden
#                      outcome fails the diag) + smp_tso_nomembar
#                      mutation control (sensitivity evidence is the
#                      twin DIVERGENCE, extracted post-pass from the
#                      result matrix - see DIAG_STATUS round 8)
# SMP53_TIMEOUT: smp_casx finishes at ~t=51M (quiet machine ~30-45 min)
# and the 2400 s shell budget already produced two false reds under a
# loaded machine (round 59 and round 62 system lanes, both killed
# mid-run with no error line).  5400 covers the measured worst case
# with margin; the lane is still bounded by CMP_MAXCYCLE=60000.
# ---------------------------------------------------------------------------
SMP53_TIMEOUT ?= 5400
.PHONY: regress-smp53 regress-smp53-legacy

regress-smp53: $(BUILD)/diag/smp_fshare/smp_fshare.mem \
		$(BUILD)/diag/smp_casx/smp_casx.mem \
		$(BUILD)/diag/smp_tso/smp_tso.mem \
		$(BUILD)/diag/smp_tso_nomembar/smp_tso_nomembar.mem
	@mkdir -p $(REGRESS_C2)
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_fshare/smp_fshare.mem \
		CMP_LOG=$(REGRESS_C2)/smp_fshare.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=$(SMP53_TIMEOUT)
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_casx/smp_casx.mem \
		CMP_LOG=$(REGRESS_C2)/smp_casx.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=$(SMP53_TIMEOUT)
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_tso/smp_tso.mem \
		CMP_LOG=$(REGRESS_C2)/smp_tso.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=$(SMP53_TIMEOUT)
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_tso_nomembar/smp_tso_nomembar.mem \
		CMP_LOG=$(REGRESS_C2)/smp_tso_nomembar.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=$(SMP53_TIMEOUT)
	@echo "REGRESSION PASS (smp53: fshare+casx+tso+tso_nomembar proto)"

regress-smp53-legacy: $(BUILD)/diag/smp_fshare/smp_fshare.mem \
		$(BUILD)/diag/smp_casx/smp_casx.mem \
		$(BUILD)/diag/smp_tso/smp_tso.mem \
		$(BUILD)/diag/smp_tso_nomembar/smp_tso_nomembar.mem
	@mkdir -p $(REGRESS_C2)
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_fshare/smp_fshare.mem \
		CMP_LOG=$(REGRESS_C2)/smp_fshare_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=$(SMP53_TIMEOUT) \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_casx/smp_casx.mem \
		CMP_LOG=$(REGRESS_C2)/smp_casx_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=$(SMP53_TIMEOUT) \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_tso/smp_tso.mem \
		CMP_LOG=$(REGRESS_C2)/smp_tso_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=$(SMP53_TIMEOUT) \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/smp_tso_nomembar/smp_tso_nomembar.mem \
		CMP_LOG=$(REGRESS_C2)/smp_tso_nomembar_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=$(SMP53_TIMEOUT) \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (smp53: fshare+casx+tso+tso_nomembar legacy)"

# ---------------------------------------------------------------------------
# R15/validation-5.4: FP on the real CMP path.  fp_cmp is the single-core
# signoff battery (exact arith / rounding modes / specials+FSR flags /
# dependent divide chain); fp_smp_solo is the thread-0-only control of the
# 8-thread concurrency battery (fp_smp itself is OPEN - see DIAG_STATUS
# round 9 - and deliberately NOT in the regression).
# ---------------------------------------------------------------------------
.PHONY: regress-fp54 regress-fp54-legacy
regress-fp54: $(BUILD)/diag/fp_cmp/fp_cmp.mem $(BUILD)/diag/fp_smp_solo/fp_smp_solo.mem
	@mkdir -p $(REGRESS_C2)
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/fp_cmp/fp_cmp.mem \
		CMP_LOG=$(REGRESS_C1)/fp_cmp.log \
		CMP_THREADS=4 CMP_MAXCYCLE=40000 CMP_TIMEOUT=2400
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/fp_smp_solo/fp_smp_solo.mem \
		CMP_LOG=$(REGRESS_C2)/fp_smp_solo.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@echo "REGRESSION PASS (fp54: cmp+smp_solo)"

regress-fp54-legacy: $(BUILD)/diag/fp_cmp/fp_cmp.mem $(BUILD)/diag/fp_smp_solo/fp_smp_solo.mem
	@mkdir -p $(REGRESS_C2)
	@$(MAKE) -C $(ROOT)/port cmp-diag \
		CMP_MEM=$(BUILD)/diag/fp_cmp/fp_cmp.mem \
		CMP_LOG=$(REGRESS_C1)/fp_cmp_legacy.log \
		CMP_THREADS=4 CMP_MAXCYCLE=40000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/fp_smp_solo/fp_smp_solo.mem \
		CMP_LOG=$(REGRESS_C2)/fp_smp_solo_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (fp54: cmp+smp_solo legacy)"

# P0-3 negative meta-lane: the legacy drain FIFO overflow must be a
# mandatory regression failure.  +legacy_fifo_limit=2 (test hook only,
# cmp_top_env.v q_limit) forces the overflow path on ordinary st_xcore
# traffic - the inner cmp-diag MUST FAIL, and the log MUST carry the
# detection line.  A green inner run or a silent overflow means either
# the detection or the CMP_ERR_RE wiring is broken and this lane fails.
regress-overflow-negative: $(BUILD)/cmp_top_env.vvp \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi \
		$(BUILD)/diag/st_xcore/st_xcore.mem
	@mkdir -p $(REGRESS_C1)
	@if $(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/st_xcore/st_xcore.mem \
		CMP_LOG=$(REGRESS_C1)/overflow_neg.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy \
		EXTRA_PLUSARGS=+legacy_fifo_limit=2 > $(REGRESS_C1)/overflow_neg.make.log 2>&1; then \
		echo "REGRESSION FAIL (overflow-negative: inner cmp-diag PASSED - overflow detection is not mandatory)"; exit 1; fi
	@grep -q "legacy drain FIFO full" $(REGRESS_C1)/overflow_neg.log || \
		{ echo "REGRESSION FAIL (overflow-negative: inner run failed WITHOUT the overflow line - wrong failure, log $(REGRESS_C1)/overflow_neg.log)"; exit 1; }
	@echo "REGRESSION PASS (overflow-negative: forced legacy FIFO overflow fails the lane as designed)"

regress-ipi: $(BUILD)/diag/ipi_xcore/ipi_xcore.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/ipi_xcore/ipi_xcore.mem \
		CMP_LOG=$(REGRESS_C2)/ipi_xcore.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400
	@echo "REGRESSION PASS (ipi: cross-thread/core INT_RQ/INT_RET proto)"

regress-ipi-legacy: $(BUILD)/diag/ipi_xcore/ipi_xcore.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/ipi_xcore/ipi_xcore.mem \
		CMP_LOG=$(REGRESS_C2)/ipi_xcore_legacy.log \
		CMP_THREADS=8 CMP_MAXCYCLE=60000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (ipi: cross-thread/core INT_RQ/INT_RET legacy)"

regress-intr: $(BUILD)/diag/intr_timer_sftint/intr_timer_sftint.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/intr_timer_sftint/intr_timer_sftint.mem \
		CMP_LOG=$(REGRESS_C2)/intr_timer_sftint.log \
		CMP_THREADS=1 CMP_MAXCYCLE=52000 CMP_TIMEOUT=2100
	@echo "REGRESSION PASS (intr: timer/softint/mondo delivery proto)"

regress-intr-legacy: $(BUILD)/diag/intr_timer_sftint/intr_timer_sftint.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/intr_timer_sftint/intr_timer_sftint.mem \
		CMP_LOG=$(REGRESS_C2)/intr_timer_sftint_legacy.log \
		CMP_THREADS=1 CMP_MAXCYCLE=52000 CMP_TIMEOUT=2100 \
		CMP_MODE=legacy
	@echo "REGRESSION PASS (intr: timer/softint/mondo delivery legacy)"

regress-ras: $(BUILD)/diag/ras_ceue/ras_ceue.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=1 \
		CMP_MEM=$(BUILD)/diag/ras_ceue/ras_ceue.mem \
		CMP_LOG=$(REGRESS_C1)/ras_ceue.log \
		CMP_THREADS=1 CMP_MAXCYCLE=52000 CMP_TIMEOUT=2400 \
		EXTRA_PLUSARGS='+ras_inject'
	@echo "REGRESSION PASS (ras: CE/UE -> ESR/CPX/trap proto)"

regress-ras-legacy: $(BUILD)/diag/ras_ceue/ras_ceue.mem
	@$(MAKE) -C $(ROOT)/port cmp-diag CORES=2 \
		CMP_MEM=$(BUILD)/diag/ras_ceue/ras_ceue.mem \
		CMP_LOG=$(REGRESS_C2)/ras_ceue_legacy.log \
		CMP_THREADS=1 CMP_MAXCYCLE=52000 CMP_TIMEOUT=2400 \
		CMP_MODE=legacy EXTRA_PLUSARGS='+ras_inject'
	@echo "REGRESSION PASS (ras: CE/UE -> ESR/CPX/trap legacy)"

regress: regress-all

# ---------------------------------------------------------------
# Generic diag testbench (image-driven L2 responder)
# ---------------------------------------------------------------
# Serves a $readmemh memory image (trap table + diag text/data) over PCX/CPX
# and watches thread_status_mem for the diag's PASS/FAIL result.
#   make -C port diag MEM=$(BUILD)/diag/mem_dump/mem_dump.mem
#   make -C port diag-run DIAG=verif/diag/assembly/TLU/direct/tlu_tick_read_1.s
# THREADS selects how many threads the testbench resets (1..SMT width);
# diags that th_fork onto several threads need THREADS=4.
MEM ?= $(BUILD)/diag/mem_dump/mem_dump.mem
THREADS ?= 1

$(BUILD)/tb_diag.vvp: $(BUILD)/core1_rtl.f $(ROOT)/port/tb/tb_diag.v \
		$(ROOT)/design/sys/iop/rtl/iop_fpga.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_diag $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f \
		design/sys/iop/rtl/iop_fpga.v \
		port/tb/tb_diag.v \
		-o $@

diag: $(BUILD)/tb_diag.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_diag.vvp +memfile=$(MEM) \
		+threads=$(THREADS) \
		> $(BUILD)/diag_sim.log 2>&1 || \
		{ cat $(BUILD)/diag_sim.log; exit 1; }
	@cat $(BUILD)/diag_sim.log
	@grep -q "DIAG PASS" $(BUILD)/diag_sim.log || \
		{ echo "DIAG FAIL - see $(BUILD)/diag_sim.log"; exit 1; }
	@echo "DIAG PASS"

# Build a diag .mem and run it in one step.
diag-run: $(BUILD)/tb_diag.vvp
	$(PYTHON) $(ROOT)/port/scripts/build_diag.py $(DIAG)
	$(MAKE) -C $(ROOT)/port diag \
		MEM=$$($(PYTHON) $(ROOT)/port/scripts/build_diag.py \
			--mem-path-only $(DIAG))

# ---------------------------------------------------------------
# Playback testbench lane (PCX/CPX stimulus replay)
# ---------------------------------------------------------------
# Replays pre-recorded PCX/CPX stimulus vectors (recorded from the
# original thread1_mini gatesim regression) against the sparc core under
# Icarus.  The archive lives in port/stim, not verif/gatesim.
#   make -C port playback STIM=stim/nop.stimuli
STIM ?= stim/nop.stimuli
STIM_NAME := $(basename $(notdir $(STIM)))
PLAYBACK_STIM_DIR := $(BUILD)/playback/stim
STIM_PATH := $(PLAYBACK_STIM_DIR)/$(notdir $(STIM))

$(PLAYBACK_STIM_DIR)/.extracted: $(ROOT)/port/stim/thread1_mini_stim.tar.gz
	@mkdir -p $(PLAYBACK_STIM_DIR)
	tar -xzf $< -C $(PLAYBACK_STIM_DIR) --strip-components=1
	@touch $@

$(BUILD)/playback.vvp: $(BUILD)/core1_rtl.f $(ROOT)/port/tb/tb_playback.v \
		$(ROOT)/port/tb/playback_driver_oss.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_playback $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f \
		port/tb/playback_driver_oss.v \
		port/tb/tb_playback.v \
		-o $@

playback: $(BUILD)/playback.vvp $(PLAYBACK_STIM_DIR)/.extracted
	cd $(ROOT) && $(VVP) $(BUILD)/playback.vvp +stim_file=$(STIM_PATH) \
		> $(BUILD)/playback_$(STIM_NAME).log 2>&1 || \
		{ cat $(BUILD)/playback_$(STIM_NAME).log; exit 1; }
	@grep -q "Playback PASSED" $(BUILD)/playback_$(STIM_NAME).log || \
		{ echo "PLAYBACK FAIL ($(STIM_NAME)) - see $(BUILD)/playback_$(STIM_NAME).log"; exit 1; }
	@echo "PLAYBACK PASS ($(STIM_NAME))"

playback-nop: ; @$(MAKE) playback STIM=stim/nop.stimuli
playback-simple_br: ; @$(MAKE) playback STIM=stim/simple_br.stimuli

playback-smoke:
	@set -e; for s in nop simple_br; do \
		$(MAKE) playback STIM=stim/$$s.stimuli || \
		{ echo "PLAYBACK SMOKE FAIL (stim/$$s.stimuli)"; exit 1; }; \
	done
	@echo "PLAYBACK SMOKE PASS (nop, simple_br)"

# ---------------------------------------------------------------
# Round 29/35: SRAM/CAM FPGA inference-model golden auto-diff.
# Enforces committed golden equality for the behavioral reference and
# fails on any missing model (no silent SKIP).
# ---------------------------------------------------------------
sram-autodiff:
	cd $(ROOT) && bash port/fpga/mem/run_autodiff.sh

# ---------------------------------------------------------------
# Round 37: UART CDC + AXI ECC backend-policy unit tests
# ---------------------------------------------------------------
$(BUILD)/tb_uart_cdc.vvp: $(ROOT)/port/rtl/t1_uart.v $(ROOT)/port/tb/tb_uart_cdc.v
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_uart_cdc \
		port/rtl/t1_uart.v port/tb/tb_uart_cdc.v -o $@

uart-cdc-unit: $(BUILD)/tb_uart_cdc.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_uart_cdc.vvp \
		> $(BUILD)/uart_cdc_unit.log 2>&1 || \
		{ cat $(BUILD)/uart_cdc_unit.log; exit 1; }
	@grep -q "UART CDC PASS" $(BUILD)/uart_cdc_unit.log || \
		{ cat $(BUILD)/uart_cdc_unit.log; exit 1; }
	@tail -2 $(BUILD)/uart_cdc_unit.log

$(BUILD)/tb_axi_ecc_policy.vvp: $(ROOT)/port/tb/tb_axi_ecc_policy.v \
		$(ROOT)/port/rtl/t1_l2mem_axi_ch.v $(ROOT)/port/rtl/t1_axi_line_master.v \
		$(ROOT)/lib/m1/m1.behV
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_axi_ecc_policy \
		port/rtl/t1_l2mem_axi_ch.v port/rtl/t1_axi_line_master.v \
		lib/m1/m1.behV port/tb/tb_axi_ecc_policy.v -o $@

axi-ecc-policy-unit: $(BUILD)/tb_axi_ecc_policy.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_axi_ecc_policy.vvp \
		> $(BUILD)/axi_ecc_policy_unit.log 2>&1 || \
		{ cat $(BUILD)/axi_ecc_policy_unit.log; exit 1; }
	@grep -q "AXI ECC POLICY PASS" $(BUILD)/axi_ecc_policy_unit.log || \
		{ cat $(BUILD)/axi_ecc_policy_unit.log; exit 1; }
	@tail -4 $(BUILD)/axi_ecc_policy_unit.log

# ---------------------------------------------------------------
# Independent T2 track: standalone hardware TSB walker
# ---------------------------------------------------------------
$(BUILD)/tb_tsb_walker.vvp: $(ROOT)/port/rtl/t1_tsb_walker.v \
		$(ROOT)/port/tb/tb_tsb_walker.v
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_tsb_walker \
		port/rtl/t1_tsb_walker.v port/tb/tb_tsb_walker.v -o $@

tsb-walker-unit: $(BUILD)/tb_tsb_walker.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_tsb_walker.vvp \
		> $(BUILD)/tsb_walker_unit.log 2>&1 || \
		{ cat $(BUILD)/tsb_walker_unit.log; exit 1; }
	@grep -q "TSB WALKER PASS" $(BUILD)/tsb_walker_unit.log || \
		{ cat $(BUILD)/tsb_walker_unit.log; exit 1; }
	@tail -2 $(BUILD)/tsb_walker_unit.log

# First single-outstanding TLU descriptor -> walker bridge unit test.
$(BUILD)/tb_tsb_tlu_bridge.vvp: $(ROOT)/port/rtl/t1_tsb_walker.v \
		$(ROOT)/port/rtl/t1_tsb_tlu_bridge.v $(ROOT)/port/tb/tb_tsb_tlu_bridge.v
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_tsb_tlu_bridge -o $@ \
		port/rtl/t1_tsb_walker.v port/rtl/t1_tsb_tlu_bridge.v \
		port/tb/tb_tsb_tlu_bridge.v
tsb-tlu-bridge-unit: $(BUILD)/tb_tsb_tlu_bridge.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_tsb_tlu_bridge.vvp \
		> $(BUILD)/tsb_tlu_bridge_unit.log 2>&1 || \
		{ cat $(BUILD)/tsb_tlu_bridge_unit.log; exit 1; }
	@grep -q "TSB TLU BRIDGE PASS" $(BUILD)/tsb_tlu_bridge_unit.log || \
		{ cat $(BUILD)/tsb_tlu_bridge_unit.log; exit 1; }
	@cat $(BUILD)/tsb_tlu_bridge_unit.log

$(BUILD)/tb_tsb_pcx.vvp: $(ROOT)/port/rtl/t1_tsb_pcx_requester.v \
		$(ROOT)/port/rtl/t1_tsb_l2_target.v $(ROOT)/port/tb/tb_tsb_pcx.v
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_tsb_pcx -o $@ \
		port/rtl/t1_tsb_pcx_requester.v port/rtl/t1_tsb_l2_target.v \
		port/tb/tb_tsb_pcx.v
tsb-pcx-unit: $(BUILD)/tb_tsb_pcx.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_tsb_pcx.vvp \
		> $(BUILD)/tsb_pcx_unit.log 2>&1 || \
		{ cat $(BUILD)/tsb_pcx_unit.log; exit 1; }
	@grep -q "TSB PCX PASS" $(BUILD)/tsb_pcx_unit.log || \
		{ cat $(BUILD)/tsb_pcx_unit.log; exit 1; }
	@cat $(BUILD)/tsb_pcx_unit.log

$(BUILD)/tb_tsb_tlu_unit.vvp: $(ROOT)/port/rtl/t1_tsb_walker.v \
		$(ROOT)/port/rtl/t1_tsb_tlu_bridge.v $(ROOT)/port/rtl/t1_tsb_tlu_unit.v \
		$(ROOT)/port/tb/tb_tsb_tlu_unit.v
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_tsb_tlu_unit -o $@ \
		port/rtl/t1_tsb_walker.v port/rtl/t1_tsb_tlu_bridge.v \
		port/rtl/t1_tsb_tlu_unit.v port/tb/tb_tsb_tlu_unit.v
tsb-tlu-unit-unit: $(BUILD)/tb_tsb_tlu_unit.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_tsb_tlu_unit.vvp \
		> $(BUILD)/tsb_tlu_unit_unit.log 2>&1 || \
		{ cat $(BUILD)/tsb_tlu_unit_unit.log; exit 1; }
	@grep -q "TSB TLU UNIT PASS" $(BUILD)/tsb_tlu_unit_unit.log || \
		{ cat $(BUILD)/tsb_tlu_unit_unit.log; exit 1; }
	@cat $(BUILD)/tsb_tlu_unit_unit.log

$(BUILD)/tb_tsb_ps1_ecc.vvp: $(ROOT)/port/rtl/t1_tsb_walker.v \
		$(ROOT)/port/rtl/t1_tsb_tlu_bridge.v $(ROOT)/port/rtl/t1_tsb_tlu_unit.v \
		$(ROOT)/port/rtl/t1_tsb_pcx_requester.v \
		$(ROOT)/port/rtl/t1_tsb_l2_target.v $(ROOT)/port/tb/tb_tsb_ps1_ecc.v
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_tsb_ps1_ecc -o $@ \
		port/rtl/t1_tsb_walker.v port/rtl/t1_tsb_tlu_bridge.v \
		port/rtl/t1_tsb_tlu_unit.v port/rtl/t1_tsb_pcx_requester.v \
		port/rtl/t1_tsb_l2_target.v port/tb/tb_tsb_ps1_ecc.v
tsb-ps1-ecc-unit: $(BUILD)/tb_tsb_ps1_ecc.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_tsb_ps1_ecc.vvp \
		> $(BUILD)/tsb_ps1_ecc_unit.log 2>&1 || \
		{ cat $(BUILD)/tsb_ps1_ecc_unit.log; exit 1; }
	@grep -q "TSB PS1 ECC PASS" $(BUILD)/tsb_ps1_ecc_unit.log || \
		{ cat $(BUILD)/tsb_ps1_ecc_unit.log; exit 1; }
	@cat $(BUILD)/tsb_ps1_ecc_unit.log

# TLB hardware TSB fill: T1 replacement/locked/used semantics, duplicate/
# overlap suppression, D/I independence, software priority, concurrent CAM.
$(BUILD)/tb_tsb_tlb_fill_beh.vvp: $(ROOT)/design/sys/iop/srams/rtl/bw_r_tlb.v \
		$(ROOT)/design/sys/iop/srams/rtl/t1mem_tlb_core.v \
		$(ROOT)/port/tb/tb_tsb_tlb_fill.v
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 -I design/sys/iop/include \
		-s tb_tsb_tlb_fill -o $@ \
		design/sys/iop/srams/rtl/bw_r_tlb.v \
		design/sys/iop/srams/rtl/t1mem_tlb_core.v \
		port/tb/tb_tsb_tlb_fill.v
tsb-tlb-fill-unit: $(BUILD)/tb_tsb_tlb_fill_beh.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_tsb_tlb_fill_beh.vvp \
		> $(BUILD)/tsb_tlb_fill_unit.log 2>&1 || \
		{ cat $(BUILD)/tsb_tlb_fill_unit.log; exit 1; }
	@grep -q "TSB TLB FILL PASS" $(BUILD)/tsb_tlb_fill_unit.log || \
		{ cat $(BUILD)/tsb_tlb_fill_unit.log; exit 1; }
	@cat $(BUILD)/tsb_tlb_fill_unit.log

$(BUILD)/tb_tsb_tlb_fill_fpga.vvp: $(ROOT)/design/sys/iop/srams/rtl/bw_r_tlb.v \
		$(ROOT)/port/fpga/mem/t1mem_tlb_core_fpga.v \
		$(ROOT)/port/tb/tb_tsb_tlb_fill.v
	@mkdir -p $(BUILD)
	cd $(ROOT) && $(IVERILOG) -g2005 -DFPGA_SYN_16TLB \
		-I design/sys/iop/include -s tb_tsb_tlb_fill -o $@ \
		design/sys/iop/srams/rtl/bw_r_tlb.v \
		port/fpga/mem/t1mem_tlb_core_fpga.v \
		port/tb/tb_tsb_tlb_fill.v
tsb-tlb-fill-fpga-unit: $(BUILD)/tb_tsb_tlb_fill_fpga.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_tsb_tlb_fill_fpga.vvp \
		> $(BUILD)/tsb_tlb_fill_fpga_unit.log 2>&1 || \
		{ cat $(BUILD)/tsb_tlb_fill_fpga_unit.log; exit 1; }
	@grep -q "TSB TLB FILL PASS" $(BUILD)/tsb_tlb_fill_fpga_unit.log || \
		{ cat $(BUILD)/tsb_tlb_fill_fpga_unit.log; exit 1; }
	@cat $(BUILD)/tsb_tlb_fill_fpga_unit.log

tsb-walker-formal:
	cd $(ROOT)/port/formal && \
		$(OSS_CAD_SUITE)/sby -f t1_tsb_walker.sby > $(BUILD)/tsb_walker_formal.log 2>&1 || \
		{ cat $(BUILD)/tsb_walker_formal.log; exit 1; }
	@grep -q "DONE (PASS" $(BUILD)/tsb_walker_formal.log || \
		{ cat $(BUILD)/tsb_walker_formal.log; exit 1; }
	@tail -3 $(BUILD)/tsb_walker_formal.log

tsb-tlu-bridge-formal:
	cd $(ROOT)/port/formal && \
		$(OSS_CAD_SUITE)/sby -f t1_tsb_tlu_bridge.sby > $(BUILD)/tsb_tlu_bridge_formal.log 2>&1 || \
		{ cat $(BUILD)/tsb_tlu_bridge_formal.log; exit 1; }
	@grep -q "DONE (PASS" $(BUILD)/tsb_tlu_bridge_formal.log || \
		{ cat $(BUILD)/tsb_tlu_bridge_formal.log; exit 1; }
	@tail -3 $(BUILD)/tsb_tlu_bridge_formal.log

# ---------------------------------------------------------------
# Post-P0/P1 enhancement lanes: D geometry audit + G VIS2.0 helper
# ---------------------------------------------------------------
L2T16_INC    := $(BUILD)/l2_16way
L2T16_HEADER := $(L2T16_INC)/t1_l2_geometry.vh

$(L2T16_HEADER): $(ROOT)/port/scripts/gen_l2_geometry.py $(ROOT)/port/l2_geometry.json
	@mkdir -p $(L2T16_INC)
	$(PYTHON) $(ROOT)/port/scripts/gen_l2_geometry.py --preset target -o $@

l2-geometry-audit: $(L2T16_HEADER)
	@{ \
		$(PYTHON) $(ROOT)/port/scripts/gen_l2_geometry.py --preset baseline --check || exit 1; \
		grep -q '`define L2_WAYS 16' $(L2T16_HEADER) || exit 1; \
		$(PYTHON) $(ROOT)/port/scripts/l2_geometry_audit.py || exit 1; \
		$(IVERILOG) -g2005 -I $(BUILD)/l2_16way -I $(ROOT)/design/sys/iop/include \
			-s t1mem_l2t_core -o $(BUILD)/l2_16way/t1mem_l2t_core.vvp \
			$(ROOT)/design/sys/iop/srams/rtl/t1mem_l2t_core.v || exit 1; \
		$(IVERILOG) -g2005 -I $(BUILD)/l2_16way -I $(ROOT)/design/sys/iop/include \
			-s t1mem_l2d_core -o $(BUILD)/l2_16way/t1mem_l2d_core.vvp \
			$(ROOT)/design/sys/iop/srams/rtl/t1mem_l2d_core.v || exit 1; \
		echo "L2 16-way elaboration PASS (t1mem_l2t_core, t1mem_l2d_core)"; \
	} > $(BUILD)/l2_geometry_audit.log 2>&1 || \
		{ cat $(BUILD)/l2_geometry_audit.log; exit 1; }
	@cat $(BUILD)/l2_geometry_audit.log
	@grep -q "L2 GEOMETRY AUDIT PASS" $(BUILD)/l2_geometry_audit.log
	@grep -q "L2 16-way elaboration PASS" $(BUILD)/l2_geometry_audit.log

l2-16way-unit:
	@{ \
		mkdir -p $(BUILD)/l2_16way; \
		$(PYTHON) $(ROOT)/port/scripts/gen_l2_geometry.py --preset target \
			-o $(BUILD)/l2_16way/t1_l2_geometry.vh || exit 1; \
		$(IVERILOG) -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
			-I $(BUILD)/l2_16way -I $(ROOT)/design/sys/iop/include \
			-s tb_t1mem_l2t_16way -o $(BUILD)/l2_16way/tb_l2t16_beh.vvp \
			$(ROOT)/port/tb/t1mem/tb_t1mem_l2t_16way.v \
			$(ROOT)/design/sys/iop/srams/rtl/bw_r_l2t.v \
			$(ROOT)/design/sys/iop/srams/rtl/t1mem_l2t_core.v || exit 1; \
		$(VVP) $(BUILD)/l2_16way/tb_l2t16_beh.vvp \
			> $(BUILD)/l2_16way/l2t16_beh.log 2>&1 || exit 1; \
		$(IVERILOG) -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
			-I $(BUILD)/l2_16way -I $(ROOT)/design/sys/iop/include \
			-s tb_t1mem_l2t_16way -o $(BUILD)/l2_16way/tb_l2t16_fpga.vvp \
			$(ROOT)/port/tb/t1mem/tb_t1mem_l2t_16way.v \
			$(ROOT)/design/sys/iop/srams/rtl/bw_r_l2t.v \
			$(ROOT)/port/fpga/mem/t1mem_l2t_core_fpga.v || exit 1; \
		$(VVP) $(BUILD)/l2_16way/tb_l2t16_fpga.vvp \
			> $(BUILD)/l2_16way/l2t16_fpga.log 2>&1 || exit 1; \
		grep -q "L2T 16WAY PASS" $(BUILD)/l2_16way/l2t16_beh.log || exit 1; \
		grep -q "L2T 16WAY PASS" $(BUILD)/l2_16way/l2t16_fpga.log || exit 1; \
		$(IVERILOG) -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
			-I $(BUILD)/l2_16way -I $(ROOT)/design/sys/iop/include \
			-s tb_t1mem_l2d -o $(BUILD)/l2_16way/tb_l2d16_ref.vvp \
			$(ROOT)/port/tb/t1mem/tb_t1mem_l2d.v \
			$(ROOT)/design/sys/iop/srams/rtl/bw_r_l2d.v \
			$(ROOT)/design/sys/iop/srams/rtl/t1mem_l2d_core.v || exit 1; \
		$(VVP) $(BUILD)/l2_16way/tb_l2d16_ref.vvp \
			> $(BUILD)/l2_16way/l2d16_ref.log 2>&1 || exit 1; \
		$(IVERILOG) -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
			-I $(BUILD)/l2_16way -I $(ROOT)/design/sys/iop/include \
			-s tb_t1mem_l2d -o $(BUILD)/l2_16way/tb_l2d16_fpga.vvp \
			$(ROOT)/port/tb/t1mem/tb_t1mem_l2d.v \
			$(ROOT)/design/sys/iop/srams/rtl/bw_r_l2d.v \
			$(ROOT)/port/fpga/mem/t1mem_l2d_core_fpga.v || exit 1; \
		$(VVP) $(BUILD)/l2_16way/tb_l2d16_fpga.vvp \
			> $(BUILD)/l2_16way/l2d16_fpga.log 2>&1 || exit 1; \
		cmp -s $(ROOT)/port/tb/t1mem/golden/l2d.golden \
			$(BUILD)/l2_16way/l2d16_ref.log || exit 1; \
		$(PYTHON) $(ROOT)/port/fpga/mem/autodiff_cmp.py \
			$(BUILD)/l2_16way/l2d16_ref.log \
			$(BUILD)/l2_16way/l2d16_fpga.log \
			$(ROOT)/port/fpga/mem/spec_l2d.txt l2d \
			> $(BUILD)/l2_16way/l2d16.diff.log 2>&1 || exit 1; \
		$(IVERILOG) -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
			-I $(BUILD)/l2_16way -I $(ROOT)/design/sys/iop/include \
			-s tb_scdata_subbank_16way \
			-o $(BUILD)/l2_16way/tb_scsub16_beh.vvp \
			$(ROOT)/port/tb/t1mem/tb_scdata_subbank_16way.v \
			$(ROOT)/design/sys/iop/scdata/rtl/scdata_subbank.v \
			$(ROOT)/design/sys/iop/srams/rtl/bw_r_l2d.v \
			$(ROOT)/design/sys/iop/srams/rtl/t1mem_l2d_core.v || exit 1; \
		$(VVP) $(BUILD)/l2_16way/tb_scsub16_beh.vvp \
			> $(BUILD)/l2_16way/scsub16_beh.log 2>&1 || exit 1; \
		$(IVERILOG) -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
			-I $(BUILD)/l2_16way -I $(ROOT)/design/sys/iop/include \
			-s tb_scdata_subbank_16way \
			-o $(BUILD)/l2_16way/tb_scsub16_fpga.vvp \
			$(ROOT)/port/tb/t1mem/tb_scdata_subbank_16way.v \
			$(ROOT)/design/sys/iop/scdata/rtl/scdata_subbank.v \
			$(ROOT)/design/sys/iop/srams/rtl/bw_r_l2d.v \
			$(ROOT)/port/fpga/mem/t1mem_l2d_core_fpga.v || exit 1; \
		$(VVP) $(BUILD)/l2_16way/tb_scsub16_fpga.vvp \
			> $(BUILD)/l2_16way/scsub16_fpga.log 2>&1 || exit 1; \
		grep -q "SCDATA SUBBANK 16WAY PASS" $(BUILD)/l2_16way/scsub16_beh.log || exit 1; \
		grep -q "SCDATA SUBBANK 16WAY PASS" $(BUILD)/l2_16way/scsub16_fpga.log || exit 1; \
		echo "L2 16-WAY UNIT PASS (l2t 16 ways/8 subbanks behavioral+FPGA; l2d 16-bit ref==12 golden, FPGA spec PASS; scdata_subbank 4 slices behavioral+FPGA)"; \
	} > $(BUILD)/l2_16way_unit.log 2>&1 || \
		{ cat $(BUILD)/l2_16way_unit.log; exit 1; }
	@cat $(BUILD)/l2_16way_unit.log
	@grep -q "L2 16-WAY UNIT PASS" $(BUILD)/l2_16way_unit.log

# D3 high-way (ways 12..15) VUAD sidecar unit test.  The sidecar only exists
# in the target (16-way) geometry, so the target header must come first on the
# include path; the baseline header (L2_GEOM_PRESET_BASELINE) leaves the module
# empty, which is why this lane is target-only and not part of regress-unit.
$(BUILD)/l2_16way/tb_vuad_hi.vvp: $(ROOT)/design/sys/iop/sctag/rtl/sctag_vuad_hi.v \
		$(ROOT)/port/tb/tb_sctag_vuad_hi.v $(L2T16_HEADER)
	@mkdir -p $(BUILD)/l2_16way
	cd $(ROOT) && $(IVERILOG) -g2005 -I $(L2T16_INC) -I $(ROOT)/design/sys/iop/include \
		-s tb_sctag_vuad_hi -o $@ \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_vuad_hi.v \
		$(ROOT)/port/tb/tb_sctag_vuad_hi.v
vuad-hi-unit: $(BUILD)/l2_16way/tb_vuad_hi.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/l2_16way/tb_vuad_hi.vvp \
		> $(BUILD)/l2_16way/vuad_hi_unit.log 2>&1 || \
		{ cat $(BUILD)/l2_16way/vuad_hi_unit.log; exit 1; }
	@grep -q "VUAD HI PASS" $(BUILD)/l2_16way/vuad_hi_unit.log || \
		{ cat $(BUILD)/l2_16way/vuad_hi_unit.log; exit 1; }
	@cat $(BUILD)/l2_16way/vuad_hi_unit.log

# Integrated high-way (ways 12..15) VUAD bench: ua_dp + vd_dp + sidecar
# together, exercising the real diagnostic write/read path and the C6
# write-data bypass.  Target-only lane (same geometry contract as
# vuad-hi-unit), not merged into regress-unit.
$(BUILD)/l2_16way/tb_vuad_hi_integ.vvp: \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_vuad_hi.v \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_ua_dp.v \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_vd_dp.v \
		$(ROOT)/design/sys/iop/common/rtl/swrvr_clib.v \
		$(ROOT)/lib/m1/m1.behV \
		$(ROOT)/port/tb/tb_sctag_vuad_hi_integ.v $(L2T16_HEADER)
	@mkdir -p $(BUILD)/l2_16way
	cd $(ROOT) && $(IVERILOG) -g2005 -DRTL_ANY_POR_INIT \
		-I $(L2T16_INC) -I $(ROOT)/design/sys/iop/sctag/rtl \
		-I $(ROOT)/design/sys/iop/include \
		-s tb_sctag_vuad_hi_integ -o $@ \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_ua_dp.v \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_vd_dp.v \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_vuad_hi.v \
		$(ROOT)/design/sys/iop/common/rtl/swrvr_clib.v \
		$(ROOT)/lib/m1/m1.behV \
		$(ROOT)/port/tb/tb_sctag_vuad_hi_integ.v
vuad-hi-integ-unit: $(BUILD)/l2_16way/tb_vuad_hi_integ.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/l2_16way/tb_vuad_hi_integ.vvp \
		> $(BUILD)/l2_16way/vuad_hi_integ_unit.log 2>&1 || \
		{ cat $(BUILD)/l2_16way/vuad_hi_integ_unit.log; exit 1; }
	@grep -q "VUAD HI PASS" $(BUILD)/l2_16way/vuad_hi_integ_unit.log || \
		{ cat $(BUILD)/l2_16way/vuad_hi_integ_unit.log; exit 1; }
	@cat $(BUILD)/l2_16way/vuad_hi_integ_unit.log

# Target-only MBIST high-bank (ways 12..15) VUAD compare bench (round 61
# part B).  Drives the real sctag_mbist (target geometry) with modelled
# legacy + high-bank VUAD arrays and checks: clean march pass,
# high-bank-only mismatch detection on the real mbist_l2vuad_fail output,
# legacy-only mismatch detection.  Target-only (the parallel high-bank
# compare exists only under L2_GEOM_PRESET_TARGET), so it is NOT part of
# regress-unit.  -DRTL_ANY_POR_INIT because the engine's config flops are
# POR-zero only.
$(BUILD)/l2_16way/tb_mbist_vuad_hi.vvp: \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_mbist.v \
		$(ROOT)/design/sys/iop/common/rtl/swrvr_clib.v \
		$(ROOT)/port/tb/tb_sctag_mbist_vuad_hi.v $(L2T16_HEADER)
	@mkdir -p $(BUILD)/l2_16way
	cd $(ROOT) && $(IVERILOG) -g2005 -DRTL_ANY_POR_INIT \
		-I $(L2T16_INC) -I $(ROOT)/design/sys/iop/include \
		-s tb_sctag_mbist_vuad_hi -o $@ \
		$(ROOT)/design/sys/iop/sctag/rtl/sctag_mbist.v \
		$(ROOT)/design/sys/iop/common/rtl/swrvr_clib.v \
		$(ROOT)/port/tb/tb_sctag_mbist_vuad_hi.v
mbist-vuad-hi-unit: $(BUILD)/l2_16way/tb_mbist_vuad_hi.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/l2_16way/tb_mbist_vuad_hi.vvp \
		> $(BUILD)/l2_16way/mbist_vuad_hi_unit.log 2>&1 || \
		{ cat $(BUILD)/l2_16way/mbist_vuad_hi_unit.log; exit 1; }
	@grep -q "MBIST VUAD HI PASS" $(BUILD)/l2_16way/mbist_vuad_hi_unit.log || \
		{ cat $(BUILD)/l2_16way/mbist_vuad_hi_unit.log; exit 1; }
	@cat $(BUILD)/l2_16way/mbist_vuad_hi_unit.log

$(BUILD)/tb_vis2_unit.vvp: $(ROOT)/port/rtl/t1_vis2_int.v \
		$(ROOT)/port/rtl/t1_vis2_decode.v $(ROOT)/port/tb/tb_vis2_unit.v
	$(IVERILOG) -g2005 -s tb_vis2_unit -o $@ \
		$(ROOT)/port/rtl/t1_vis2_int.v $(ROOT)/port/rtl/t1_vis2_decode.v \
		$(ROOT)/port/tb/tb_vis2_unit.v
vis2-unit: $(BUILD)/tb_vis2_unit.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_vis2_unit.vvp \
		> $(BUILD)/vis2_unit.log 2>&1 || \
		{ cat $(BUILD)/vis2_unit.log; exit 1; }
	@cat $(BUILD)/vis2_unit.log
	@grep -q "VIS2-UNIT PASS" $(BUILD)/vis2_unit.log

# G1b target-only full-core regression: separate -vis2 build tree, legal
# VIS2 subset diag (4 threads: per-thread GSR/BSHUFFLE + thread0 EDGE/
# ARRAY/BMASK/annul) and unsupported-OPF illegal-instruction trap vehicle.
VIS2_TIMEOUT ?= 300
vis2-diag:
	@$(MAKE) -C $(ROOT)/port VIS2_SUBSET=1 SMT=$(SMT) FPU=$(FPU) vis2-diag-target

vis2-diag-target: $(BUILD)/tb_diag.vvp \
		$(BUILD)/diag/vis2_subset/vis2_subset.mem \
		$(BUILD)/diag/vis2_illegal/vis2_illegal.mem
	@mkdir -p $(BUILD)/vis2
	@echo "== VIS2 subset legal diag: 4-thread GSR/BSHUFFLE + EDGE/ARRAY/BMASK/annul =="
	@timeout --kill-after=10 $(VIS2_TIMEOUT) $(VVP) $(BUILD)/tb_diag.vvp \
		+memfile=$(BUILD)/diag/vis2_subset/vis2_subset.mem +threads=4 \
		> $(BUILD)/vis2/vis2_subset.log 2>&1 || \
		{ tail -40 $(BUILD)/vis2/vis2_subset.log; echo "VIS2 DIAG FAIL (legal timeout/exit)"; exit 1; }
	@grep -q "DIAG PASS: good trap, thread_status=000000000000000f" $(BUILD)/vis2/vis2_subset.log || \
		{ tail -40 $(BUILD)/vis2/vis2_subset.log; echo "VIS2 DIAG FAIL (legal no PASS)"; exit 1; }
	@if grep -q "DIAG FAIL" $(BUILD)/vis2/vis2_subset.log; then \
		tail -20 $(BUILD)/vis2/vis2_subset.log; \
		echo "VIS2 DIAG FAIL (legal bad trap)"; exit 1; fi
	@echo "== VIS2 subset illegal diag: unsupported OPF 0x00c traps tt=0x10 =="
	@timeout --kill-after=10 $(VIS2_TIMEOUT) $(VVP) $(BUILD)/tb_diag.vvp \
		+memfile=$(BUILD)/diag/vis2_illegal/vis2_illegal.mem +threads=1 \
		> $(BUILD)/vis2/vis2_illegal.log 2>&1 || \
		{ tail -40 $(BUILD)/vis2/vis2_illegal.log; echo "VIS2 DIAG FAIL (illegal timeout/exit)"; exit 1; }
	@grep -q "DIAG FAIL: bad trap, thread_status=0000000f00000001" $(BUILD)/vis2/vis2_illegal.log || \
		{ tail -40 $(BUILD)/vis2/vis2_illegal.log; echo "VIS2 DIAG FAIL (illegal no trap)"; exit 1; }
	@grep -q "line=fff0000200" $(BUILD)/vis2/vis2_illegal.log || \
		{ tail -40 $(BUILD)/vis2/vis2_illegal.log; echo "VIS2 DIAG FAIL (illegal wrong vector)"; exit 1; }
	@if grep -q "DIAG PASS" $(BUILD)/vis2/vis2_illegal.log; then \
		tail -20 $(BUILD)/vis2/vis2_illegal.log; \
		echo "VIS2 DIAG FAIL (illegal OPF executed)"; exit 1; fi
	@echo "VIS2-DIAG PASS (4-thread legal subset + illegal tt=0x10 trap)"

# ---------------------------------------------------------------
# Round 32: minimal pre-FPGA SoC (boot ROM + UART + timer + DDR seam)
# ---------------------------------------------------------------
SOC_BUILD := $(BUILD)/soc
SOC_AS    ?= sparc64-linux-gnu-as
SOC_LD    ?= sparc64-linux-gnu-ld
SOC_SRCS  := port/rtl/t1_boot_rom.v port/rtl/t1_uart.v port/rtl/t1_timer.v \
             port/rtl/t1_iob.v port/rtl/t1_cmp.v port/rtl/t1_soc_top.v \
             port/rtl/t1_axi_mem.v port/rtl/t1_l2mem_axi_ch.v \
             port/rtl/t1_axi_line_master.v \
             port/rtl/t1_tsb_walker.v port/rtl/t1_tsb_tlu_bridge.v \
             port/rtl/t1_tsb_tlu_unit.v port/rtl/t1_tsb_pcx_requester.v \
             port/rtl/t1_tsb_l2_target.v port/rtl/t1_sctag_arb.v

soc-boot: $(SOC_BUILD)/soc_boot.mem
	@echo "SOC BOOT IMAGE $(SOC_BUILD)/soc_boot.mem"

$(SOC_BUILD)/soc_boot.o: $(ROOT)/port/scripts/soc_boot.s
	@mkdir -p $(SOC_BUILD)
	cd $(ROOT) && $(SOC_AS) -Av9b -o $@ port/scripts/soc_boot.s

$(SOC_BUILD)/soc_boot.elf: $(SOC_BUILD)/soc_boot.o $(ROOT)/port/scripts/soc_boot.ld
	cd $(ROOT) && $(SOC_LD) -T port/scripts/soc_boot.ld -o $@ $(SOC_BUILD)/soc_boot.o

$(SOC_BUILD)/soc_boot.mem: $(SOC_BUILD)/soc_boot.elf $(ROOT)/port/scripts/diag2hex.py
	$(PYTHON) $(ROOT)/port/scripts/diag2hex.py $(SOC_BUILD)/soc_boot.elf $@

# Regenerates the checked-in t1_boot_rom.v from the linked boot image and
# fails if it drifts from the committed file.
soc-rom: $(SOC_BUILD)/soc_boot.mem $(ROOT)/port/scripts/soc_romgen.py
	$(PYTHON) $(ROOT)/port/scripts/soc_romgen.py $(SOC_BUILD)/soc_boot.mem \
		$(SOC_BUILD)/t1_boot_rom.v
	diff -u $(ROOT)/port/rtl/t1_boot_rom.v $(SOC_BUILD)/t1_boot_rom.v

$(BUILD)/tb_soc_top.vvp: $(BUILD)/core1_rtl.f $(addprefix $(ROOT)/,$(SOC_SRCS)) \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/port/tb/tb_soc_top.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_top $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f \
		$(SOC_SRCS) port/env/axi_sram_model.v \
		port/tb/tb_soc_top.v -o $@

$(BUILD)/tb_iob_xport.vvp: $(addprefix $(ROOT)/,$(SOC_SRCS)) \
		$(ROOT)/lib/m1/m1.behV $(ROOT)/port/env/axi_sram_model.v \
		$(ROOT)/port/tb/tb_iob_xport.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_iob_xport $(SIM_DEFS) \
		$(SOC_SRCS) lib/m1/m1.behV port/env/axi_sram_model.v \
		port/tb/tb_iob_xport.v -o $@

# Round 33: directed PCX/CPX transport saturation + identical-payload test.
soc-xport: $(BUILD)/tb_iob_xport.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_iob_xport.vvp \
		> $(BUILD)/soc_xport.log 2>&1 || \
		{ cat $(BUILD)/soc_xport.log; exit 1; }
	@cat $(BUILD)/soc_xport.log
	@grep -q "XPORT PASS" $(BUILD)/soc_xport.log || \
		{ echo "SOC XPORT FAIL - see $(BUILD)/soc_xport.log"; exit 1; }

$(BUILD)/tb_iob_err.vvp: $(addprefix $(ROOT)/,$(SOC_SRCS)) \
		$(ROOT)/lib/m1/m1.behV $(ROOT)/port/env/axi_sram_model.v \
		$(ROOT)/port/tb/tb_iob_err.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_iob_err $(SIM_DEFS) \
		$(SOC_SRCS) lib/m1/m1.behV port/env/axi_sram_model.v \
		port/tb/tb_iob_err.v -o $@

# Round 34: directed DRAM ECC error propagation + RMW abort fail-stop test.
soc-err: $(BUILD)/tb_iob_err.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_iob_err.vvp \
		> $(BUILD)/soc_err.log 2>&1 || \
		{ cat $(BUILD)/soc_err.log; exit 1; }
	@cat $(BUILD)/soc_err.log
	@grep -q "ERR TEST PASS" $(BUILD)/soc_err.log || \
		{ echo "SOC ERR FAIL - see $(BUILD)/soc_err.log"; exit 1; }

# Round 34: ported legacy atomic/memory diags on the small SoC.
# Usage: make -C port soc-diags SOC_DIAGS="mem_pat soc_atomic_l2"
SOC_DIAGS ?=
soc-diags: $(BUILD)/core1_rtl.f
	cd $(ROOT) && bash port/scripts/soc_diags.sh $(BUILD) $(SOC_DIAGS)

soc-sim: $(BUILD)/tb_soc_top.vvp $(SOC_BUILD)/soc_boot.mem soc-rom soc-xport soc-err \
		uart-cdc-unit axi-ecc-policy-unit
	cd $(ROOT) && $(VVP) $(BUILD)/tb_soc_top.vvp \
		> $(BUILD)/soc_sim.log 2>&1 || \
		{ cat $(BUILD)/soc_sim.log; exit 1; }
	@cat $(BUILD)/soc_sim.log
	@grep -q "SOC PASS" $(BUILD)/soc_sim.log || \
		{ echo "SOC FAIL - see $(BUILD)/soc_sim.log"; exit 1; }

# ------------------------------------------------------------------
# Core-level ECC fault injection around atomic CAS (real SPARC core,
# stored-sideband ECC via axi_sram_model mem_flip + CPX CE -> tt 0x63).
# Not required for the ECC_NONE FPGA bring-up image; this is the
# full-RAS core-level acceptance diag.
# ------------------------------------------------------------------
SOC_ECC_DIR := $(BUILD)/soc_ecc_atomic
soc-ecc-atomic: $(BUILD)/core1_rtl.f $(ROOT)/port/scripts/soc_diag_build.py \
		$(ROOT)/port/scripts/t1boot_min.s $(ROOT)/port/diag/soc_ecc_atomic.s \
		$(addprefix $(ROOT)/,$(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS))) \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/port/tb/tb_soc_top.v
	@mkdir -p $(SOC_ECC_DIR)
	cd $(ROOT) && $(PYTHON) port/scripts/soc_diag_build.py \
		port/diag/soc_ecc_atomic.s $(SOC_ECC_DIR) > $(SOC_ECC_DIR)/build.log 2>&1
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_top $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f $(SOC_ECC_DIR)/t1_boot_rom.v \
		$(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS)) \
		port/env/axi_sram_model.v port/tb/tb_soc_top.v \
		-o $(SOC_ECC_DIR)/tb.vvp
	cd $(ROOT) && $(VVP) $(SOC_ECC_DIR)/tb.vvp \
		+diag_mode +preload=$(SOC_ECC_DIR)/preload.txt \
		+ras_flip_addr=00f0000000 +ras_flip_mask=1 +allow_dram_read_err \
		+watch_aw_addr=00f0000000 +watch_aw_expected=1 \
		+watch_ar_addr=00f0000000 +watch_ar_expected=2 \
		+diag_dump_base=00f0000500 > $(SOC_ECC_DIR)/run.log 2>&1 || \
		{ cat $(SOC_ECC_DIR)/run.log; exit 1; }
	@grep -q "SOC DIAG PASS" $(SOC_ECC_DIR)/run.log || \
		{ cat $(SOC_ECC_DIR)/run.log; exit 1; }
	@grep -q "AW_WATCH .*count=1 expected=1" $(SOC_ECC_DIR)/run.log || \
		{ cat $(SOC_ECC_DIR)/run.log; exit 1; }
	@grep -q "AR_WATCH .*count=2 expected=2" $(SOC_ECC_DIR)/run.log || \
		{ cat $(SOC_ECC_DIR)/run.log; exit 1; }
	@cat $(SOC_ECC_DIR)/run.log

# ------------------------------------------------------------------
# R47/P1 real-core TSB walker tests: DTLB/ITLB, PS1-only, nonzero context,
# permission, large pages, unsupported size, per-thread status.
# ------------------------------------------------------------------
SOC_TSB_CORE_DIR := $(BUILD)/soc_tsb_core
soc-tsb-core: $(BUILD)/core1_rtl.f $(ROOT)/port/scripts/soc_diag_build.py \
		$(ROOT)/port/scripts/t1boot_min.s $(ROOT)/port/diag/soc_tsb_core.s \
		$(addprefix $(ROOT)/,$(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS))) \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/port/tb/tb_soc_top.v
	@mkdir -p $(SOC_TSB_CORE_DIR)
	cd $(ROOT) && $(PYTHON) port/scripts/soc_diag_build.py \
		port/diag/soc_tsb_core.s $(SOC_TSB_CORE_DIR) > $(SOC_TSB_CORE_DIR)/build.log 2>&1
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_top $(SIM_DEFS) \
		-DRTL_ANY_POR_INIT -Ptb_soc_top.TSB_HW_EN=1 \
		-f $(BUILD)/core1_rtl.f $(SOC_TSB_CORE_DIR)/t1_boot_rom.v \
		$(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS)) \
		port/env/axi_sram_model.v port/tb/tb_soc_top.v \
		-o $(SOC_TSB_CORE_DIR)/tb.vvp
	cd $(ROOT) && $(VVP) $(SOC_TSB_CORE_DIR)/tb.vvp \
		+diag_mode +preload=$(SOC_TSB_CORE_DIR)/preload.txt \
		+diag_dump_base=00f0048f00 > $(SOC_TSB_CORE_DIR)/run.log 2>&1 || \
		{ cat $(SOC_TSB_CORE_DIR)/run.log; exit 1; }
	@grep -q "SOC DIAG PASS" $(SOC_TSB_CORE_DIR)/run.log || \
		{ cat $(SOC_TSB_CORE_DIR)/run.log; exit 1; }
	@cat $(SOC_TSB_CORE_DIR)/run.log

# ------------------------------------------------------------------
# R47/P1 real-core SMP TSB test (4 threads, contexts 1..4, sequential
# ownership + concurrent misses, per-thread completion/ownership status).
# ------------------------------------------------------------------
SOC_TSB_SMP_DIR := $(BUILD)/soc_tsb_smp
soc-tsb-smp: $(BUILD)/core1_rtl.f $(ROOT)/port/scripts/soc_diag_build.py \
		$(ROOT)/port/scripts/t1boot_min.s $(ROOT)/port/diag/soc_tsb_smp.s \
		$(addprefix $(ROOT)/,$(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS))) \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/port/tb/tb_soc_top.v
	@mkdir -p $(SOC_TSB_SMP_DIR)
	cd $(ROOT) && $(PYTHON) port/scripts/soc_diag_build.py \
		port/diag/soc_tsb_smp.s $(SOC_TSB_SMP_DIR) > $(SOC_TSB_SMP_DIR)/build.log 2>&1
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_top $(SIM_DEFS) \
		-DRTL_ANY_POR_INIT -Ptb_soc_top.TSB_HW_EN=1 \
		-f $(BUILD)/core1_rtl.f $(SOC_TSB_SMP_DIR)/t1_boot_rom.v \
		$(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS)) \
		port/env/axi_sram_model.v port/tb/tb_soc_top.v \
		-o $(SOC_TSB_SMP_DIR)/tb.vvp
	cd $(ROOT) && $(VVP) $(SOC_TSB_SMP_DIR)/tb.vvp \
		+diag_mode +preload=$(SOC_TSB_SMP_DIR)/preload.txt \
		+diag_dump_base=00f0048f00 > $(SOC_TSB_SMP_DIR)/run.log 2>&1 || \
		{ cat $(SOC_TSB_SMP_DIR)/run.log; exit 1; }
	@grep -q "SOC DIAG PASS" $(SOC_TSB_SMP_DIR)/run.log || \
		{ cat $(SOC_TSB_SMP_DIR)/run.log; exit 1; }
	@cat $(SOC_TSB_SMP_DIR)/run.log

# ------------------------------------------------------------------
# Hardware TSB miss-assist core integration diag (real sparc core,
# TLU MRA descriptor writes, DTLB miss, PCX/L2 TTE requester, TLB fill,
# and software-trap fallback).
# ------------------------------------------------------------------
SOC_TSB_DIR := $(BUILD)/soc_tsb_hw
soc-tsb-hw: $(BUILD)/core1_rtl.f $(ROOT)/port/scripts/soc_diag_build.py \
		$(ROOT)/port/scripts/t1boot_min.s $(ROOT)/port/diag/soc_tsb_hw.s \
		$(addprefix $(ROOT)/,$(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS))) \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/port/tb/tb_soc_top.v
	@mkdir -p $(SOC_TSB_DIR)
	cd $(ROOT) && $(PYTHON) port/scripts/soc_diag_build.py \
		port/diag/soc_tsb_hw.s $(SOC_TSB_DIR) > $(SOC_TSB_DIR)/build.log 2>&1
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_top $(SIM_DEFS) \
		-DRTL_ANY_POR_INIT -Ptb_soc_top.TSB_HW_EN=1 \
		-f $(BUILD)/core1_rtl.f $(SOC_TSB_DIR)/t1_boot_rom.v \
		$(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS)) \
		port/env/axi_sram_model.v port/tb/tb_soc_top.v \
		-o $(SOC_TSB_DIR)/tb.vvp
	cd $(ROOT) && $(VVP) $(SOC_TSB_DIR)/tb.vvp \
		+diag_mode +preload=$(SOC_TSB_DIR)/preload.txt \
		+diag_dump_base=00f0003000 > $(SOC_TSB_DIR)/run.log 2>&1 || \
		{ cat $(SOC_TSB_DIR)/run.log; exit 1; }
	@grep -q "SOC DIAG PASS" $(SOC_TSB_DIR)/run.log || \
		{ cat $(SOC_TSB_DIR)/run.log; exit 1; }
	@cat $(SOC_TSB_DIR)/run.log

# Round 35: run the same Boot ROM + system transaction scoreboard with
# both MEM_IMPL=behavioral and MEM_IMPL=fpga memory models and require
# the complete bench logs to be byte-identical.
SOC_MEM_BEHAV_ID    := $(patsubst %-memfpga,%,$(BUILD_ID))
SOC_MEM_BEHAV_BUILD := $(ROOT)/port/build/$(SOC_MEM_BEHAV_ID)
SOC_MEM_FPGA_BUILD  := $(SOC_MEM_BEHAV_BUILD)-memfpga
soc-sim-memimpl:
	@$(MAKE) -C $(ROOT)/port soc-sim MEM_IMPL=behavioral BUILD=$(SOC_MEM_BEHAV_BUILD)
	@$(MAKE) -C $(ROOT)/port soc-sim MEM_IMPL=fpga BUILD=$(SOC_MEM_FPGA_BUILD)
	@diff -u $(SOC_MEM_BEHAV_BUILD)/soc_sim.log $(SOC_MEM_FPGA_BUILD)/soc_sim.log
	@echo "SOC MEM_IMPL PASS (behavioral and fpga memory models produce identical Boot ROM transaction scoreboard)"

SOC_YS = $(BUILD)/soc_synth.ys

# Round 35/36 lightweight SoC hierarchy/lint gate.  Kept separate from the
# round-38 full technology-mapping target so the fast lint check stays cheap.
soc-lint:
	$(PYTHON) $(ROOT)/port/scripts/gen_fpga_ys.py \
		--root $(ROOT) \
		--top t1_soc_top \
		--synth none \
		--extra design/sys/iop/common/rtl/t1_reset_ctl.v \
		$(foreach f,$(SOC_SRCS),--extra $(f)) \
		$(foreach d,$(SOC_FPGA_CONFIG_NAMES),--define $(d)) \
		-o $(SOC_YS)
	cd $(ROOT) && $(FPGA_YOSYS) -q -l $(BUILD)/soc_synth.log \
		-s $(SOC_YS) > $(BUILD)/soc_synth.out 2>&1 || \
		{ cat $(BUILD)/soc_synth.log $(BUILD)/soc_synth.out; exit 1; }
	@grep -q "=== t1_soc_top ===" $(BUILD)/soc_synth.log || \
		{ tail -40 $(BUILD)/soc_synth.log; exit 1; }
	cd $(ROOT) && $(FPGA_YOSYS) -q \
		-p 'read_verilog port/rtl/t1_boot_rom.v port/rtl/t1_uart.v port/rtl/t1_timer.v port/rtl/t1_iob.v; hierarchy -check -top t1_iob; proc; opt; check -assert' \
		> $(BUILD)/soc_lint_iob.log 2>&1 || \
		{ cat $(BUILD)/soc_lint_iob.log; exit 1; }
	cd $(ROOT) && $(FPGA_YOSYS) -q \
		-p 'read_verilog port/rtl/t1_axi_mem.v port/rtl/t1_l2mem_axi_ch.v port/rtl/t1_axi_line_master.v lib/m1/m1.behV; hierarchy -check -top t1_axi_mem; proc; opt; check -assert' \
		> $(BUILD)/soc_lint_axi.log 2>&1 || \
		{ cat $(BUILD)/soc_lint_axi.log; exit 1; }
	@echo "SOC LINT PASS (hierarchy t1_soc_top; proc/opt/check t1_iob, t1_axi_mem)"

# Round 38 full-SoC Gowin technology mapping / P&R / bitstream.
# The board image build tree is keyed by SOC_FPGA_SMT (default SMT1) so
# the bitstream configuration is isolated from the default SMT4 sim tree.
SOC_FPGA_BUILD_ID := sparc-smt$(SOC_FPGA_SMT)-fpu$(FPU)$(if $(filter 2,$(CORES)),-c2,)
SOC_FPGA_BUILD := $(ROOT)/port/build/$(SOC_FPGA_BUILD_ID)/soc_fpga
SOC_FPGA_YS    := $(SOC_FPGA_BUILD)/soc_fpga.ys
SOC_FPGA_JSON  := $(SOC_FPGA_BUILD)/soc_fpga.json
SOC_FPGA_PNR   := $(SOC_FPGA_BUILD)/soc_fpga.pnr.json
SOC_FPGA_FS    := $(SOC_FPGA_BUILD)/t1_soc.fs
SOC_FPGA_CST   ?= $(FPGA_CST)
SOC_FPGA_SDC   ?= $(ROOT)/port/fpga/tang_mega_138k.sdc
SOC_FPGA_PNR_FLAGS ?= --placer heap --placer-heap-beta 0.5 \
                      --placer-heap-no-ctrl-set --parallel-refine \
                      --freq 50 --timing-allow-fail --router router2 \
                      --placer-heap-cell-placement-timeout 130000
# Optional explicit P&R seed for attribution/sweeps, e.g. SOC_FPGA_SEED=1.
SOC_FPGA_SEED ?=
SOC_FPGA_SRCS  := $(addprefix $(ROOT)/,$(SOC_SRCS)) \
                  $(ROOT)/port/fpga/t1_soc_fpga_top.v \
                  $(ROOT)/port/rtl/t1_boot_rom.v

$(SOC_FPGA_YS): $(ROOT)/port/scripts/gen_fpga_ys.py \
		$(ROOT)/port/scripts/adff_sync.v \
		$(ROOT)/port/scripts/flist_common.py \
		$(SOC_FPGA_SRCS) \
		$(wildcard $(ROOT)/design/sys/iop/sparc/xst/sparc.flist) \
		$(wildcard $(ROOT)/port/fpga/mem/t1mem_*_core_fpga.v)
	@mkdir -p $(SOC_FPGA_BUILD)
	$(PYTHON) $(ROOT)/port/scripts/gen_fpga_ys.py \
		--root $(ROOT) \
		--top t1_soc_fpga_top \
		--synth $(FPGA_TARGET) \
		--family gw5a \
		--nowidelut \
		--sync-reset \
		--json $(SOC_FPGA_JSON) \
		--extra design/sys/iop/common/rtl/t1_reset_ctl.v \
		$(foreach f,$(SOC_SRCS),--extra $(f)) \
		--extra port/fpga/t1_soc_fpga_top.v \
		$(foreach d,$(SOC_FPGA_CONFIG_NAMES),--define $(d)) \
		-o $(SOC_FPGA_YS)

soc-flist: $(SOC_FPGA_YS)

$(SOC_FPGA_JSON): $(SOC_FPGA_YS)
	cd $(ROOT) && $(FPGA_YOSYS) -q -l $(SOC_FPGA_BUILD)/synth.log \
		-s $(SOC_FPGA_YS)
	@test -s $(SOC_FPGA_JSON) || \
		{ tail -60 $(SOC_FPGA_BUILD)/synth.log; echo "SOC SYNTH FAIL: no JSON"; exit 1; }
	@grep -q "=== t1_soc_fpga_top ===" $(SOC_FPGA_BUILD)/synth.log || \
		{ tail -60 $(SOC_FPGA_BUILD)/synth.log; exit 1; }
	@echo "SOC SYNTH PASS (full Gowin mapping -> $(SOC_FPGA_JSON))"

soc-synth: soc-lint $(SOC_FPGA_JSON)

# Round 38: synthesize with -nowidelut (LUT4-only technology mapping).
# Without it synth_gowin maps wide LUTs to LUT4+MUX2_LUT5/6/7/8 trees
# (area blow-up, and nextpnr's strict cluster legaliser cannot place the
# 15k MUX2_LUT* cells at 83% LUT4 utilisation).
$(SOC_FPGA_PNR): $(SOC_FPGA_JSON) $(SOC_FPGA_CST) $(SOC_FPGA_SDC)
	cd $(ROOT) && $(NEXTPNR) \
		--device $(FPGA_DEVICE) \
		--vopt family=$(FPGA_FAMILY) \
		--vopt disable_gp_clock_routing \
		--json $(SOC_FPGA_JSON) \
		--vopt cst=$(SOC_FPGA_CST) \
		--sdc $(SOC_FPGA_SDC) \
		--write $(SOC_FPGA_PNR) \
		--log $(SOC_FPGA_BUILD)/pnr.log \
		--threads $(JOBS) $(SOC_FPGA_PNR_FLAGS) \
		$(if $(SOC_FPGA_SEED),--seed $(SOC_FPGA_SEED)) \
		--report $(SOC_FPGA_BUILD)/soc_fpga.report.json
	@test -s $(SOC_FPGA_PNR) || { tail -60 $(SOC_FPGA_BUILD)/pnr.log; exit 1; }
	@echo "SOC PNR ARTIFACT PASS ($(SOC_FPGA_PNR)); run soc-timing-signoff for timing signoff"

# File-generation check only: P&R runs with --timing-allow-fail so a
# placed-routed image/report can be produced even when timing fails.
soc-pnr: $(SOC_FPGA_PNR)

# Separate true timing signoff: fails when any clock in the placed-routed
# report misses its SDC constraint.  Prints critical-path logic/routing split.
#
# Strict mode since round 57: the two expected clocks are pinned
# independently of the report (their constraint must match the expected
# frequency AND the achieved frequency must meet it), a clock that is not
# covered by the expectation list is a failure, the critical path is
# picked by SLACK (arrival vs required time) so a half-cycle path is not
# hidden behind a longer full-cycle one, and the netlist, the constraint
# files, the tool versions and the build configuration are recorded by
# SHA-256 so a timing result can be tied to the exact build inputs.
#
# Hold/min-delay: nextpnr's Gowin report carries no min-delay data, so
# --allow-missing-hold keeps the lane honest about what was NOT checked
# (a real hold report can be passed with --hold-report).
SOC_SIGNOFF_REQUIRE ?= --require-clk core_clk=25 --require-clk clk_IBUF_I_O=50

soc-timing-signoff: $(SOC_FPGA_PNR)
	$(PYTHON) $(ROOT)/port/scripts/soc_timing_signoff.py \
		$(SOC_FPGA_BUILD)/soc_fpga.report.json \
		$(SOC_SIGNOFF_REQUIRE) \
		--strict --allow-missing-hold \
		--netlist $(SOC_FPGA_PNR) \
		--sdc $(SOC_FPGA_SDC) \
		--cst $(SOC_FPGA_CST) \
		--build-config $(SOC_FPGA_YS) \
		--build-config $(ROOT)/design/sys/iop/include/t1_l2_geometry.vh \
		--tool "$$($(FPGA_YOSYS) -V 2>&1 | head -1) / $$($(NEXTPNR) --version 2>&1 | head -1)" \
		--json-out $(SOC_FPGA_BUILD)/soc_timing_signoff.json \
		--label soc-fpga

$(SOC_FPGA_FS): $(SOC_FPGA_PNR)
	$(GOWIN_PACK) -d $(FPGA_FAMILY) \
		-o $(SOC_FPGA_FS) $(SOC_FPGA_PNR)
	@test -s $(SOC_FPGA_FS) || { echo "SOC BITSTREAM FAIL"; exit 1; }
	@echo "SOC BITSTREAM PASS ($(SOC_FPGA_FS))"

soc-bitstream: $(SOC_FPGA_FS)

soc-fpga: soc-bitstream

# Simulate the full-SoC FPGA wrapper (t1_soc_fpga_top) through the boot
# image using the on-chip AXI line-RAM stub; pass/fail are LED latches.
# Uses the same SMT configuration as the bitstream synth (SOC_FPGA_SMT).
$(SOC_FPGA_BUILD)/soc_sim_rtl.f: $(ROOT)/port/scripts/gen_filelist.py \
		$(ROOT)/port/scripts/flist_common.py \
		$(wildcard $(ROOT)/port/config/*.config) \
		$(ROOT)/port/Makefile $(DESIGN_SRCS) \
		$(ROOT)/lib/u1/u1.behV $(ROOT)/lib/m1/m1.behV
	@mkdir -p $(SOC_FPGA_BUILD)
	$(PYTHON) $(ROOT)/port/scripts/gen_filelist.py \
		--mode rtl --top sparc --mem-impl behavioral \
		$(foreach d,$(SOC_FPGA_CONFIG_NAMES),--define $(d)) \
		-o $@

$(BUILD)/tb_soc_fpga_top.vvp: $(SOC_FPGA_BUILD)/soc_sim_rtl.f \
		$(addprefix $(ROOT)/,$(SOC_SRCS)) \
		$(ROOT)/port/fpga/t1_soc_fpga_top.v $(ROOT)/port/tb/tb_soc_fpga_top.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_fpga_top $(SIM_DEFS) \
		-f $(SOC_FPGA_BUILD)/soc_sim_rtl.f \
		$(SOC_SRCS) port/fpga/t1_soc_fpga_top.v port/tb/tb_soc_fpga_top.v \
		-o $@

soc-fpga-sim: $(BUILD)/tb_soc_fpga_top.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_soc_fpga_top.vvp \
		> $(BUILD)/soc_fpga_sim.log 2>&1 || \
		{ cat $(BUILD)/soc_fpga_sim.log; exit 1; }
	@grep -q "SOC FPGA TOP PASS" $(BUILD)/soc_fpga_sim.log || \
		{ cat $(BUILD)/soc_fpga_sim.log; exit 1; }
	@cat $(BUILD)/soc_fpga_sim.log

# Board wrapper external UART console + GPIO mirror test (one cold boot;
# BIT_CLKS overridden to 8 for RTL simulation speed; synthesized board
# default remains 217).
$(BUILD)/tb_soc_fpga_board_io.vvp: $(SOC_FPGA_BUILD)/soc_sim_rtl.f \
		$(addprefix $(ROOT)/,$(SOC_SRCS)) \
		$(ROOT)/port/fpga/t1_soc_fpga_top.v \
		$(ROOT)/port/tb/tb_soc_fpga_board_io.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_fpga_board_io $(SIM_DEFS) \
		-f $(SOC_FPGA_BUILD)/soc_sim_rtl.f \
		$(SOC_SRCS) port/fpga/t1_soc_fpga_top.v port/tb/tb_soc_fpga_board_io.v \
		-o $@
soc-fpga-board-io: $(BUILD)/tb_soc_fpga_board_io.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_soc_fpga_board_io.vvp \
		> $(BUILD)/soc_fpga_board_io.log 2>&1 || \
		{ cat $(BUILD)/soc_fpga_board_io.log; exit 1; }
	@grep -q "SOC FPGA BOARD IO PASS" $(BUILD)/soc_fpga_board_io.log || \
		{ cat $(BUILD)/soc_fpga_board_io.log; exit 1; }
	@cat $(BUILD)/soc_fpga_board_io.log

# Post-synthesis netlist reset smoke test: generate the touched-out Gowin
# Verilog from the mapped soc_fpga.json and verify the free-running divider
# keeps core_clk toggling through cold/hot/repeated reset pulses.
SOC_FPGA_GL_SRC := $(SOC_FPGA_BUILD)/soc_fpga_gl.v
SOC_FPGA_GL_VVP := $(SOC_FPGA_BUILD)/soc_fpga_gl_reset.vvp
$(SOC_FPGA_GL_SRC): $(SOC_FPGA_JSON)
	cd $(ROOT) && $(FPGA_YOSYS) -q -p 'read_json $<; write_verilog -noattr -noexpr $@'
$(SOC_FPGA_GL_VVP): $(SOC_FPGA_GL_SRC) $(ROOT)/port/tb/tb_soc_fpga_gl_reset.v
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_soc_fpga_gl_reset -o $@ \
		port/tb/tb_soc_fpga_gl_reset.v $(SOC_FPGA_GL_SRC) \
		$(OSS_CAD_SUITE)/../share/yosys/gowin/cells_sim.v \
		$(OSS_CAD_SUITE)/../share/yosys/gowin/cells_xtra_gw5a.v
soc-fpga-gl-reset-sim: $(SOC_FPGA_GL_VVP)
	cd $(ROOT) && $(VVP) $(SOC_FPGA_GL_VVP) \
		> $(SOC_FPGA_BUILD)/soc_fpga_gl_reset.log 2>&1 || \
		{ cat $(SOC_FPGA_BUILD)/soc_fpga_gl_reset.log; exit 1; }
	@grep -q "GL RESET PASS" $(SOC_FPGA_BUILD)/soc_fpga_gl_reset.log || \
		{ cat $(SOC_FPGA_BUILD)/soc_fpga_gl_reset.log; exit 1; }
	@cat $(SOC_FPGA_BUILD)/soc_fpga_gl_reset.log

frf-audit:
	cd $(ROOT) && $(PYTHON) port/fpga/mem/audit_frf.py

# Full 128-pair FRF address read/write coverage + collision/sehold/
# rst_tri_en/hold contract against the FPGA inference model.
$(BUILD)/tb_frf_full.vvp: $(ROOT)/port/tb/tb_frf_full.v \
		$(ROOT)/port/fpga/mem/t1mem_frf_core_fpga.v
	cd $(ROOT) && $(IVERILOG) -g2005 -DFPGA_SYN_GOWIN -s tb_frf_full \
		-o $@ port/tb/tb_frf_full.v port/fpga/mem/t1mem_frf_core_fpga.v
frf-full-unit: $(BUILD)/tb_frf_full.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_frf_full.vvp \
		> $(BUILD)/frf_full_unit.log 2>&1 || \
		{ cat $(BUILD)/frf_full_unit.log; exit 1; }
	@grep -q "FRF FULL PASS" $(BUILD)/frf_full_unit.log || \
		{ cat $(BUILD)/frf_full_unit.log; exit 1; }
	@cat $(BUILD)/frf_full_unit.log

# Post-synthesis Gowin FRF netlist simulation with the reduced SDPX9B
# simulation model (see port/tb/sdpx9b_sim_model.v): full-address
# coverage and collision/hold control behavior on the mapped netlist.
FRF_SYNTH_DIR := $(BUILD)/frf_post_synth
FRF_SYNTH_JSON := $(FRF_SYNTH_DIR)/frf_gowin.json
FRF_SYNTH_GL := $(FRF_SYNTH_DIR)/frf_gowin_gl.v
FRF_SYNTH_VVP := $(FRF_SYNTH_DIR)/tb_frf_post_synth.vvp
$(FRF_SYNTH_JSON): $(ROOT)/port/fpga/mem/t1mem_frf_core_fpga.v
	@mkdir -p $(FRF_SYNTH_DIR)
	cd $(ROOT) && $(FPGA_YOSYS) -q -l $(FRF_SYNTH_DIR)/synth.log \
		-p 'verilog_defaults -add -DFPGA_SYN_GOWIN; verilog_defaults -add -I$(ROOT)/design/sys/iop/include; read_verilog port/fpga/mem/t1mem_frf_core_fpga.v; hierarchy -top t1mem_frf_core; synth_gowin -family gw5a -top t1mem_frf_core; write_json $(FRF_SYNTH_JSON)'
$(FRF_SYNTH_GL): $(FRF_SYNTH_JSON)
	cd $(ROOT) && $(FPGA_YOSYS) -q -p 'read_json $(FRF_SYNTH_JSON); write_verilog -noattr -noexpr $(FRF_SYNTH_GL)'
$(FRF_SYNTH_VVP): $(FRF_SYNTH_GL) $(ROOT)/port/tb/tb_frf_full.v \
		$(ROOT)/port/tb/sdpx9b_sim_model.v
	cd $(ROOT) && $(IVERILOG) -g2005 -s tb_frf_full -o $@ \
		port/tb/tb_frf_full.v $(FRF_SYNTH_GL) port/tb/sdpx9b_sim_model.v \
		$(OSS_CAD_SUITE)/../share/yosys/gowin/cells_sim.v
frf-post-synth-unit: $(FRF_SYNTH_VVP)
	cd $(ROOT) && $(VVP) $(FRF_SYNTH_VVP) \
		> $(BUILD)/frf_post_synth_unit.log 2>&1 || \
		{ cat $(BUILD)/frf_post_synth_unit.log; exit 1; }
	@grep -q "FRF FULL PASS" $(BUILD)/frf_post_synth_unit.log || \
		{ cat $(BUILD)/frf_post_synth_unit.log; exit 1; }
	@cat $(BUILD)/frf_post_synth_unit.log

# ---------------------------------------------------------------
# Round 39: firmware console / boot-handoff + multithread reset/wake
# ---------------------------------------------------------------
SOC_CORE_SRCS := $(filter-out port/rtl/t1_boot_rom.v,$(SOC_SRCS))

$(BUILD)/soc_fw/preload.txt: $(ROOT)/port/tb/soc_fw_payload.s \
		$(ROOT)/port/scripts/soc_fw_build.py \
		$(ROOT)/port/scripts/soc_fw_payload.ld
	@mkdir -p $(BUILD)/soc_fw
	$(PYTHON) $(ROOT)/port/scripts/soc_fw_build.py \
		$(ROOT)/port/tb/soc_fw_payload.s $(BUILD)/soc_fw

$(BUILD)/tb_soc_fw.vvp: $(BUILD)/core1_rtl.f $(addprefix $(ROOT)/,$(SOC_SRCS)) \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/port/tb/tb_soc_fw.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_fw $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f \
		$(SOC_SRCS) port/env/axi_sram_model.v port/tb/tb_soc_fw.v \
		-o $@

soc-fw-sim: $(BUILD)/tb_soc_fw.vvp $(BUILD)/soc_fw/preload.txt soc-rom
	cd $(ROOT) && $(VVP) $(BUILD)/tb_soc_fw.vvp \
		+preload=$(BUILD)/soc_fw/preload.txt \
		> $(BUILD)/soc_fw_sim.log 2>&1 || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@grep -q "T1FW" $(BUILD)/soc_fw_sim.log || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@grep -q "help status version boot" $(BUILD)/soc_fw_sim.log || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@grep -q "fw v0.1" $(BUILD)/soc_fw_sim.log || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@grep -q "unknown" $(BUILD)/soc_fw_sim.log || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@grep -q "boot bad" $(BUILD)/soc_fw_sim.log || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@grep -q "boot ok" $(BUILD)/soc_fw_sim.log || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@grep -q "SOC FW BOOT PASS" $(BUILD)/soc_fw_sim.log || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@grep -q "SOC FW PASS" $(BUILD)/soc_fw_sim.log || \
		{ cat $(BUILD)/soc_fw_sim.log; exit 1; }
	@tail -4 $(BUILD)/soc_fw_sim.log

$(BUILD)/soc_mt/t1_boot_rom.v: $(ROOT)/port/scripts/soc_mt_boot.s \
		$(ROOT)/port/scripts/soc_boot.ld $(ROOT)/port/scripts/diag2hex.py \
		$(ROOT)/port/scripts/soc_romgen.py
	@mkdir -p $(BUILD)/soc_mt
	cd $(ROOT) && $(SOC_AS) -Av9b -o $(BUILD)/soc_mt/mt.o port/scripts/soc_mt_boot.s
	cd $(ROOT) && $(SOC_LD) -T port/scripts/soc_boot.ld \
		-o $(BUILD)/soc_mt/mt.elf $(BUILD)/soc_mt/mt.o
	$(PYTHON) $(ROOT)/port/scripts/diag2hex.py $(BUILD)/soc_mt/mt.elf \
		$(BUILD)/soc_mt/mt.mem > $(BUILD)/soc_mt/diag2hex.log
	$(PYTHON) $(ROOT)/port/scripts/soc_romgen.py $(BUILD)/soc_mt/mt.mem \
		$(BUILD)/soc_mt/t1_boot_rom.v

$(BUILD)/tb_soc_mt.vvp: $(BUILD)/core1_rtl.f $(BUILD)/soc_mt/t1_boot_rom.v \
		$(addprefix $(ROOT)/,$(SOC_CORE_SRCS)) \
		$(ROOT)/port/env/axi_sram_model.v $(ROOT)/port/tb/tb_soc_mt.v
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_soc_mt $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f $(BUILD)/soc_mt/t1_boot_rom.v \
		$(SOC_CORE_SRCS) port/env/axi_sram_model.v port/tb/tb_soc_mt.v \
		-o $@

soc-mt-sim: $(BUILD)/tb_soc_mt.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/tb_soc_mt.vvp \
		> $(BUILD)/soc_mt_sim.log 2>&1 || \
		{ cat $(BUILD)/soc_mt_sim.log; exit 1; }
	@grep -q "MT PASS" $(BUILD)/soc_mt_sim.log || \
		{ cat $(BUILD)/soc_mt_sim.log; exit 1; }
	@cat $(BUILD)/soc_mt_sim.log

# ---------------------------------------------------------------
# Stage 3: FPGA flow (nextpnr-himbaechel / Gowin GW5AST-138)
# ---------------------------------------------------------------
fpga-flist:
	@mkdir -p $(FPGA_BUILD)
	$(PYTHON) $(ROOT)/port/scripts/gen_fpga_ys.py \
		--root $(ROOT) \
		--top t1_fpga_top \
		--synth $(FPGA_TARGET) \
		--json $(FPGA_BUILD)/t1_fpga.json \
		$(foreach d,$(CONFIG_NAMES),--define $(d)) \
		--extra design/sys/iop/rtl/iop_fpga.v \
		--extra port/fpga/t1_fpga_top.v \
		-o $(FPGA_BUILD)/t1_fpga.ys

fpga-sim: filelist
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s tb_fpga_top $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f \
		design/sys/iop/rtl/iop_fpga.v \
		port/fpga/t1_fpga_top.v \
		port/tb/tb_fpga_top.v \
		-o $(BUILD)/fpga_smoke.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/fpga_smoke.vvp > $(BUILD)/fpga_smoke.log 2>&1 || \
		{ cat $(BUILD)/fpga_smoke.log; exit 1; }
	@grep -q "FPGA WRAPPER PASS" $(BUILD)/fpga_smoke.log || \
		{ cat $(BUILD)/fpga_smoke.log; echo "FPGA WRAPPER FAIL"; exit 1; }
	@cat $(BUILD)/fpga_smoke.log
	@echo "FPGA WRAPPER PASS"

fpga-synth: fpga-flist
	cd $(ROOT) && $(FPGA_YOSYS) -q -l $(FPGA_BUILD)/synth.log \
		-s $(FPGA_BUILD)/t1_fpga.ys

fpga-pnr: fpga-synth
	cd $(ROOT) && $(NEXTPNR) \
		--device $(FPGA_DEVICE) \
		--vopt family=$(FPGA_FAMILY) \
		--json $(FPGA_BUILD)/t1_fpga.json \
		--vopt cst=$(FPGA_CST) \
		--write $(FPGA_BUILD)/t1_fpga.pnr.json \
		--log $(FPGA_BUILD)/pnr.log \
		--threads $(JOBS) $(FPGA_PNR_FLAGS) \
		--report $(FPGA_BUILD)/t1_fpga.report.json

fpga-bitstream: fpga-pnr
	$(GOWIN_PACK) -d $(FPGA_FAMILY) \
		-o $(FPGA_BUILD)/t1_fpga.fs $(FPGA_BUILD)/t1_fpga.pnr.json
	@echo "BITSTREAM $(FPGA_BUILD)/t1_fpga.fs"

fpga: fpga-bitstream

# Fast toolchain check: one T1 adder, not the full core.
fpga-smoke:
	@mkdir -p $(FPGA_BUILD)
	cd $(ROOT) && $(FPGA_YOSYS) -q \
		-p 'read_verilog design/sys/iop/sparc/exu/rtl/sparc_exu_aluadder64.v port/fpga/t1_fpga_smoke.v' \
		-p 'synth_gowin -family gw5a -top t1_fpga_smoke -json $(FPGA_BUILD)/t1_fpga_smoke.json'
	cd $(ROOT) && $(NEXTPNR) \
		--device $(FPGA_DEVICE) \
		--vopt family=$(FPGA_FAMILY) \
		--json $(FPGA_BUILD)/t1_fpga_smoke.json \
		--vopt cst=$(FPGA_CST) \
		--write $(FPGA_BUILD)/t1_fpga_smoke.pnr.json \
		--log $(FPGA_BUILD)/pnr_smoke.log \
		--freq 50 --threads $(JOBS) --timing-allow-fail
	$(GOWIN_PACK) -d $(FPGA_FAMILY) \
		-o $(FPGA_BUILD)/t1_fpga_smoke.fs $(FPGA_BUILD)/t1_fpga_smoke.pnr.json
	@echo "BITSTREAM $(FPGA_BUILD)/t1_fpga_smoke.fs"

# ---------------------------------------------------------------
# Stage 3: ASIC flow (LibreLane through nix)
# ---------------------------------------------------------------
asic-smoke:
	cd $(ASIC_DIR) && ./run.sh --run-tag smoke --overwrite \
		--hide-progress-bar --condensed config_smoke.yaml

asic-config:
	@mkdir -p $(BUILD)/asic
	$(PYTHON) $(ROOT)/port/scripts/gen_librelane_config.py \
		--root $(ROOT) \
		--top iop_fpga \
		--clock-port gclk \
		--clock-period 10 \
		$(foreach d,$(CONFIG_NAMES),--define $(d)) \
		--extra design/sys/iop/rtl/iop_fpga.v \
		-o $(BUILD)/asic/config_full.yaml

asic-synth: asic-config
	cd $(ASIC_DIR) && ./run.sh --run-tag full-synth --overwrite \
		--hide-progress-bar --condensed \
		--to Yosys.Synthesis $(BUILD)/asic/config_full.yaml

# ---------------------------------------------------------------
# Phase-1 full-chip testbench (cmp_top / OpenSPARCT1 + cmp_dram env)
# ---------------------------------------------------------------
# Proves the whole chip (8 sparc cores + 4 sctag L2 + scbuf/scdata +
# 4 dram controllers + ccx + jbi + ctu + efc + pads) compiles,
# elaborates and resets under Icarus Verilog.  No SJM/PLI emulation;
# the only VPI shim is the silent $dispmon stub (see port/pli/).
#
#   make -C port cmp-build
#   make -C port cmp-run
#
# NOTE: requires the gen'd filelist (make filelist) and
# port/build/dispmon_vpi.vpi (built by cmp-build).
CMPTB_SRC  := port/env/cmp_top_port.v
CMP_DRAM_F := port/env/cmp_dram.f
# DIMM model select: default = functional dimm_mem.v (image preloadable
# via $init_jbus_model); INERT_DIMM=1 falls back to the old dimm_stub.
DIMM_DEFS := $(if $(filter 1,$(INERT_DIMM)),-DINERT_DIMM,)
# The L2 line-transaction model is the default memory backend.  Override with
# L2MEM_DEF= to build the original dram.v / DIMM path back in.  It must have a
# default: a bare "make" (or any target that triggers a rebuild) without it
# would silently produce the legacy backend.
L2MEM_DEF ?= -DRTL_L2MEM_DRAM
# TODO 7.1 AXI memory adapter stack select: AXI_DRAM=1 replaces the
# dram_l2mem line model with dram_axi.v (t1_l2mem_axi_ch +
# t1_axi_line_master + axi_sram_model).  Round 16 decision: default is
# now 1 - the AXI backend is the synthesizable memory architecture this
# project is for, it is validation-green on every regression lane in
# both modes (round 15, 32/32), and the old line model remains
# selectable with AXI_DRAM=0 for reference/diff debugging.
AXI_DRAM ?= 1
AXI_MEM_DEFS := $(if $(filter 1,$(AXI_DRAM)),-DRTL_L2MEM_DRAM -DRTL_AXI_DRAM,)$(if $(filter 1,$(MEM_SPARSE)), -DSPARSE_AXI_MEM,)
# round-63 OS platform: MEM_SPARSE=1 substitutes the page-granular sparse
# memory endpoint (axi_sram_sparse, 256 MiB/channel) for the diagnostic
# 2 MiB line pool.  Compile-time because the bench must carry one memory
# type per image; BUILD_ID carries the tag so trees coexist.
AXI_MEM_MODEL_SRC := $(if $(filter 1,$(MEM_SPARSE)),port/env/axi_sram_sparse.v,port/env/axi_sram_model.v)
AXI_MEM_SRCS := $(if $(filter 1,$(AXI_DRAM)),port/rtl/t1_axi_mem.v port/rtl/t1_l2mem_axi_ch.v port/rtl/t1_axi_line_master.v port/rtl/dram_axi.v $(AXI_MEM_MODEL_SRC),)
AXI_MEM_PREREQS := $(addprefix $(ROOT)/,$(AXI_MEM_SRCS))
# iobdg select: IOBDG=1 compiles the real I/O bridge (`-DRTL_IOBDG`), which
# gives the real PCX->i2c->jbi->JBus boot-fetch path and the genuine iobdg
# firstthr_int POR thread-reset packet (replaces the env's CPX injection).
IOBDG_DEFS := $(if $(filter 1,$(IOBDG)),-DRTL_IOBDG,)

$(BUILD)/dispmon_vpi.vpi: $(ROOT)/port/pli/dispmon_vpi.c
	@mkdir -p $(BUILD)
	gcc -shared -fPIC -o $@ $< -I/usr/include/iverilog

$(BUILD)/cmp_top.vvp: $(BUILD)/core1_rtl.f $(ROOT)/$(CMPTB_SRC) $(ROOT)/$(CMP_DRAM_F) \
		$(BUILD)/dispmon_vpi.vpi $(AXI_MEM_PREREQS) \
		$(wildcard $(ROOT)/port/env/dram/*.v)
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s cmp_top $(SIM_DEFS) \
		-f $(BUILD)/core1_rtl.f \
		$(CMPTB_SRC) -f $(CMP_DRAM_F) $(AXI_MEM_SRCS) \
		$(AXI_MEM_DEFS) -DIVPORT_NO_MON $(DIMM_DEFS) \
		-o $(BUILD)/cmp_top.vvp \
		-I. -Iport/tb -Iport/env -Iport/env/dram -Iverif/env/cmp

cmp-build: $(BUILD)/cmp_top.vvp

cmp-run: $(BUILD)/cmp_top.vvp
	cd $(ROOT) && timeout 300 $(VVP) -n \
		-M $(BUILD) -m dispmon_vpi $(BUILD)/cmp_top.vvp \
		> $(BUILD)/cmp_top_smoke.log 2>&1 || \
		{ cat $(BUILD)/cmp_top_smoke.log; exit 1; }
	@cat $(BUILD)/cmp_top_smoke.log
	@grep -q "PHASE1 SMOKE END" $(BUILD)/cmp_top_smoke.log || \
		{ echo "CMP PHASE-1 FAIL - see $(BUILD)/cmp_top_smoke.log"; exit 1; }
	@echo "CMP PHASE-1 PASS (compile + elaborate + reset)"

# ---------------------------------------------------------------
# Unified full-chip integration bench (cmp_top_env):
# OpenSPARCT1 iop + cmp_dram DDR env + jp_sjm JBus slave agents
# (j_sjm_4/j_sjm_5) + $sjm_* VPI (sjm.vpi, embedded at compile time)
# + $dispmon (runtime) + $init_jbus_model (runtime).
#
#   make -C port cmp-env-build
#   make -C port cmp-env-run
#
# SJM command files: the SJM C model (verif .../c/main.cc front_init)
# opens "sjm_<id>.cmd" in the *current directory* (or
# "<diag>_<id>.cmd" via +safari=<diag>); there is no per-id plusarg.
# cmp-env-run therefore cds into $(BUILD)/sjm_run with the default
# iss fixtures copied there.  Override per-diag by copying your own
# sjm_4.cmd / sjm_5.cmd into $(BUILD)/sjm_run before running.
# ---------------------------------------------------------------
ENV_SRC    := port/env/cmp_top_env.v
# Optional observation-only bench hooks (default empty, zero impact on regressions)
EXTRA_ENV_SRC  ?=
EXTRA_PLUSARGS ?=
EXTRA_TOP      ?=
# Port copy of verif/env/iss/pli/sjm/rtl/sjm.v with task-style $sjm_* calls
# (Icarus registers each name as a system task only; the legacy function-style
# "temp = $sjm_..." call sites do not elaborate).
SJM_RTL    := port/env/sjm_front.v
SJM_FIXDIR := verif/env/iss/pli/sjm/c
SJM_RUNDIR := $(BUILD)/sjm_run

# sjm.vpi (compile-time embed: passed to iverilog as -m; do NOT also
# pass -msjm to vvp - that double-registers the tasks).
$(ROOT)/port/pli/sjm/sjm.vpi: $(wildcard $(ROOT)/port/pli/sjm/*.cc) \
		$(wildcard $(ROOT)/port/pli/sjm/include/*.h) \
		$(ROOT)/port/pli/sjm/Makefile
	$(MAKE) -C $(ROOT)/port/pli/sjm

# init_jbus_model.vpi (runtime module; iverilog-vpi names the module
# after the source file: load with -m init_jbus_model_vpi)
IVERILOG_VPI ?= iverilog-vpi
$(ROOT)/port/pli/init_jbus_model_vpi.vpi: $(ROOT)/port/pli/init_jbus_model_vpi.c
	cd $(ROOT)/port/pli && $(IVERILOG_VPI) init_jbus_model_vpi.c

# dispmon.vpi (runtime module; rebuilt when its source changes)
$(ROOT)/port/pli/dispmon.vpi: $(ROOT)/port/pli/dispmon_vpi.c
	cd $(ROOT)/port/pli && $(IVERILOG_VPI) dispmon_vpi.c

# R2-P0-1: configuration fingerprint for the full-chip netlist.  File
# prerequisites cannot see flag VALUES: DIMM_DEFS, IOBDG_DEFS,
# L2MEM_DEF, EXTRA_DEFS, EXTRA_TOP, ENV_SRC, CMP_DRAM_F, SJM_RTL,
# EXTRA_ENV_SRC and the iverilog version all change the compile command
# without touching a prerequisite file, so a stale netlist would look up
# to date.  The stamp rewrites on every make (FORCE); cmp -s keeps the
# old mtime when the recorded args are byte-identical, so only a real
# configuration change rebuilds the 224MB netlist.  The tool version is
# evaluated at parse time ($(shell), not in the recipe) - the printf
# below single-quotes the whole arg string, so a recipe-time $() would
# land in the stamp as literal text.
# R4 (validate_r4.log [7]): a NORMAL prereq here is deliberate.  make
# -n prints the iverilog recipe on a quiesced tree (FORCE keeps the
# stamp always out of date and -n assumes it rebuilds) - that is an -n
# artifact, not a real cost; the order-only+rm alternative is broken:
# make snapshots the target mtime before prereq recipes run, so on a
# config change the stamp recipe deleted the netlist and make exited 0
# without rebuilding.  Real makes are correct in both directions with
# the normal prereq: config change -> stamp mv -> netlist out of date
# in the same make; quiesced tree -> stamp mtime untouched -> no
# rebuild.  The zero-rebuild check therefore runs a REAL make and
# greps for iverilog, plus make -n -o .cmp_env.args to prove no other
# rebuild edge exists.
IVERILOG_VER := $(shell $(IVERILOG) -V 2>/dev/null | head -1)
CMP_ENV_ARGS := top=$(TOP) smt=$(SMT) fpu=$(FPU) cores=$(CORES)$(if $(filter 1,$(VIS2_SUBSET)), vis2=1,) \
	dimm=$(DIMM_DEFS) iobdg=$(IOBDG_DEFS) l2mem=$(L2MEM_DEF) \
	axi=$(AXI_DRAM) axi_defs=$(AXI_MEM_DEFS) \
	extradefs=$(EXTRA_DEFS) extratop=$(EXTRA_TOP) rtlinc=$(RTL_INC) \
	env=$(ENV_SRC) cmpdram=$(CMP_DRAM_F) sjm=$(SJM_RTL) \
	extraenv=$(EXTRA_ENV_SRC) tool=$(IVERILOG_VER)

$(BUILD)/.cmp_env.args: FORCE
	@mkdir -p $(BUILD)
	@printf '%s\n' '$(CMP_ENV_ARGS)' > $@.tmp.$$$$ ; \
	if cmp -s $@.tmp.$$$$ $@; then rm -f $@.tmp.$$$$; else mv $@.tmp.$$$$ $@; fi

$(BUILD)/cmp_top_env.vvp: $(BUILD)/.cmp_env.args $(BUILD)/core1_rtl.f $(ROOT)/$(ENV_SRC) $(ROOT)/$(CMP_DRAM_F) \
		$(ROOT)/$(SJM_RTL) $(ROOT)/port/env/dram_be_adapter.v \
		$(ROOT)/port/pli/sjm/sjm.vpi $(ROOT)/port/env/tb_lsu_protocol.v \
		$(ROOT)/port/env/spi_rom_model.v \
		$(ROOT)/port/env/tap_clkcfg_drv.v \
		$(ROOT)/port/env/mem_backdoor.v $(ROOT)/port/env/monitor_min.v \
		$(AXI_MEM_PREREQS) \
		$(wildcard $(ROOT)/port/env/dram/*.v) \
		$(if $(EXTRA_ENV_SRC),$(ROOT)/$(EXTRA_ENV_SRC))
	# defines come before every source file: iverilog applies -D in
	# command-line order, and a define placed after a file does not reach it.
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) $(DIMM_DEFS) $(IOBDG_DEFS) \
		-DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT $(L2MEM_DEF) $(AXI_MEM_DEFS) $(EXTRA_DEFS) \
		-s cmp_top $(EXTRA_TOP) \
		-f $(BUILD)/core1_rtl.f \
		$(ENV_SRC) -f $(CMP_DRAM_F) $(SJM_RTL) $(AXI_MEM_SRCS) \
		port/env/mem_backdoor.v port/env/dram_be_adapter.v \
		port/env/monitor_min.v port/env/tb_lsu_protocol.v port/env/spi_rom_model.v port/env/tap_clkcfg_drv.v $(if $(EXTRA_ENV_SRC),$(ROOT)/$(EXTRA_ENV_SRC)) \
		-DIVPORT_NO_MON \
		-L $(ROOT)/port/pli/sjm -m sjm \
		-o $(BUILD)/cmp_top_env.vvp \
		-I. -Iport/tb -Iport/env -Iport/env/dram -Iverif/env/cmp
	# 6.1: verify the ACTUAL elaborated instance counts against the
	# requested configuration and emit the manifest.  A mismatch (or a
	# stale/mis-keyed netlist) fails the build here, not three hours
	# into a simulation lane.
	$(PYTHON) $(ROOT)/port/scripts/check_elab.py $@ \
		--cores $(CORES) --smt $(SMT) --fpu $(FPU) \
		--manifest $(BUILD)/config_manifest.txt

cmp-env-build: $(BUILD)/cmp_top_env.vvp \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi \
		$(ROOT)/port/pli/dispmon.vpi

# ---------------------------------------------------------------
# L2 16-way target full-chip build + 17-alias eviction gate (D3).
# Same full-chip env as cmp_top_env.vvp, but the target generated
# t1_l2_geometry.vh is first on the include path (L2_WAYS=16, 4 MiB
# tag/data geometry).  The default output image stays untouched.
# ---------------------------------------------------------------
L2T16_ENV_VVP := $(BUILD)/cmp_top_env_l2t16.vvp
$(L2T16_ENV_VVP): $(L2T16_HEADER) $(BUILD)/core1_rtl.f $(ROOT)/$(ENV_SRC) $(ROOT)/$(CMP_DRAM_F) \
		$(ROOT)/$(SJM_RTL) $(ROOT)/port/env/dram_be_adapter.v \
		$(ROOT)/port/pli/sjm/sjm.vpi $(ROOT)/port/env/tb_lsu_protocol.v \
		$(ROOT)/port/env/spi_rom_model.v \
		$(ROOT)/port/env/tap_clkcfg_drv.v \
		$(ROOT)/port/env/mem_backdoor.v $(ROOT)/port/env/monitor_min.v \
		$(AXI_MEM_PREREQS) \
		$(wildcard $(ROOT)/port/env/dram/*.v)
	cd $(ROOT) && $(IVERILOG) -g2005 -I$(L2T16_INC) $(RTL_INC) $(DIMM_DEFS) $(IOBDG_DEFS) \
		-DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT $(L2MEM_DEF) $(AXI_MEM_DEFS) $(EXTRA_DEFS) \
		-s cmp_top $(EXTRA_TOP) \
		-f $(BUILD)/core1_rtl.f \
		$(ENV_SRC) -f $(CMP_DRAM_F) $(SJM_RTL) $(AXI_MEM_SRCS) \
		port/env/mem_backdoor.v port/env/dram_be_adapter.v \
		port/env/monitor_min.v port/env/tb_lsu_protocol.v port/env/spi_rom_model.v port/env/tap_clkcfg_drv.v \
		-DIVPORT_NO_MON \
		-L $(ROOT)/port/pli/sjm -m sjm \
		-o $@ \
		-I. -Iport/tb -Iport/env -Iport/env/dram -Iverif/env/cmp
	$(PYTHON) $(ROOT)/port/scripts/check_elab.py $@ \
		--cores $(CORES) --smt $(SMT) --fpu $(FPU) \
		--manifest $(L2T16_INC)/config_manifest.txt

l2-16way-core-build: $(L2T16_ENV_VVP) \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi \
		$(ROOT)/port/pli/dispmon.vpi

L2T16_TIMEOUT ?= 1800
l2-16way-diag: $(L2T16_ENV_VVP) \
		$(BUILD)/diag/mem_evict17/mem_evict17.mem \
		$(BUILD)/diag/mem_evict17_rt/mem_evict17_rt.mem \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi $(ROOT)/port/pli/dispmon.vpi
	@mkdir -p $(SJM_RUNDIR) $(L2T16_INC)
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_4.cmd $(SJM_RUNDIR)/
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_5.cmd $(SJM_RUNDIR)/
	@echo "== l2-16way-diag capacity: 17 dirty aliases -> target write-backs=1 (12-way would be 5) =="
	@cd $(SJM_RUNDIR) && timeout --kill-after=10 $(L2T16_TIMEOUT) $(VVP) -n \
		-M $(ROOT)/port/pli -m dispmon \
		-M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(L2T16_ENV_VVP) \
		+boot_mem=$(BUILD)/diag/mem_evict17/mem_evict17.mem +threads=1 \
		+sjm_trigger_force=1200000 +no_smoke_finish +realmem +finish_on_diag +scb \
		+max_cycle=20000 +tb_lsu_protocol \
		> $(L2T16_INC)/mem_evict17.log 2>&1 || \
		{ tail -30 $(L2T16_INC)/mem_evict17.log; echo "L2-16WAY DIAG FAIL (capacity timeout/exit)"; exit 1; }
	@if grep -qE "$(CMP_ERR_RE)" $(L2T16_INC)/mem_evict17.log; then \
		grep -nE "$(CMP_ERR_RE)" $(L2T16_INC)/mem_evict17.log | head -10; \
		echo "L2-16WAY DIAG FAIL (capacity error line)"; exit 1; fi
	@grep -q "DIAG PASS (1 thread(s))" $(L2T16_INC)/mem_evict17.log || \
		{ tail -30 $(L2T16_INC)/mem_evict17.log; echo "L2-16WAY DIAG FAIL (capacity no PASS)"; exit 1; }
	@grep -q "SCB SUMMARY write-backs=1 words-checked=1 data-mismatch=0 mem-mismatch=0 overflow=0" $(L2T16_INC)/mem_evict17.log || \
		{ tail -30 $(L2T16_INC)/mem_evict17.log; echo "L2-16WAY DIAG FAIL (capacity write-back census != 1)"; exit 1; }
	@echo "L2-16WAY CAPACITY PASS: write-backs=1 (one dirty eviction for 17 aliases)"
	@echo "== l2-16way-diag round-trip: all 17 aliases read back after eviction =="
	@cd $(SJM_RUNDIR) && timeout --kill-after=10 $(L2T16_TIMEOUT) $(VVP) -n \
		-M $(ROOT)/port/pli -m dispmon \
		-M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(L2T16_ENV_VVP) \
		+boot_mem=$(BUILD)/diag/mem_evict17_rt/mem_evict17_rt.mem +threads=1 \
		+sjm_trigger_force=1200000 +no_smoke_finish +realmem +finish_on_diag +scb \
		+max_cycle=20000 +tb_lsu_protocol \
		> $(L2T16_INC)/mem_evict17_rt.log 2>&1 || \
		{ tail -30 $(L2T16_INC)/mem_evict17_rt.log; echo "L2-16WAY DIAG FAIL (roundtrip timeout/exit)"; exit 1; }
	@if grep -qE "$(CMP_ERR_RE)" $(L2T16_INC)/mem_evict17_rt.log; then \
		grep -nE "$(CMP_ERR_RE)" $(L2T16_INC)/mem_evict17_rt.log | head -10; \
		echo "L2-16WAY DIAG FAIL (roundtrip error line)"; exit 1; fi
	@grep -q "DIAG PASS (1 thread(s))" $(L2T16_INC)/mem_evict17_rt.log || \
		{ tail -30 $(L2T16_INC)/mem_evict17_rt.log; echo "L2-16WAY DIAG FAIL (roundtrip no PASS)"; exit 1; }
	@grep -q "SCB SUMMARY write-backs=17 words-checked=17 data-mismatch=0 mem-mismatch=0 overflow=0" $(L2T16_INC)/mem_evict17_rt.log || \
		{ tail -30 $(L2T16_INC)/mem_evict17_rt.log; echo "L2-16WAY DIAG FAIL (roundtrip write-back/check census)"; exit 1; }
	@echo "L2-16WAY DIAG PASS: capacity write-backs=1, round-trip 17/17 words checked"

# ---------------------------------------------------------------
# Round 61 part C: L2 data/tag path consistency across the four banks.
# port/diag/l2_bank4.s runs four sub-tests in one image:
#   A same tag+set, banks 0..3 (PA[7:6] = 0..3) with distinct values,
#     read back - the aliasing detector
#   B same bank+tag, four sets (PA[17]/PA[16] differ)
#   C cross-bank, same set, four different tags
#   D 32 congruent fills per bank force the dirty eviction of all four A
#     lines, then DRAM read-back - the write-back path of each bank
# The SAME image runs in the default 12-way env and the 16-way target
# env (the address->bank/set/tag mapping is identical; only the WAY
# count differs).  The verdict requires DIAG PASS and exactly the four
# clean write-backs (one per bank).
# ---------------------------------------------------------------
BANK4_MEM := $(BUILD)/diag/l2_bank4/l2_bank4.mem
BANK4_MAXCYCLE ?= 40000
l2-bank4: $(BUILD)/cmp_top_env.vvp $(L2T16_ENV_VVP) $(BANK4_MEM) \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi $(ROOT)/port/pli/dispmon.vpi
	@mkdir -p $(SJM_RUNDIR) $(L2T16_INC)
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_4.cmd $(SJM_RUNDIR)/
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_5.cmd $(SJM_RUNDIR)/
	@echo "== l2-bank4 12-way: sub-tests A/B/C/D =="
	@cd $(SJM_RUNDIR) && timeout --kill-after=10 $(L2T16_TIMEOUT) $(VVP) -n \
		-M $(ROOT)/port/pli -m dispmon \
		-M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(BUILD)/cmp_top_env.vvp \
		+boot_mem=$(BANK4_MEM) +threads=1 \
		+sjm_trigger_force=1200000 +no_smoke_finish +realmem +finish_on_diag +scb \
		+max_cycle=$(BANK4_MAXCYCLE) +tb_lsu_protocol \
		> $(BUILD)/l2_16way/l2_bank4_12way.log 2>&1 || \
		{ tail -30 $(BUILD)/l2_16way/l2_bank4_12way.log; echo "L2-BANK4 12WAY FAIL (exit/timeout)"; exit 1; }
	@if grep -qE "$(CMP_ERR_RE)" $(BUILD)/l2_16way/l2_bank4_12way.log; then \
		grep -nE "$(CMP_ERR_RE)" $(BUILD)/l2_16way/l2_bank4_12way.log | head -10; \
		echo "L2-BANK4 12WAY FAIL (error line above)"; exit 1; fi
	@grep -q "DIAG PASS (1 thread(s))" $(BUILD)/l2_16way/l2_bank4_12way.log || \
		{ tail -30 $(BUILD)/l2_16way/l2_bank4_12way.log; echo "L2-BANK4 12WAY FAIL (no PASS)"; exit 1; }
	@grep -q "SCB SUMMARY write-backs=4 words-checked=4 data-mismatch=0 mem-mismatch=0 overflow=0" $(BUILD)/l2_16way/l2_bank4_12way.log || \
		{ tail -30 $(BUILD)/l2_16way/l2_bank4_12way.log; echo "L2-BANK4 12WAY FAIL (write-back census != 4)"; exit 1; }
	@echo "L2-BANK4 12WAY PASS: 4 banks distinct, write-back census 4/4 clean"
	@echo "== l2-bank4 16-way target: same image =="
	@cd $(SJM_RUNDIR) && timeout --kill-after=10 $(L2T16_TIMEOUT) $(VVP) -n \
		-M $(ROOT)/port/pli -m dispmon \
		-M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(L2T16_ENV_VVP) \
		+boot_mem=$(BANK4_MEM) +threads=1 \
		+sjm_trigger_force=1200000 +no_smoke_finish +realmem +finish_on_diag +scb \
		+max_cycle=$(BANK4_MAXCYCLE) +tb_lsu_protocol \
		> $(BUILD)/l2_16way/l2_bank4_16way.log 2>&1 || \
		{ tail -30 $(BUILD)/l2_16way/l2_bank4_16way.log; echo "L2-BANK4 16WAY FAIL (exit/timeout)"; exit 1; }
	@if grep -qE "$(CMP_ERR_RE)" $(BUILD)/l2_16way/l2_bank4_16way.log; then \
		grep -nE "$(CMP_ERR_RE)" $(BUILD)/l2_16way/l2_bank4_16way.log | head -10; \
		echo "L2-BANK4 16WAY FAIL (error line above)"; exit 1; fi
	@grep -q "DIAG PASS (1 thread(s))" $(BUILD)/l2_16way/l2_bank4_16way.log || \
		{ tail -30 $(BUILD)/l2_16way/l2_bank4_16way.log; echo "L2-BANK4 16WAY FAIL (no PASS)"; exit 1; }
	@grep -q "SCB SUMMARY write-backs=4 words-checked=4 data-mismatch=0 mem-mismatch=0 overflow=0" $(BUILD)/l2_16way/l2_bank4_16way.log || \
		{ tail -30 $(BUILD)/l2_16way/l2_bank4_16way.log; echo "L2-BANK4 16WAY FAIL (write-back census != 4)"; exit 1; }
	@echo "L2-BANK4 16WAY PASS: 4 banks distinct, write-back census 4/4 clean"

regress-bank4: l2-bank4

# ---------------------------------------------------------------
# Round 62: VIS2 G2 closure diags (full-chip cmp_top_env, VIS2_SUBSET=1).
#   vis2_g2_smoke  - G2-a real L1/L2 CMP validation vehicle
#     (vis2_subset.s is NOT runnable in cmp_top_env: its operands sit in
#     the boot window .data and land in the zeroed RAM window through the
#     core's truncated 32-bit address; the smoke diag uses .drambuf +
#     membar #Sync instead - documented in round 62)
#   vis2_g2_fpu    - G2-b PEF/FEF four-combination legality
#   vis2_g2_dep    - G2-d BMASK->BSHUFFLE tight dependency + 2-thread
#     cross-thread isolation
#   vis2_g2_ecc    - G2-c ECC rollback vehicle, RED BY DESIGN: records the
#     measured gap (tt 0x63 observed once, correct retry result, but the
#     trap PC is the NEXT instruction and the destination FRF is already
#     committed at trap time).  Not in regress lanes; see round 62.
# ---------------------------------------------------------------
vis2-g2-diag: vis2-g2-ecc-diag
	@mkdir -p $(BUILD)/vis2g2
	@$(MAKE) -C $(ROOT)/port BUILD_ID=vis2g2 VIS2_SUBSET=1 \
		$(ROOT)/port/build/vis2g2/cmp_top_env.vvp \
		$(ROOT)/port/build/vis2g2/diag/vis2_g2_smoke/vis2_g2_smoke.mem \
		$(ROOT)/port/build/vis2g2/diag/vis2_g2_fpu/vis2_g2_fpu.mem \
		$(ROOT)/port/build/vis2g2/diag/vis2_g2_dep/vis2_g2_dep.mem
	@$(MAKE) -C $(ROOT)/port BUILD_ID=vis2g2 VIS2_SUBSET=1 cmp-diag \
		CMP_MEM=$(ROOT)/port/build/vis2g2/diag/vis2_g2_smoke/vis2_g2_smoke.mem \
		CMP_THREADS=4 CMP_LOG=$(ROOT)/port/build/vis2g2/vis2_g2_smoke.log \
		CMP_MAXCYCLE=52000 CMP_TIMEOUT=2400
	@$(MAKE) -C $(ROOT)/port BUILD_ID=vis2g2 VIS2_SUBSET=1 cmp-diag \
		CMP_MEM=$(ROOT)/port/build/vis2g2/diag/vis2_g2_fpu/vis2_g2_fpu.mem \
		CMP_THREADS=1 CMP_LOG=$(ROOT)/port/build/vis2g2/vis2_g2_fpu.log \
		CMP_MAXCYCLE=52000 CMP_TIMEOUT=2400
	@$(MAKE) -C $(ROOT)/port BUILD_ID=vis2g2 VIS2_SUBSET=1 cmp-diag \
		CMP_MEM=$(ROOT)/port/build/vis2g2/diag/vis2_g2_dep/vis2_g2_dep.mem \
		CMP_THREADS=2 CMP_LOG=$(ROOT)/port/build/vis2g2/vis2_g2_dep.log \
		CMP_MAXCYCLE=52000 CMP_TIMEOUT=2400
	@echo "VIS2-G2 DIAG PASS (smoke 4t + fpu 1t + dep 2t + ecc 1t)"

# G2-c vehicle.  Round-62 GREEN: per the UltraSPARC T1 Supplement D2.1
# ch.12 p.118 the FRF correctable-error trap of a non-store FP op is a
# DISRUPTING trap raised after the instruction completes - tpc=victim+4
# and the destination FRF committed at handler time are the documented
# original behavior.  The round-60 "RTL defect" reading was a wrong test
# expectation; the diag now verifies the spec-conformant shape (a wild
# or victim-precise PC and an uncommitted FRF both still fail) and is
# part of the vis2-g2-diag regression chain.
vis2-g2-ecc-diag:
	@$(MAKE) -C $(ROOT)/port BUILD_ID=vis2g2 VIS2_SUBSET=1 \
		$(ROOT)/port/build/vis2g2/diag/vis2_g2_ecc/vis2_g2_ecc.mem
	@$(MAKE) -C $(ROOT)/port BUILD_ID=vis2g2 VIS2_SUBSET=1 cmp-diag \
		CMP_MEM=$(ROOT)/port/build/vis2g2/diag/vis2_g2_ecc/vis2_g2_ecc.mem \
		CMP_THREADS=1 CMP_LOG=$(ROOT)/port/build/vis2g2/vis2_g2_ecc.log \
		CMP_MAXCYCLE=52000 CMP_TIMEOUT=2400

# G2-e closest approximation: 16-way L2 + VIS2 through the target env.
# There is NO harness that enables TSB_HW_EN inside the full-chip iop
# (TSB_HW_EN is a sparc parameter only wired through the small-SoC
# tb_soc_top lanes), so this is explicitly the 16-way+VIS2 half only.
vis2-g2-l2t16-diag:
	@$(MAKE) -C $(ROOT)/port BUILD_ID=vis2g2l2 VIS2_SUBSET=1 \
		$(ROOT)/port/build/vis2g2l2/cmp_top_env_l2t16.vvp \
		$(ROOT)/port/build/vis2g2l2/diag/vis2_g2_smoke/vis2_g2_smoke.mem
	@mkdir -p $(ROOT)/port/build/vis2g2l2/sjm_run
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_4.cmd $(ROOT)/$(SJM_FIXDIR)/sjm_5.cmd \
		$(ROOT)/port/build/vis2g2l2/sjm_run/
	@cd $(ROOT)/port/build/vis2g2l2/sjm_run && timeout --kill-after=10 2400 \
		vvp -n -M $(ROOT)/port/pli -m dispmon -M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(ROOT)/port/build/vis2g2l2/cmp_top_env_l2t16.vvp \
		+boot_mem=$(ROOT)/port/build/vis2g2l2/diag/vis2_g2_smoke/vis2_g2_smoke.mem \
		+threads=4 +sjm_trigger_force=1200000 +no_smoke_finish +realmem \
		+finish_on_diag +scb +max_cycle=52000 +tb_lsu_protocol \
		> $(ROOT)/port/build/vis2g2l2/l2t16_smoke.log 2>&1 || \
		{ tail -30 $(ROOT)/port/build/vis2g2l2/l2t16_smoke.log; echo "VIS2-G2 L2T16 FAIL (exit/timeout)"; exit 1; }
	@if grep -qE "$(CMP_ERR_RE)" $(ROOT)/port/build/vis2g2l2/l2t16_smoke.log; then \
		grep -nE "$(CMP_ERR_RE)" $(ROOT)/port/build/vis2g2l2/l2t16_smoke.log | head -10; \
		echo "VIS2-G2 L2T16 FAIL (error line above)"; exit 1; fi
	@grep -q "DIAG PASS (4 thread(s)): seen=00001111" $(ROOT)/port/build/vis2g2l2/l2t16_smoke.log || \
		{ tail -30 $(ROOT)/port/build/vis2g2l2/l2t16_smoke.log; echo "VIS2-G2 L2T16 FAIL (no 4-thread PASS)"; exit 1; }
	@echo "VIS2-G2 L2T16 PASS (16-way target L2 + VIS2 subset smoke, no TSB)"

# ---------------------------------------------------------------
# Round 62: OS-style page-table workload + TSB/TLB corner
# characterization (synthetic diagnostics; NOT an OS boot).
#   ospg_oswalk    software TSB walk hit/fallback measurement over 8K /
#     64K / 4M pages (W1)
#   ospg_tsb_idxw  TSB index width > 512 entries characterization (W2)
#   ospg_pgszill   512 KiB / 32 MiB illegality through the TSB walk
#     path - measured trap is tt 0x30 (data_access_exception), not
#     tt 0x10 (W3)
#   ospg_lockall   all-64-locked DTLB fill behaviour (W4, documented
#     measurement: the software data-in fill does NOT reject the
#     all-locked TLB; it overwrites slot 63)
# ---------------------------------------------------------------
OSPG_DIAGS := ospg_oswalk ospg_tsb_idxw ospg_pgszill ospg_lockall
ospg-diag: $(BUILD)/cmp_top_env.vvp \
		$(ROOT)/port/pli/init_jbus_model_vpi.vpi $(ROOT)/port/pli/dispmon.vpi \
		$(foreach d,$(OSPG_DIAGS),$(BUILD)/diag/$(d)/$(d).mem)
	@mkdir -p $(BUILD)/ospg_logs
	@for d in $(OSPG_DIAGS); do \
	  if [ "$$d" = "ospg_lockall" ]; then mc=80000; else mc=60000; fi; \
	  $(MAKE) -C $(ROOT)/port cmp-diag \
	    CMP_MEM=$(BUILD)/diag/$$d/$$d.mem \
	    CMP_THREADS=1 CMP_LOG=$(BUILD)/ospg_logs/$$d.log \
	    CMP_MAXCYCLE=$$mc CMP_TIMEOUT=2400 || exit 1; \
	done
	@echo "OSPG-DIAG PASS (synthetic OS-style page-table workload + TSB corners; NOT an OS boot)"

ospg-unit: tsb-walker-unit tsb-tlu-bridge-unit tsb-tlb-fill-unit tsb-tlu-unit-unit
	@echo "OSPG-UNIT PASS (existing TSB walker/bridge/TLB-fill unit cross-checks)"

regress-ospg: ospg-unit ospg-diag
	@echo "REGRESSION PASS (ospg: hardware-walker unit cross-checks + full-chip OS-style page-table and TSB corner diagnostics)"

# ---------------------------------------------------------------
# D3 target 16-way board-SoC synth/PnR flow (target header first).
# This target lane is kept separate from the default R45/R47 board
# build tree.  Note: the current t1_soc_fpga_top board wrapper contains
# t1_cmp (sparc core) + t1_iob/t1_axi_mem and does NOT instantiate
# iop/sctag/scdata; target-header inclusion proves the synthesis flow
# and yields a comparable board netlist, while actual 16-way L2
# placement/timing still requires a full-iop harness (honest gap).
# ---------------------------------------------------------------
L2T16_SOC_BUILD := $(BUILD)/l2_16way/soc_fpga
L2T16_SOC_YS    := $(L2T16_SOC_BUILD)/soc_fpga.ys
L2T16_SOC_JSON  := $(L2T16_SOC_BUILD)/soc_fpga.json
L2T16_SOC_PNR   := $(L2T16_SOC_BUILD)/soc_fpga.pnr.json
L2T16_SOC_REPORT := $(L2T16_SOC_BUILD)/soc_fpga.report.json
L2T16_SOC_SEED  ?= 2
L2T16_SOC_PNR_FLAGS ?= $(SOC_FPGA_PNR_FLAGS)

$(L2T16_SOC_YS): $(ROOT)/port/scripts/gen_fpga_ys.py \
		$(ROOT)/port/scripts/adff_sync.v \
		$(ROOT)/port/scripts/flist_common.py \
		$(L2T16_HEADER) $(SOC_FPGA_SRCS) \
		$(wildcard $(ROOT)/design/sys/iop/sparc/xst/sparc.flist) \
		$(wildcard $(ROOT)/port/fpga/mem/t1mem_*_core_fpga.v)
	@mkdir -p $(L2T16_SOC_BUILD)
	$(PYTHON) $(ROOT)/port/scripts/gen_fpga_ys.py \
		--root $(ROOT) \
		--top t1_soc_fpga_top \
		--synth $(FPGA_TARGET) \
		--family gw5a \
		--nowidelut \
		--sync-reset \
		--prepend-incdir $(L2T16_INC) \
		--json $(L2T16_SOC_JSON) \
		--extra design/sys/iop/common/rtl/t1_reset_ctl.v \
		$(foreach f,$(SOC_SRCS),--extra $(f)) \
		--extra port/fpga/t1_soc_fpga_top.v \
		$(foreach d,$(SOC_FPGA_CONFIG_NAMES),--define $(d)) \
		-o $(L2T16_SOC_YS)

l2-16way-soc-flist: $(L2T16_SOC_YS)
	@grep -q '^`define L2_WAYS 16' $(L2T16_HEADER) || \
		{ echo "L2T16 SOC FLIST FAIL: target header missing L2_WAYS=16"; exit 1; }
	@grep -q -- "-I$(L2T16_INC)" $(L2T16_SOC_YS) || \
		{ echo "L2T16 SOC FLIST FAIL: target include dir missing from Yosys script"; exit 1; }
	@echo "L2T16 SOC FLIST PASS ($(L2T16_SOC_YS); target include dir first)"

$(L2T16_SOC_JSON): $(L2T16_SOC_YS)
	cd $(ROOT) && $(FPGA_YOSYS) -q -l $(L2T16_SOC_BUILD)/synth.log \
		-s $(L2T16_SOC_YS)
	@test -s $(L2T16_SOC_JSON) || \
		{ tail -60 $(L2T16_SOC_BUILD)/synth.log; echo "L2T16 SOC SYNTH FAIL: no JSON"; exit 1; }
	@grep -q "=== t1_soc_fpga_top ===" $(L2T16_SOC_BUILD)/synth.log || \
		{ tail -60 $(L2T16_SOC_BUILD)/synth.log; echo "L2T16 SOC SYNTH FAIL: top stat missing"; exit 1; }
	@echo "L2T16 SOC SYNTH PASS (target header flow -> $(L2T16_SOC_JSON))"

l2-16way-soc-synth: l2-16way-soc-flist $(L2T16_SOC_JSON)

$(L2T16_SOC_PNR): $(L2T16_SOC_JSON) $(SOC_FPGA_CST) $(SOC_FPGA_SDC)
	cd $(ROOT) && $(NEXTPNR) \
		--device $(FPGA_DEVICE) \
		--vopt family=$(FPGA_FAMILY) \
		--vopt disable_gp_clock_routing \
		--json $(L2T16_SOC_JSON) \
		--vopt cst=$(SOC_FPGA_CST) \
		--sdc $(SOC_FPGA_SDC) \
		--write $(L2T16_SOC_PNR) \
		--log $(L2T16_SOC_BUILD)/pnr.log \
		--threads $(JOBS) $(L2T16_SOC_PNR_FLAGS) \
		--seed $(L2T16_SOC_SEED) \
		--report $(L2T16_SOC_REPORT)
	@test -s $(L2T16_SOC_PNR) || { tail -60 $(L2T16_SOC_BUILD)/pnr.log; exit 1; }
	@echo "L2T16 SOC PNR ARTIFACT PASS ($(L2T16_SOC_PNR) seed=$(L2T16_SOC_SEED)); run l2-16way-soc-timing-signoff for timing signoff"

l2-16way-soc-pnr: $(L2T16_SOC_PNR)

# Same strict signoff gate as the baseline board lane (round 57): the
# expected clock frequencies are pinned independently of the report, the
# critical path is selected by slack (not raw delay), and the netlist,
# constraints, tool versions and build configuration are hashed.  The
# target 16-way geometry header is part of the build configuration.
l2-16way-soc-timing-signoff: $(L2T16_SOC_PNR)
	$(PYTHON) $(ROOT)/port/scripts/soc_timing_signoff.py \
		$(L2T16_SOC_REPORT) \
		$(SOC_SIGNOFF_REQUIRE) \
		--strict --allow-missing-hold \
		--netlist $(L2T16_SOC_PNR) \
		--sdc $(SOC_FPGA_SDC) \
		--cst $(SOC_FPGA_CST) \
		--build-config $(L2T16_SOC_YS) \
		--build-config $(L2T16_HEADER) \
		--tool "$$($(FPGA_YOSYS) -V 2>&1 | head -1) / $$($(NEXTPNR) --version 2>&1 | head -1)" \
		--json-out $(L2T16_SOC_BUILD)/soc_timing_signoff.json \
		--label l2-16way-soc

# ---------------------------------------------------------------
# D3 target 16-way L2 synthesis gate (target header first).
# The board SoC top (t1_soc_fpga_top) deliberately does not include
# sctag/scdata/L2 arrays: one 16-way scdata bank alone synthesizes to
# 144 DPX9B vs 108 for 12-way, and four banks plus tags cannot fit the
# board's 340 BSRAMs alongside the core.  These block tops therefore
# prove target 16-way L2 RTL synthesizes to Gowin cells with the target
# geometry header active; board-level PnR timing remains the separate
# l2-16way-soc-* flow above (same board netlist scope as baseline).
# ---------------------------------------------------------------
L2T16_L2_BUILD       := $(BUILD)/l2_16way/l2_synth
L2T16_L2_FLIST       := $(ROOT)/port/fpga/l2_target_synth.flist
L2T16_L2_SCDATA_YS   := $(L2T16_L2_BUILD)/scdata_subbank.ys
L2T16_L2_SCDATA_JSON := $(L2T16_L2_BUILD)/scdata_subbank.json
L2T16_L2_SCTAG_YS    := $(L2T16_L2_BUILD)/sctag.ys
L2T16_L2_SCTAG_JSON  := $(L2T16_L2_BUILD)/sctag.json
L2T16_L2_SRCS        := $(addprefix $(ROOT)/,$(shell cat $(L2T16_L2_FLIST)))

$(L2T16_L2_SCDATA_YS): $(ROOT)/port/scripts/gen_fpga_ys.py \
		$(ROOT)/port/scripts/flist_common.py $(L2T16_HEADER) \
		$(L2T16_L2_FLIST) $(L2T16_L2_SRCS)
	@mkdir -p $(L2T16_L2_BUILD)
	$(PYTHON) $(ROOT)/port/scripts/gen_fpga_ys.py \
		--root $(ROOT) --flist $(L2T16_L2_FLIST) \
		--top scdata_subbank --synth gowin --family gw5a --nowidelut \
		--prepend-incdir $(L2T16_INC) --json $(L2T16_L2_SCDATA_JSON) \
		-o $@

$(L2T16_L2_SCTAG_YS): $(ROOT)/port/scripts/gen_fpga_ys.py \
		$(ROOT)/port/scripts/flist_common.py $(L2T16_HEADER) \
		$(L2T16_L2_FLIST) $(L2T16_L2_SRCS)
	@mkdir -p $(L2T16_L2_BUILD)
	$(PYTHON) $(ROOT)/port/scripts/gen_fpga_ys.py \
		--root $(ROOT) --flist $(L2T16_L2_FLIST) \
		--top sctag --synth gowin --family gw5a --nowidelut \
		--prepend-incdir $(L2T16_INC) --json $(L2T16_L2_SCTAG_JSON) \
		-o $@

$(L2T16_L2_SCDATA_JSON): $(L2T16_L2_SCDATA_YS)
	cd $(ROOT) && $(FPGA_YOSYS) -q -l $(L2T16_L2_BUILD)/scdata_subbank.log \
		-s $(L2T16_L2_SCDATA_YS)

$(L2T16_L2_SCTAG_JSON): $(L2T16_L2_SCTAG_YS)
	cd $(ROOT) && $(FPGA_YOSYS) -q -l $(L2T16_L2_BUILD)/sctag.log \
		-s $(L2T16_L2_SCTAG_YS)

l2-16way-l2-synth: $(L2T16_L2_SCDATA_JSON) $(L2T16_L2_SCTAG_JSON)
	@test -s $(L2T16_L2_SCDATA_JSON) || \
		{ tail -60 $(L2T16_L2_BUILD)/scdata_subbank.log; echo "L2T16 L2 SYNTH FAIL: no scdata JSON"; exit 1; }
	@test -s $(L2T16_L2_SCTAG_JSON) || \
		{ tail -60 $(L2T16_L2_BUILD)/sctag.log; echo "L2T16 L2 SYNTH FAIL: no sctag JSON"; exit 1; }
	@grep -q "=== scdata_subbank ===" $(L2T16_L2_BUILD)/scdata_subbank.log || \
		{ tail -60 $(L2T16_L2_BUILD)/scdata_subbank.log; echo "L2T16 L2 SYNTH FAIL: scdata top stat missing"; exit 1; }
	@grep -q "=== sctag ===" $(L2T16_L2_BUILD)/sctag.log || \
		{ tail -60 $(L2T16_L2_BUILD)/sctag.log; echo "L2T16 L2 SYNTH FAIL: sctag top stat missing"; exit 1; }
	@grep -q "data_array_3" $(L2T16_L2_SCDATA_JSON) || \
		{ echo "L2T16 L2 SYNTH FAIL: target scdata 4th slice missing"; exit 1; }
	@echo "L2T16 L2 SYNTH PASS (target 16-way scdata_subbank + sctag Gowin synthesis)"

# Unit check of the functional DIMM (dimm_mem.v): DDR-command-path
# write + read-back against the local array.
dimm-unit:
	cd $(ROOT) && $(IVERILOG) -g2005 $(RTL_INC) -s dimm_unit_tb \
		port/env/dram/dimm_mem.v port/env/dram/dimm_unit_tb.v \
		-o $(BUILD)/dimm_unit.vvp
	cd $(ROOT) && $(VVP) $(BUILD)/dimm_unit.vvp | tee $(BUILD)/dimm_unit.log
	@grep -q "DIMM UNIT PASS" $(BUILD)/dimm_unit.log || \
		{ echo "DIMM UNIT FAIL"; exit 1; }

cmp-env-run: $(BUILD)/cmp_top_env.vvp $(ROOT)/port/pli/init_jbus_model_vpi.vpi $(ROOT)/port/pli/dispmon.vpi
	@mkdir -p $(SJM_RUNDIR)
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_4.cmd $(SJM_RUNDIR)/
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_5.cmd $(SJM_RUNDIR)/
	@cp -u $(ROOT)/port/env/mem.image $(SJM_RUNDIR)/
	@# also honour explicit +mem.image / +sjm_cmd overrides below
	@# +sjm_trigger_force forces the SJM start (see cmp_top_env.v: the CTU
	@# chain that deasserts jbus_grst_l is not exercised yet in bring-up).
	@# P0-1b: timeout raised 120 -> 1200.  Post-zero-fill the boot thread
	@# executes its trap/reset loop through io-routed ifetch roundtrips
	@# (~2k time units per instruction under SJM noise) instead of sliding
	@# X garbage; sim time accumulates ~4x slower and 120s wall only
	@# reached t=5.1M of the 20M smoke window.  Measured: clean PASS at
	@# t=20000000 in ~510s wall with zero L2_DATA_ERR.
	cd $(SJM_RUNDIR) && timeout 1200 $(VVP) -n \
		-M $(ROOT)/port/pli -m dispmon \
		-M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(BUILD)/cmp_top_env.vvp $(SJM_PLUSARGS) +sjm_trigger_force=1200000 \
		> $(BUILD)/cmp_top_env_smoke.log 2>&1 || \
		{ cat $(BUILD)/cmp_top_env_smoke.log; exit 1; }
	@cat $(BUILD)/cmp_top_env_smoke.log
	@grep -q "CMP-ENV SMOKE END" $(BUILD)/cmp_top_env_smoke.log || \
		{ echo "CMP-ENV FAIL - see $(BUILD)/cmp_top_env_smoke.log"; exit 1; }
	@echo "CMP-ENV PASS (full chip + DDR + SJM 4/5 + POR)"


# ---------------------------------------------------------------
# Image-driven run of the full chip through the real L2.
#   make -C port cmp-diag CMP_MEM=port/build/diag/mem_dump/mem_dump.mem
# Checks: DIAG PASS present, and no bench/backend error line anywhere.
# ---------------------------------------------------------------
CMP_MEM      ?=
CMP_THREADS  ?= 1
CMP_MAXCYCLE ?= 300000
CMP_TIMEOUT  ?= 1800
CMP_LOG      ?= $(BUILD)/cmp_run.log
# R2-P0-3: L2_DATA_ERR (scdata way-select X, scdata.v:560) and WATCHDOG
# are the two historically most common failure modes; both must fail any
# run that shows them, positive or negative - a negative diag must fail
# on its own verdict, not by hanging or corrupting L2 data.
CMP_ERR_RE   := BENCH ERROR|with full queue|writeback busy|writeback abandoned|outside map|DIAG FAIL|WB ERROR|SCB FAIL|L2_DATA_ERR|WATCHDOG|TBPROTO] ERROR|DRAIN TIMEOUT|STB RESIDUE|legacy drain FIFO full
# Negative-runner twin: the DIAG FAIL verdict is the EXPECTED outcome there,
# so its bench-error grep must exclude it (the explicit verdict greps in
# cmp-diag-neg pin the outcome instead).
CMP_ERR_RE_NEG := BENCH ERROR|with full queue|writeback busy|writeback abandoned|outside map|WB ERROR|SCB FAIL|L2_DATA_ERR|WATCHDOG|TBPROTO] ERROR|DRAIN TIMEOUT|STB RESIDUE|legacy drain FIFO full
# R2 item 4: responder mode for cmp-diag/cmp-diag-neg.  proto (default)
# runs the modern protocol responder (+tb_lsu_protocol); legacy selects
# the frozen force-based boot responder (original DDR/JBus/SJM path).
CMP_MODE     ?= proto

# R2-P0-1 fallout: this used to be a (broken) pattern rule,
# `$(BUILD)/diag/%/%.mem: $(ROOT)/port/diag/%.s` - a pattern-rule target
# carries ONE wildcard %, so the second % was a literal and the rule
# never matched anything.  The images only ever appeared through
# standalone `make diag-build` runs, which was enough while BUILD was
# the flat port/build.  With per-configuration build dirs the
# regressions need the images in $(BUILD), so generate one explicit
# rule per port/diag/*.s and pass -o: the .mem lands where make
# expects it, and a script edit now also rebuilds the image.
define diag_mem_rule
$(BUILD)/diag/$(1)/$(1).mem: $(ROOT)/port/diag/$(1).s \
		$(ROOT)/port/scripts/build_diag.py $(ROOT)/port/scripts/diag2hex.py \
		$(ROOT)/port/scripts/t1boot_min.s $(ROOT)/port/scripts/t1boot.ld \
		$(wildcard $(ROOT)/port/scripts/t1boot_shim/*)
	@mkdir -p $$(dir $$@)
	$$(PYTHON) $$(ROOT)/port/scripts/build_diag.py $$< -o $$@
endef
$(foreach n,$(basename $(notdir $(wildcard $(ROOT)/port/diag/*.s))),\
  $(eval $(call diag_mem_rule,$(n))))

cmp-diag: $(BUILD)/cmp_top_env.vvp $(ROOT)/port/pli/init_jbus_model_vpi.vpi $(ROOT)/port/pli/dispmon.vpi
	@test -n "$(CMP_MEM)" || { echo "cmp-diag: CMP_MEM=<image.mem> is required"; exit 2; }
	@test -f $(CMP_MEM) || { echo "cmp-diag: no such image $(CMP_MEM)"; exit 2; }
	@mkdir -p $(SJM_RUNDIR) $(dir $(CMP_LOG))
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_4.cmd $(SJM_RUNDIR)/
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_5.cmd $(SJM_RUNDIR)/
	@echo "== cmp-diag $(notdir $(CMP_MEM)) threads=$(CMP_THREADS) max_cycle=$(CMP_MAXCYCLE)"
	cd $(SJM_RUNDIR) && timeout --kill-after=10 $(CMP_TIMEOUT) $(VVP) -n \
		-M $(ROOT)/port/pli -m dispmon \
		-M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(BUILD)/cmp_top_env.vvp \
		+boot_mem=$(CMP_MEM) +threads=$(CMP_THREADS) \
		+sjm_trigger_force=1200000 +no_smoke_finish +realmem +finish_on_diag +scb \
		+max_cycle=$(CMP_MAXCYCLE) $(if $(filter legacy,$(CMP_MODE)),,+tb_lsu_protocol) $(EXTRA_PLUSARGS) \
		> $(CMP_LOG) 2>&1 || \
		{ tail -30 $(CMP_LOG); echo "CMP-DIAG FAIL (exit or timeout, log $(CMP_LOG))"; exit 1; }
	@if grep -qE "$(CMP_ERR_RE)" $(CMP_LOG); then \
		grep -nE "$(CMP_ERR_RE)" $(CMP_LOG) | head -10; \
		echo "CMP-DIAG FAIL (error line above, log $(CMP_LOG))"; exit 1; fi
	@grep -q "DIAG PASS ($(CMP_THREADS) thread(s))" $(CMP_LOG) || \
		{ tail -30 $(CMP_LOG); echo "CMP-DIAG FAIL (no DIAG PASS verdict for $(CMP_THREADS) thread(s), log $(CMP_LOG))"; exit 1; }
	@printf "CMP-DIAG PASS: %s  write-backs=%s  log=%s\n" "$(notdir $(CMP_MEM))" \
		"$$(grep -c '^\[cmp_top_env\] WB ch=' $(CMP_LOG) || true)" "$(CMP_LOG)"

# ---------------------------------------------------------------
# Negative twin of cmp-diag: the image MUST end in a bad trap.
#   make -C port cmp-diag-neg CMP_MEM=port/build/diag/st_badchk/st_badchk.mem
# Requires the full "DIAG FAIL (N thread(s))" verdict (a per-thread fail
# line alone is not a verdict), rejects any DIAG PASS, and still fails on
# every bench-side error line.  A silent pass-through here would let every
# later negative regression report green.
# ---------------------------------------------------------------
cmp-diag-neg: $(BUILD)/cmp_top_env.vvp $(ROOT)/port/pli/init_jbus_model_vpi.vpi $(ROOT)/port/pli/dispmon.vpi
	@test -n "$(CMP_MEM)" || { echo "cmp-diag-neg: CMP_MEM=<image.mem> is required"; exit 2; }
	@test -f $(CMP_MEM) || { echo "cmp-diag-neg: no such image $(CMP_MEM)"; exit 2; }
	@mkdir -p $(SJM_RUNDIR) $(dir $(CMP_LOG))
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_4.cmd $(SJM_RUNDIR)/
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_5.cmd $(SJM_RUNDIR)/
	@echo "== cmp-diag-neg $(notdir $(CMP_MEM)) threads=$(CMP_THREADS) max_cycle=$(CMP_MAXCYCLE)"
	cd $(SJM_RUNDIR) && timeout --kill-after=10 $(CMP_TIMEOUT) $(VVP) -n \
		-M $(ROOT)/port/pli -m dispmon \
		-M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(BUILD)/cmp_top_env.vvp \
		+boot_mem=$(CMP_MEM) +threads=$(CMP_THREADS) \
		+sjm_trigger_force=1200000 +no_smoke_finish +realmem +finish_on_diag +scb \
		+max_cycle=$(CMP_MAXCYCLE) $(if $(filter legacy,$(CMP_MODE)),,+tb_lsu_protocol) $(EXTRA_PLUSARGS) \
		> $(CMP_LOG) 2>&1 || \
		{ tail -30 $(CMP_LOG); echo "CMP-DIAG-NEG FAIL (exit or timeout, log $(CMP_LOG))"; exit 1; }
	@grep -q "DIAG FAIL ($(CMP_THREADS) thread(s))" $(CMP_LOG) || \
		{ tail -30 $(CMP_LOG); echo "CMP-DIAG-NEG FAIL (no DIAG FAIL verdict for $(CMP_THREADS) thread(s), log $(CMP_LOG))"; exit 1; }
	@if grep -q "DIAG PASS (" $(CMP_LOG); then \
		echo "CMP-DIAG-NEG FAIL (diag PASSED - negative vehicle is broken, log $(CMP_LOG))"; exit 1; fi
	@if grep -qE "$(CMP_ERR_RE_NEG)" $(CMP_LOG); then \
		grep -nE "$(CMP_ERR_RE_NEG)" $(CMP_LOG) | head -10; \
		echo "CMP-DIAG-NEG FAIL (bench error line above, log $(CMP_LOG))"; exit 1; fi
	@printf "CMP-DIAG-NEG PASS: %s fails as expected  log=%s\n" "$(notdir $(CMP_MEM))" "$(CMP_LOG)"

# ---------------------------------------------------------------
# Round-30 fatal-injection harness: the image's memory traffic MUST
# wedge the AXI backend observably.  PASS conditions, all required:
#   1. at least one "[cmp_top_env] MEMFATAL ch=" line (the exported
#      error interface fired),
#   2. NO "DIAG PASS" verdict (the machine must not continue unaware),
#   3. vvp exits on its own (watchdog $finish) within CMP_TIMEOUT -
#      the wedge is a hang-by-design, not a sim explosion,
#   4. no bench-internal error lines other than the expected
#      WATCHDOG/DRAIN TIMEOUT consequences of the intended wedge.
# Used by regress-axi-stress with +axi_werr_pct=100 (permanent write
# error: bounded retry exhausts, fatal wedge).  The disposal contract
# of record is in port/rtl/t1_axi_mem.v / t1_axi_line_master.v.
# ---------------------------------------------------------------
cmp-diag-memfatal: $(BUILD)/cmp_top_env.vvp $(ROOT)/port/pli/init_jbus_model_vpi.vpi $(ROOT)/port/pli/dispmon.vpi
	@test -n "$(CMP_MEM)" || { echo "cmp-diag-memfatal: CMP_MEM=<image.mem> is required"; exit 2; }
	@test -f $(CMP_MEM) || { echo "cmp-diag-memfatal: no such image $(CMP_MEM)"; exit 2; }
	@mkdir -p $(SJM_RUNDIR) $(dir $(CMP_LOG))
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_4.cmd $(SJM_RUNDIR)/
	@cp -u $(ROOT)/$(SJM_FIXDIR)/sjm_5.cmd $(SJM_RUNDIR)/
	@echo "== cmp-diag-memfatal $(notdir $(CMP_MEM)) threads=$(CMP_THREADS) max_cycle=$(CMP_MAXCYCLE)"
	cd $(SJM_RUNDIR) && timeout --kill-after=10 $(CMP_TIMEOUT) $(VVP) -n \
		-M $(ROOT)/port/pli -m dispmon \
		-M $(ROOT)/port/pli -m init_jbus_model_vpi \
		$(BUILD)/cmp_top_env.vvp \
		+boot_mem=$(CMP_MEM) +threads=$(CMP_THREADS) \
		+sjm_trigger_force=1200000 +no_smoke_finish +realmem +finish_on_diag +scb \
		+max_cycle=$(CMP_MAXCYCLE) $(if $(filter legacy,$(CMP_MODE)),,+tb_lsu_protocol) $(EXTRA_PLUSARGS) \
		> $(CMP_LOG) 2>&1 || \
		{ tail -30 $(CMP_LOG); echo "CMP-DIAG-MEMFATAL FAIL (exit or timeout - wedge should end at watchdog, log $(CMP_LOG))"; exit 1; }
	@grep -q "MEMFATAL ch=" $(CMP_LOG) || \
		{ tail -30 $(CMP_LOG); echo "CMP-DIAG-MEMFATAL FAIL (no MEMFATAL line - fatal injection did not reach the error interface, log $(CMP_LOG))"; exit 1; }
	@if grep -q "DIAG PASS (" $(CMP_LOG); then \
		echo "CMP-DIAG-MEMFATAL FAIL (diag PASSED despite memory fatal - machine ran unaware, log $(CMP_LOG))"; exit 1; fi
	@printf "CMP-DIAG-MEMFATAL PASS: %s wedged observably (%s fatal line(s))  log=%s\n" \
		"$(notdir $(CMP_MEM))" "$$(grep -c 'MEMFATAL ch=' $(CMP_LOG) || true)" "$(CMP_LOG)"

clean:
	rm -rf $(BUILD)
