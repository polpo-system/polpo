
# x86 host: bin/x86/loksh.  ARM: bin/arm/loksh, run through qemu-arm unless
# this machine is ARM.

X86 = bin/x86/loksh

HOSTARCH := $(shell uname -m)
ifneq ($(filter arm% aarch64,$(HOSTARCH)),)
ARM = bin/arm/loksh
ACOMPILE = $(ARM) compiler.Compile
APORTIA = $(ARM) portia.Build
ARMV7 = bin/armv7/loksh
else
ARM = qemu-arm bin/arm/loksh
ACOMPILE = $(X86) acompiler.Compile
APORTIA = $(X86) portia.Build /arm
ARMV7 = qemu-arm bin/armv7/loksh
endif

ifneq ($(filter riscv32,$(HOSTARCH)),)
RISCV = bin/riscv/loksh
else
RISCV = qemu-riscv32 bin/riscv/loksh
endif

# qemu-riscv64 -B: the guest's memory 4 GB away from qemu's own heap, which Linux places anywhere in the
# first GB of a static program (the guest's heap would run into it)
ifneq ($(filter riscv64,$(HOSTARCH)),)
RISCV64 = bin/riscv64/loksh
else
RISCV64 = qemu-riscv64 -B 0x100000000 bin/riscv64/loksh
endif

# qemu-aarch64 -B: as for riscv64
ifneq ($(filter aarch64 arm64,$(HOSTARCH)),)
AARCH64 = bin/aarch64/loksh
else
AARCH64 = qemu-aarch64 -B 0x100000000 bin/aarch64/loksh
endif

# x86-64 runs on an x86-64 machine itself; qemu-x86_64 -B elsewhere, as for riscv64
ifneq ($(filter x86_64 amd64,$(HOSTARCH)),)
AMD64 = bin/amd64/loksh
else
AMD64 = qemu-x86_64 -B 0x100000000 bin/amd64/loksh
endif

ifneq ($(filter mips,$(HOSTARCH)),)
MIPS = bin/mips/loksh
else
MIPS = qemu-mipsel bin/mips/loksh
endif

# uname -m says mips for both byte orders: "ab" as a 16-bit word tells them apart
HOSTORDER := $(shell printf ab | od -An -tx2 | tr -d ' ')
ifeq ($(HOSTARCH)$(HOSTORDER),mips6162)
MIPSBE = bin/mipsbe/loksh
else
MIPSBE = qemu-mips bin/mipsbe/loksh
endif

ifneq ($(filter ppc,$(HOSTARCH)),)
PPC = bin/ppc/loksh
else
PPC = qemu-ppc bin/ppc/loksh
endif
ifneq ($(filter m68k,$(HOSTARCH)),)
M68K = bin/m68k/loksh
else
M68K = qemu-m68k -cpu m68040 bin/m68k/loksh
endif

# ---- x86 ----

fast:
		$(X86) < tools/build.Tool

# the Display and Input of the desktop: xterm sixel or X11, the packages display-sixel and
# display-x11; portia builds the one asked for, replaces the other and records it
#sixel:
#		$(X86) compiler.Compile /x src/desktop/POLPO.SXL.Display.Mod
#		$(X86) compiler.Compile /s src/desktop/POLPO.SXL.Input.Mod
#
#x11:
#		$(X86) compiler.Compile /x src/desktop/POLPO.Display.Mod
#		$(X86) compiler.Compile /s src/desktop/POLPO.Input.Mod

sixel:
		$(X86) portia.Build /y display-sixel

x11:
		$(X86) portia.Build /y display-x11

# ---- ARM ----

# cross compile the ARM system on x86
arm:
		$(X86) < tools/arm-cross.Tool
		$(X86) < tools/arm.Tool
		mv bin/arm/loksh.new bin/arm/loksh

# build the ARM system with the ARM compiler: natively on ARM, under qemu-arm elsewhere
arm-native:
		$(ARM) < tools/arm.Tool
		mv bin/arm/loksh.new bin/arm/loksh

# start the ARM desktop / console
arm-run:
		$(ARM) System.Init

arm-shell:
		$(ARM)

# select the ARM Display and Input: xterm sixel or X11 (portia: natively on ARM, cross on x86)
#arm-sixel:
#		$(ACOMPILE) /x src/desktop/POLPO.SXL.Display.Mod
#		$(ACOMPILE) /s src/desktop/POLPO.SXL.Input.Mod
#
#arm-x11:
#		$(ACOMPILE) /x src/desktop/POLPO.Display.Mod
#		$(ACOMPILE) /s src/desktop/POLPO.Input.Mod

arm-sixel:
		$(APORTIA) /y display-sixel

arm-x11:
		$(APORTIA) /y display-x11

# ---- RISC-V (RV32) ----

# cross compile the RISC-V system on x86
riscv:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/riscv.Tool
		mv bin/riscv/loksh.new bin/riscv/loksh

# build the RISC-V system with the RISC-V compiler: natively on RV32, under qemu-riscv32 elsewhere
riscv-native:
		$(RISCV) < tools/riscv.Tool
		mv bin/riscv/loksh.new bin/riscv/loksh

# start the RISC-V desktop / console (qemu-riscv32 unless this machine is RV32)
riscv-run:
		$(RISCV) System.Init

riscv-shell:
		$(RISCV)

# select the Display and Input: xterm sixel or X11 (portia, cross on x86)
riscv-sixel:
		$(X86) portia.Build /riscv /y display-sixel

riscv-x11:
		$(X86) portia.Build /riscv /y display-x11

# ---- RISC-V 64 (RV64 code, 32-bit addresses) ----

# cross compile the RISC-V 64 system on x86
riscv64:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/riscv64.Tool
		mv bin/riscv64/loksh.new bin/riscv64/loksh

# build the RISC-V 64 system with its own compiler: natively on RV64, under qemu-riscv64 elsewhere
riscv64-native:
		$(RISCV64) < tools/riscv64.Tool
		mv bin/riscv64/loksh.new bin/riscv64/loksh

# start the RISC-V 64 desktop / console (qemu-riscv64 unless this machine is RV64)
riscv64-run:
		$(RISCV64) System.Init

riscv64-shell:
		$(RISCV64)

# ---- AArch64 (AArch64 code, 32-bit addresses) ----

# cross compile the AArch64 system on x86
aarch64:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/aarch64.Tool
		mv bin/aarch64/loksh.new bin/aarch64/loksh

# build the AArch64 system with its own compiler: natively on AArch64, under qemu-aarch64 elsewhere
aarch64-native:
		$(AARCH64) < tools/aarch64.Tool
		mv bin/aarch64/loksh.new bin/aarch64/loksh

# start the AArch64 desktop / console (qemu-aarch64 unless this machine is AArch64)
aarch64-run:
		$(AARCH64) System.Init

aarch64-shell:
		$(AARCH64)

# ---- x86-64 (x86-64 code, 32-bit addresses) ----

# cross compile the x86-64 system on x86
amd64:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/amd64.Tool
		mv bin/amd64/loksh.new bin/amd64/loksh

# build the x86-64 system with its own compiler
amd64-native:
		$(AMD64) < tools/amd64.Tool
		mv bin/amd64/loksh.new bin/amd64/loksh

# start the x86-64 desktop / console
amd64-run:
		$(AMD64) System.Init

amd64-shell:
		$(AMD64)

# ---- MIPS (32-bit little-endian) ----

# cross compile the MIPS system on x86
mips:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/mips.Tool
		mv bin/mips/loksh.new bin/mips/loksh

# build the MIPS system with the MIPS compiler: natively on MIPS, under qemu-mipsel elsewhere
mips-native:
		$(MIPS) < tools/mips.Tool
		mv bin/mips/loksh.new bin/mips/loksh

# start the MIPS desktop / console (qemu-mipsel unless this machine is MIPS)
mips-run:
		$(MIPS) System.Init

mips-shell:
		$(MIPS)

# select the Display and Input: xterm sixel or X11 (portia, cross on x86)
mips-sixel:
		$(X86) portia.Build /mips /y display-sixel

mips-x11:
		$(X86) portia.Build /mips /y display-x11

# ---- MIPS big-endian (32-bit) ----

# cross compile the big-endian MIPS system on x86
mipsbe:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/mipsbe.Tool
		mv bin/mipsbe/loksh.new bin/mipsbe/loksh

# build it with its own compiler: natively on big-endian MIPS, under qemu-mips elsewhere
mipsbe-native:
		$(MIPSBE) < tools/mipsbe.Tool
		mv bin/mipsbe/loksh.new bin/mipsbe/loksh

# start the desktop / console (qemu-mips unless this machine is big-endian MIPS)
mipsbe-run:
		$(MIPSBE) System.Init

mipsbe-shell:
		$(MIPSBE)

# ---- PowerPC (32-bit, big-endian) ----

# cross compile the PowerPC system on x86
ppc:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/ppc.Tool
		mv bin/ppc/loksh.new bin/ppc/loksh

# build it with its own compiler: natively on PowerPC, under qemu-ppc elsewhere
ppc-native:
		$(PPC) < tools/ppc.Tool
		mv bin/ppc/loksh.new bin/ppc/loksh

# start the desktop / console (qemu-ppc unless this machine is a PowerPC)
ppc-run:
		$(PPC) System.Init

ppc-shell:
		$(PPC)

# ---- 68020 and later, with an FPU (m68k, big-endian) ----

# cross compile the 68020 system on x86
m68k:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/m68k.Tool
		mv bin/m68k/loksh.new bin/m68k/loksh

# build it with its own compiler: natively on m68k, under qemu-m68k elsewhere
m68k-native:
		$(M68K) < tools/m68k.Tool
		mv bin/m68k/loksh.new bin/m68k/loksh

# start the desktop / console (qemu-m68k unless this machine is a 68020 or later)
m68k-run:
		$(M68K) System.Init

m68k-shell:
		$(M68K)

# ---- ARMv7 (OP2 compiler; make arm is for older ARM processors) ----

# cross compile the ARMv7 system on x86
armv7:
		$(X86) < tools/rop2-cross.Tool
		$(X86) < tools/armv7.Tool
		mv bin/armv7/loksh.new bin/armv7/loksh

# build the ARMv7 system with the ARMv7 compiler: natively on ARM, under qemu-arm elsewhere
armv7-native:
		$(ARMV7) < tools/armv7.Tool
		mv bin/armv7/loksh.new bin/armv7/loksh

# start the ARMv7 desktop / console (qemu-arm unless this machine is ARM)
armv7-run:
		$(ARMV7) System.Init

armv7-shell:
		$(ARMV7)

# select the Display and Input: xterm sixel or X11 (portia, cross on x86)
armv7-sixel:
		$(X86) portia.Build /armv7 /y display-sixel

armv7-x11:
		$(X86) portia.Build /armv7 /y display-x11

.PHONY: release fast sixel x11 arm arm-native arm-run arm-shell arm-sixel arm-x11 riscv riscv-native riscv-run riscv-shell riscv-sixel riscv-x11 riscv64 riscv64-native riscv64-run riscv64-shell aarch64 aarch64-native aarch64-run aarch64-shell amd64 amd64-native amd64-run amd64-shell mips mips-native mips-run mips-shell mips-sixel mips-x11 mipsbe mipsbe-native mipsbe-run mipsbe-shell ppc ppc-native ppc-run ppc-shell m68k m68k-native m68k-run m68k-shell armv7 armv7-native armv7-run armv7-shell armv7-sixel armv7-x11

# make release V=0.2.0: VERSION gets the version and today's date (UTC), shown when the desktop
# starts; it is committed and tagged v0.2.0. Push with: git push origin main v0.2.0 (and codeberg)
release:
	@test -n "$(V)" || { echo "usage: make release V=0.2.0"; exit 1; }
	@git diff --cached --quiet || { echo "make release: commit or unstage the staged changes first"; exit 1; }
	printf '%s %s\n' "$(V)" "$$(date -u +%F)" > VERSION
	git add VERSION
	git commit -m "releasing $(V)"
	git tag -a v$(V) -m "polpo $(V)"
