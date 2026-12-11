MODULE Linux0;  (* rc/ard/nm/jm/devil/pjm/rml*)

(*Linux interface for RISC-V  *)

(* OBERON System 3, Release 2.2.

Copyright 1997 Team of the Institute of Computer Systems of ETH Zuerich,
ETH Center, CH-8092 Zuerich, e-mail: oberon@inf.ethz.ch.

This module may be used under the conditions of the general Oberon 
System 3 license contract.  The full text can be requested from the 
above-mentioned address, or downloaded from

  "ftp://ftp.inf.ethz.ch/pub/software/Oberon/System3/license.txt;A"

Under the license terms stated it is in particular (a) prohibited to modify
the interface of this module in any way that disagrees with the style
or content of the system and (b) requested to provide all conversions
of the source code to another platform with the name OBERON. *)

(*  Peter Matthias
  2015-12-09  split OLR.Kernel.Mod to OLR.ARM.Linux0.Mod and OLR.MIPS.Linux0.Mod
  2016-04-07  OLR.MIPS.Linux0.Mod: Fixed Open flags
  2016-04-07  OLR.*.Linux0.Mod: added ODSYNC* open flag
  2016-04-15  added Exit0 Fork0 Execve0 Waitpid0
  2016-05-31  ported to RISC-V
  2016-10-05  moved signal handling from Kernel

  Syscall numbers in /usr/include/asm-generic/unistd.h

  SetClock not implemented ( only superuser can change time)
  reboot does not work
  Mmap
Wrapper Procedure for SYSCALL:

PROCEDURE SysCall( a, b, c, d, e, f, g: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( 25, 4009);        (* Syscall nr to R2 *)
  SYSTEM.CODE( SYSCALL);          
  SYSTEM.CODE( JALR);            (* error is in R7 *)
END SysCall;

Not fixed for ROP2 compiler; prolog and epilog still written

See setcontext.S, getcontext.S from:
https://gitlab.cs.fau.de/osek-v/riscv-gnu-toolchain/blob/1872ff6b98eeeb7a2182ef0a82a71733c79c3fec/glibc/sysdeps/unix/sysv/linux/riscv/getcontext.Shttps://gitlab.cs.fau.de/osek-v/riscv-gnu-toolchain/tree/1872ff6b98eeeb7a2182ef0a82a71733c79c3fec/glibc/sysdeps/unix/sysv/linux/riscv
*)

IMPORT SYSTEM;

CONST
  ARCH*="RISCV64";  (* polpo: RISC-V 64 with 32-bit addresses: everything of loksh lies below 2 GB *)
  ObjPrefix*="riscv64/";
  StatModeOfs* = 16;  (** the offset of st_mode in Status (struct stat64) *)
  ObjTag*=36FEH;  (* x86: 0AFX; arml: 0F5X; arm: 36FBH; mips: 36F9H; mipst: 36FAH *)
  RegSize*=32;  (* the width of the values in the registers: 32-bit values, sign-extended to 64 bits *)
  PageSize*=1000H;
  (* polpo: the memory below 2 GB: the image at 10000000H, the heap (brk) after it, the mappings of Mmap20 and Shmat0
    from MmapHigh down (the heap and the mappings share the space between them, as on 32-bit Linux), the main stack below
    StackTop (the entry code of rlinker puts it there, and the stack pointer of Linux above it) *)
  MmapLow = 10000000H; MmapHigh = 7E000000H; MaxTries = 128;
  StackTop* = 7F000000H; StackSize* = 1000000H;

  ECALL=73H;  JALR= 8067H;  LWr14=01012703H;  LWr15= 01412783H;  FENCEI=100FH;  XTRAP*=702BH;

  (* registers for RISC-V *)
  LR*=1; SP*=2; FP*=8;  ARI*=10;  T2=7;      (* mips: SP*=29; FP*=30; LR*=31;*)
  NRR=17;    (* syscall no. register *)

  ATFDCWD*=-100;  (* use current working directory *)

  (** Open( .. ) flags *)  (* old values: OCREAT*= 100H;  OEXCL*= 400H;  OAPPEND*=8H; *)(* same on ARM, MIPS, x86 *)
  ONonBlock=800H;  (* don't block on RISC-V, to be removed*)
  ORDonly*= 0;  OWRonly*= 1;  ORDWR*=2+ONonBlock;  OCREAT*= 40H;  OEXCL*= 80H;  OTRUNC*= 200H;  OAPPEND*=400H;  ODSYNC*=1000H;
  ODirectory*=10000H;
  (** FLock( .. ) *)
  LOCKEX*= 2;  LOCKNB*= 4;  LOCKUN*= 8;
  (** LSeek *)
  SEEKSET*=0;  SEEKCURRENT*=1;  SEEKEND*=2;
  (** Mmap *)
  MAPSHARED*=1; MAPPRIVATE*=2; MAPANONYMOUS*=20H;  (* ARM: 20H; MIPS: 800H *)

(*  PROTEXEC= PROTREAD=1  ; PROTWRITE=2  PROTNONE=  *)

  (* Termios used in Input (FB) *)
(* MIPS *)
  VMIN*=4;
  TCGETS*= 540DH;
  TCSETSF*=5410H;

  (** Socket *)
  SOCKSTREAM*=1;    (* was 1 for X86 and ARM, 2 for MIPS *)

(* Common *)
  SIGHUP= 1;    (* Hang up ; X11 quits *)
  SIGINT*= 2;      (* interrupt   ctrl-c *)
  SIGQUIT= 3;    (* quit  ctrl-# , ctrl-4 ?, PrintScreen? *)
  SIGILL* = 4;      (* invalid instruction ?*)
  SIGTRAP*= 5;    (* HALT( x) not used in RISC-V *)
  SIGABRT= 6;
  SIGBUS=7;  (* dummy, not used in RISC-V *)
  SIGFPE* = 8;    (* DIV 0 *)
  SIGKILL*= 9;  (* kill *)
  SIGUSR1*= 10;  (*  *)
  SIGSEGV*= 11;  (* segmentation fault *)
  SIGUSR2*= 12;  (* used by DisplayLinuxFB for console switching *)
  SIGPIPE*= 13;  (* in KDE alt-F4 *)
  SIGALRM= 14;  (* signal  from alarm(1) *)
  SIGTERM = 15;  (* ctrl-alt-del *)
  SIGCHLD*= 17;  (* child quit *)
  SIGCONT*= 18;
  SIGSTOP= 19;
  SIGTTIN= 21;  (* virtual alarm ?? *)
  SIGTTOU= 22;  (* profile signal *)
  SIGPROF= 29;
  SIGXCPU= 30;
  SIGXFSZ= 31;

  RegDist*=2;  (* SC.regs: 64 bit each, the low word first *)
  RegOff*=-2;  (* polpo: SC.regs[0] is x1 *)

TYPE
  Proc*= PROCEDURE;
  TrapHandler* = PROCEDURE ( trap, fp, pc, page: LONGINT);

  (* polpo: asm-generic struct stat layout (st_mode at offset 16, as on x86 and ARM);
     filled from statx by FStat0/FStatat0, as on RV32 *)
  Status* = RECORD
    stdev, stdevh, stino, stinoh: LONGINT;  (* 0 *)
    stmode, stnlink, stuid, stgid: LONGINT;  (* 16 *)
    rdev, rdevh, pad1, pad2: LONGINT;  (* 32 *)
    size*, sizeh, blksize*, pad3: LONGINT;  (* 48 *)
    blocks*, blocksh, atime*, atimens: LONGINT;  (* 64 *)
    mtime*, mtimens, ctime*, ctimens: LONGINT;  (* 80 *)
    pad4: ARRAY 16 OF LONGINT
  END;

  Timespec64 = RECORD sec, sech, nsec, nsech: LONGINT END;  (* struct __kernel_timespec *)

  SockAddrUn*= RECORD
    pf*: INTEGER;
    path*: ARRAY 64 OF CHAR;  (* was 30 for MIPS; 64 for ARM *)
  END;

(* RISC-V 64 *)
  SigContext*= POINTER TO RECORD  (* polpo: the ucontext of Linux riscv64: uc_flags (8), uc_link (8), uc_stack (24),
      uc_sigmask (8) and 120 unused bytes, then uc_mcontext aligned to 16 at byte 176: pc, x1..x31 (8 bytes each),
      the float registers *)
    dummy: ARRAY 44 OF LONGINT;
    pc*, pch: LONGINT;
    regs*: ARRAY 62 OF LONGINT;  (* x1..x31: regs[i*RegDist + RegOff] is the low word of register i *)
    fpregs*: ARRAY 64 OF LONGINT;
  END;

  SigInfo*= POINTER TO RECORD  (* dummy, not yet used *)
    dummy: ARRAY 24 OF LONGINT;
    signo, code, errno, adr*, instr: LONGINT;
  END;

VAR
  mmapNext: LONGINT;  (* polpo: where Mmap20 tries the next mapping *)
  handlers: ARRAY 65 OF Proc;  (* polpo: the handlers SetSignal was given, called by Trampoline *)
  break*: BOOLEAN;  (** has ctrl-break been pressed? polpo: here, as on x86 and ARM; set by Kernel *)
  StackOrg*: LONGINT;  (** highest address on stack (single-process system); polpo: set by Kernel *)
  Regs*: ARRAY 32 OF LONGINT;
  FRegs*: ARRAY 64 OF LONGINT;
  brkEnd, brkMapped: LONGINT;  (* polpo: the break of Brk0, the end of its mappings *)

PROCEDURE Exit0*(status: LONGINT);
CONST EXIT0= 1;
BEGIN
  SYSTEM.PUTREG( NRR, 93);        (* Syscall nr to R2 EXECVE *)
  SYSTEM.CODE( ECALL);
END Exit0;
  
PROCEDURE Clone0( flags, stack, ptid: LONGINT):LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 220);        (* clone; tls and ctid are not used without CLONE_SETTLS/CHILD_SETTID *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Clone0;

PROCEDURE Fork0*():LONGINT;
BEGIN
  RETURN Clone0( 17, 0, 0)        (* SIGCHLD: fork on RISC-V, which has no fork syscall *)
END Fork0;

PROCEDURE Execve(filename, argv, envp: LONGINT):LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 221);        (* execve *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Execve;

(* polpo: the 32-bit pointers of the array at a (ended by 0) into p as 64-bit pointers, from p[i] on *)
PROCEDURE Widen( a: LONGINT; VAR p: ARRAY OF LONGINT; VAR i: LONGINT): BOOLEAN;
VAR x: LONGINT;
BEGIN
  REPEAT
    IF i + 2 > LEN(p) THEN RETURN FALSE END;
    SYSTEM.GET( a, x); INC( a, 4); p[i] := x; p[i+1] := 0; INC( i, 2)
  UNTIL x = 0;
  RETURN TRUE
END Widen;

PROCEDURE Execve0*( filename, argv, envp: LONGINT):LONGINT;
VAR a, e: ARRAY 2048 OF LONGINT; i, pa, pe: LONGINT;
BEGIN  (* polpo: the kernel takes arrays of 64-bit pointers *)
  pa := 0; pe := 0;
  IF argv # 0 THEN i := 0; IF ~Widen( argv, a, i) THEN RETURN -7 (* E2BIG *) END; pa := SYSTEM.ADR( a[0]) END;
  IF envp # 0 THEN i := 0; IF ~Widen( envp, e, i) THEN RETURN -7 END; pe := SYSTEM.ADR( e[0]) END;
  RETURN Execve( filename, pa, pe)
END Execve0;

PROCEDURE Waitid0( idtype, id, infop, options, rusage: LONGINT):LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 95);        (* waitid *)
  SYSTEM.CODE( LWr14);            (* 5th parameter from sp+16 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Waitid0;

PROCEDURE Waitpid0*( pid, status, options: LONGINT):LONGINT;
(* waitpid with waitid: the siginfo of RV64 (code at 8, pid at 16, status at 24) gives the wait status *)
VAR info: ARRAY 32 OF LONGINT; idtype, r, code, st: LONGINT;
BEGIN
  r := 0; WHILE r < 32 DO info[ r] := 0; INC( r) END;
  IF pid = -1 THEN idtype := 0
  ELSIF pid > 0 THEN idtype := 1
  ELSE idtype := 2; pid := -pid
  END;
  r := Waitid0( idtype, pid, SYSTEM.ADR( info), options + 4, 0);  (* + WEXITED *)
  IF r < 0 THEN RETURN r END;
  code := info[ 2]; st := info[ 6];
  IF code = 1 THEN st := st MOD 256 * 256      (* CLD_EXITED *)
  ELSIF code = 2 THEN st := st MOD 128          (* CLD_KILLED *)
  ELSIF code = 3 THEN st := st MOD 128 + 128    (* CLD_DUMPED *)
  ELSE st := st MOD 256 * 256 + 7FH             (* CLD_STOPPED, CLD_TRAPPED *)
  END;
  IF (status # 0) & (info[ 4] # 0) THEN SYSTEM.PUT( status, st) END;
  RETURN info[ 4]
END Waitpid0;

PROCEDURE Openat0*( dfd, name, flags, mode: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 56);        (* 56, openat Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Openat0;

PROCEDURE Readlinkat0*( dfd, name, buf, bufsiz: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 78);        (* readlinkat *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Readlinkat0;

PROCEDURE Close0*( fd: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 57);        (* close *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Close0;

PROCEDURE Fsync0*( fd: LONGINT): LONGINT;  (* polpo: write the file's data to the disk *)
BEGIN
  SYSTEM.PUTREG( NRR, 82);        (* fsync *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Fsync0;

PROCEDURE StoreRegs*( adr: LONGINT);  (* polpo: register n to adr+4*n, for the stack scan of Kernel.GC *)
BEGIN  (* SW xn, 4*n(x10), n = 1..31 *)
  SYSTEM.CODE(152223H); SYSTEM.CODE(252423H); SYSTEM.CODE(352623H); SYSTEM.CODE(452823H); SYSTEM.CODE(552A23H); SYSTEM.CODE(652C23H);
  SYSTEM.CODE(752E23H); SYSTEM.CODE(2852023H); SYSTEM.CODE(2952223H); SYSTEM.CODE(2A52423H); SYSTEM.CODE(2B52623H); SYSTEM.CODE(2C52823H);
  SYSTEM.CODE(2D52A23H); SYSTEM.CODE(2E52C23H); SYSTEM.CODE(2F52E23H); SYSTEM.CODE(5052023H); SYSTEM.CODE(5152223H); SYSTEM.CODE(5252423H);
  SYSTEM.CODE(5352623H); SYSTEM.CODE(5452823H); SYSTEM.CODE(5552A23H); SYSTEM.CODE(5652C23H); SYSTEM.CODE(5752E23H); SYSTEM.CODE(7852023H);
  SYSTEM.CODE(7952223H); SYSTEM.CODE(7A52423H); SYSTEM.CODE(7B52623H); SYSTEM.CODE(7C52823H); SYSTEM.CODE(7D52A23H); SYSTEM.CODE(7E52C23H);
  SYSTEM.CODE(7F52E23H);
  SYSTEM.CODE( JALR);
END StoreRegs;

PROCEDURE Read0*( fd, buf, num: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 63);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Read0;

PROCEDURE Readv( fd, vect, cnt: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 65);        (* readv *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Readv;

(* polpo: cnt struct iovec of 32-bit fields at vect into v, with 64-bit fields *)
PROCEDURE WidenIov( vect, cnt: LONGINT; VAR v: ARRAY OF LONGINT): BOOLEAN;
VAR i: LONGINT;
BEGIN
  IF 4*cnt > LEN(v) THEN RETURN FALSE END;
  FOR i := 0 TO cnt-1 DO
    SYSTEM.GET( vect+8*i, v[4*i]); v[4*i+1] := 0; SYSTEM.GET( vect+8*i+4, v[4*i+2]); v[4*i+3] := 0
  END;
  RETURN TRUE
END WidenIov;

PROCEDURE Readv0*( fd, vect, cnt: LONGINT): LONGINT;
VAR v: ARRAY 256 OF LONGINT;
BEGIN
  IF ~WidenIov( vect, cnt, v) THEN RETURN -22 (* EINVAL *) END;
  RETURN Readv( fd, SYSTEM.ADR( v[0]), cnt)
END Readv0;

PROCEDURE Write0*( fd, buf, num: LONGINT): LONGINT;  
BEGIN
  SYSTEM.PUTREG( NRR, 64);    (* write *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Write0;

PROCEDURE Writev( fd, vect, cnt: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 66);    (* writev *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Writev;

PROCEDURE Writev0*( fd, vect, cnt: LONGINT): LONGINT;
VAR v: ARRAY 256 OF LONGINT;
BEGIN
  IF ~WidenIov( vect, cnt, v) THEN RETURN -22 (* EINVAL *) END;
  RETURN Writev( fd, SYSTEM.ADR( v[0]), cnt)
END Writev0;

PROCEDURE Unmap( addr, len: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 215);        (* munmap *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Unmap;

PROCEDURE ^Mmap( addr, len, prot, flags, fd, off: LONGINT):LONGINT;

(* polpo: brk of a heap that follows the image (its end is the p_memsz of the ELF header, at 10000000H + 104), grown by
  mappings there: Linux puts the break of a 64-bit program anywhere in the first gigabyte above the image, and the
  heap would have that much less room below 2 GB. As brk: the new break, or the old one when the place is taken *)
PROCEDURE Brk0*( adr: LONGINT):LONGINT;
CONST FixedNoReplace = 100000H;  (* MAP_FIXED_NOREPLACE; a kernel before 4.17 takes the address as a hint *)
VAR size, r: LONGINT;
BEGIN
  IF brkMapped = 0 THEN
    SYSTEM.GET( MmapLow + 104, r); brkMapped := (MmapLow + r + PageSize - 1) DIV PageSize * PageSize; brkEnd := brkMapped
  END;
  IF adr > brkMapped THEN
    size := (adr - brkMapped + PageSize - 1) DIV PageSize * PageSize;
    r := Mmap( brkMapped, size, 7, MAPPRIVATE + MAPANONYMOUS + FixedNoReplace, -1, 0);
    IF r # brkMapped THEN
      IF r >= 0 THEN r := Unmap( r, size) END;
      RETURN brkEnd
    END;
    INC( brkMapped, size)
  END;
  IF adr >= brkEnd THEN brkEnd := adr END;
  RETURN brkEnd
END Brk0;
(*
PROCEDURE Creat0*( name, mode: LONGINT): LONGINT;
BEGIN
  RETURN Open0( name, OCREAT+OWRonly+ OTRUNC, mode)
END Creat0;
*)
PROCEDURE MProtect0*( adr, len, prot: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 226);    (* mprotect *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END MProtect0;

PROCEDURE SIGAction0( signum, act, oldact: LONGINT): LONGINT;  
BEGIN
  SYSTEM.PUTREG( NRR,134);    (* sigaction was 4067*)
  SYSTEM.PUTREG( 13, 8);  (* rt_sigaction, mask size ? *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END SIGAction0;

(* polpo: struct timespec of RV64 has 64-bit fields, as __kernel_timespec of RV32; statx as on RV32 *)
PROCEDURE ClockGettime64( clk, ts: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 113);  (* clock_gettime *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END ClockGettime64;

PROCEDURE Statx( dfd, name, flags, mask, buf: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 291);  (* statx *)
  SYSTEM.CODE( LWr14);    (* 5th parameter from sp+16 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Statx;

PROCEDURE PSelect6T64( n, readfds, writefds, exceptfds, timeout: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 72);  (* pselect6 *)
  SYSTEM.CODE( LWr14);
  SYSTEM.CODE( 6793H);    (* R15:=0, no signal mask *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END PSelect6T64;

PROCEDURE UTimensatT64( dirfd, name, times, flags: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 88);  (* utimensat *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END UTimensatT64;

(* Fill a Status record at address stat from a statx buffer b. *)
PROCEDURE StatxToStatus( VAR b: ARRAY OF LONGINT; stat: LONGINT);
VAR st: Status; i: LONGINT;
BEGIN
  FOR i := 0 TO LEN(st.pad4)-1 DO st.pad4[i] := 0 END;
  st.stdev := b[34]*100H + b[35]; st.stdevh := 0;  (* dev major, minor *)
  st.stino := b[8]; st.stinoh := b[9];
  st.stmode := b[7] MOD 10000H; st.stnlink := b[4]; st.stuid := b[5]; st.stgid := b[6];
  st.rdev := b[32]*100H + b[33]; st.rdevh := 0; st.pad1 := 0; st.pad2 := 0;
  st.size := b[10]; st.sizeh := b[11]; st.blksize := b[1]; st.pad3 := 0;
  st.blocks := b[12]; st.blocksh := b[13];
  st.atime := b[16]; st.atimens := b[18];
  st.mtime := b[28]; st.mtimens := b[30];
  st.ctime := b[24]; st.ctimens := b[26];
  SYSTEM.MOVE( SYSTEM.ADR(st), stat, SIZE(Status))
END StatxToStatus;

PROCEDURE FStat0*( fd, stat: LONGINT): LONGINT;
VAR b: ARRAY 64 OF LONGINT; empty: ARRAY 4 OF CHAR; r: LONGINT;
BEGIN
  empty[0] := 0X;
  r := Statx( fd, SYSTEM.ADR(empty), 1000H (* AT_EMPTY_PATH *), 7FFH (* STATX_BASIC_STATS *), SYSTEM.ADR(b));
  IF r = 0 THEN StatxToStatus( b, stat) END;
  RETURN r
END FStat0;

(* mmap of RV64 (off in bytes); a mapping the kernel put above 2 GB is unmapped again: -12 (ENOMEM) *)
PROCEDURE Mmap( addr, len, prot, flags, fd, off: LONGINT):LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 222);        (* mmap *)
  SYSTEM.CODE( LWr14);            (* LW r14, sp+16 *)
  SYSTEM.CODE( LWr15);            (* LW r15, sp+20 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( 41F55293H);  (* srai t0, a0, 31: 0 below 2 GB, -1 for an error *)
  SYSTEM.CODE( 28C63H);  (* beqz t0, done *)
  SYSTEM.CODE( 128313H);  (* addi t1, t0, 1 *)
  SYSTEM.CODE( 30863H);  (* beqz t1, done *)
  SYSTEM.CODE( 0D700893H);  (* li a7, 215: munmap(a0, a1) *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( 0FF400513H);  (* li a0, -12 *)
  SYSTEM.CODE( JALR);  (* done *)
END Mmap;

(* polpo: where the next mapping of size bytes is tried: below the one before, from MmapHigh down to MmapLow, then
  from MmapHigh again (places freed since) *)
PROCEDURE Hint( size: LONGINT): LONGINT;
BEGIN
  IF (mmapNext > MmapHigh) OR (mmapNext - size < MmapLow) THEN mmapNext := MmapHigh END;
  RETURN mmapNext - size
END Hint;

(** polpo: mmap with the offset in pages, as mmap2. Without addr, the mapping goes below 2 GB, from MmapHigh down *)
PROCEDURE Mmap20*( addr, len, prot, flags, fd, off: LONGINT):LONGINT;
CONST MapFixed = 10H;
VAR r, tries, size, hint: LONGINT;
BEGIN
  IF (addr # 0) OR ODD( flags DIV MapFixed) THEN RETURN Mmap( addr, len, prot, flags, fd, off*PageSize) END;
  size := (len + PageSize - 1) DIV PageSize * PageSize;
  IF size > MmapHigh - MmapLow THEN RETURN -12 END;
  tries := 0;
  LOOP
    hint := Hint( size);
    r := Mmap( hint, len, prot, flags, fd, off*PageSize);
    IF r >= 0 THEN IF r < mmapNext THEN mmapNext := r END; RETURN r END;
    IF (r # -12) OR (tries > MaxTries) THEN RETURN r END;
    INC( tries); mmapNext := hint - 1000000H  (* taken: further down *)
  END
END Mmap20;

(** polpo: the word at the 64-bit address hi*100000000H + lo + ofs (the stack of Linux lies above 2 GB) *)
PROCEDURE Peek*( lo, hi, ofs: LONGINT): LONGINT;
BEGIN
  SYSTEM.CODE( 2051513H); SYSTEM.CODE( 2055513H);  (* slli a0, a0, 32; srli a0, a0, 32 *)
  SYSTEM.CODE( 2059593H); SYSTEM.CODE( 0B56533H);  (* slli a1, a1, 32; or a0, a0, a1 *)
  SYSTEM.CODE( 0C50533H); SYSTEM.CODE( 52503H);  (* add a0, a0, a2; lw a0, 0(a0) *)
  SYSTEM.CODE( JALR);
END Peek;

(** polpo: the byte at that address *)
PROCEDURE PeekByte*( lo, hi, ofs: LONGINT): LONGINT;
BEGIN
  SYSTEM.CODE( 2051513H); SYSTEM.CODE( 2055513H);
  SYSTEM.CODE( 2059593H); SYSTEM.CODE( 0B56533H);
  SYSTEM.CODE( 0C50533H); SYSTEM.CODE( 54503H);  (* add a0, a0, a2; lbu a0, 0(a0) *)
  SYSTEM.CODE( JALR);
END PeekByte;

PROCEDURE Munmap0*( addr, len: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 215);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Munmap0;

PROCEDURE CacheFlush0*( adr, bytes: LONGINT): LONGINT;
BEGIN
  SYSTEM.CODE( FENCEI);
  RETURN 0;
END CacheFlush0;

(* Files *)

PROCEDURE LSeek0*( fd, offset, whence: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 62);        (* lseek of RV64: the offset in one register *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END LSeek0;

(** polpo: llseek as on RV32: the offset (below 2 GB) to resultadr, 0; or an error *)
PROCEDURE LLSeek0*( fd, offsethigh, offsetlow, resultadr, whence: LONGINT): LONGINT;
VAR r: LONGINT;
BEGIN
  IF offsethigh # 0 THEN RETURN -22 (* EINVAL *) END;
  r := LSeek0( fd, offsetlow, whence);
  IF r < 0 THEN RETURN r END;
  SYSTEM.PUT( resultadr, r); SYSTEM.PUT( resultadr+4, LONG(LONG(0)));
  RETURN 0
END LLSeek0;

PROCEDURE FLock0*( fd, arg: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 32);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END FLock0;

PROCEDURE Ftruncate( fd, len: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 46);        (* ftruncate of RV64: the length in one register *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Ftruncate;

PROCEDURE Ftruncate640*( fd, lenLo, lenHi: LONGINT): LONGINT;
BEGIN
  IF (lenHi # 0) OR (lenLo < 0) THEN RETURN -27 (* EFBIG: files of 2 GB and more *) END;
  RETURN Ftruncate( fd, lenLo)
END Ftruncate640;

(* polpo: was system call 64, which is write on RISC-V *)
PROCEDURE Ftruncate0*( fd, len: LONGINT): LONGINT;
BEGIN
  RETURN Ftruncate640( fd, len, 0)
END Ftruncate0;

PROCEDURE UTimensat0*( dirfd, name, utimebuf, flags: LONGINT):LONGINT;
VAR t: ARRAY 2 OF Timespec64; i, p: LONGINT;
BEGIN
  p := 0;
  IF utimebuf # 0 THEN  (* two 32-bit struct timespec to struct __kernel_timespec *)
    FOR i := 0 TO 1 DO
      SYSTEM.GET( utimebuf+8*i, t[i].sec); SYSTEM.GET( utimebuf+8*i+4, t[i].nsec);
      IF t[i].sec < 0 THEN t[i].sech := -1 ELSE t[i].sech := 0 END;
      t[i].nsech := 0
    END;
    p := SYSTEM.ADR(t[0])
  END;
  RETURN UTimensatT64( dirfd, name, p, flags)
END UTimensat0;

PROCEDURE GetTimeOfDay*(tv, tz: LONGINT): LONGINT;
VAR ts: Timespec64; r: LONGINT;
BEGIN
  r := ClockGettime64( 0 (* CLOCK_REALTIME *), SYSTEM.ADR(ts));
  IF (r = 0) & (tv # 0) THEN SYSTEM.PUT( tv, ts.sec); SYSTEM.PUT( tv+4, ts.nsec DIV 1000) END;
  RETURN r
END GetTimeOfDay;

PROCEDURE Renameat0*( olddfd, old, newdfd, new, flags: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 276);        (* renameat2: RISC-V has no renameat (38) *)
  SYSTEM.CODE( LWr14);            (* polpo: flags, argument 5, from the stack (was garbage: EINVAL) *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Renameat0;

PROCEDURE Mkdirat0*( dfd, name, mode: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 34);        (* mkdirat: Syscall nr to A7 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Mkdirat0;

PROCEDURE Fchmodat0*( dirfd, name, mode: LONGINT): LONGINT;  (* polpo: the permissions of name relative to dirfd *)
BEGIN
  SYSTEM.PUTREG( NRR, 53);        (* fchmodat *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Fchmodat0;

(* RISC-V has no mkdir: mkdirat in the current directory (polpo: the path and the mode move to
   A1, A2, so not with registers here) *)
PROCEDURE MkDir0*( name, mode: LONGINT): LONGINT;
BEGIN
  RETURN Mkdirat0( ATFDCWD, name, mode)
END MkDir0;

PROCEDURE ChDir0*( name: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 49);        (* chdir: Syscall nr to A7 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END ChDir0;

PROCEDURE UnLinkat0*( dfd, name, flags: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 35);        (* unlinkat!! Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END UnLinkat0;

PROCEDURE Mremap( oldaddr, oldsize, newsize, flags, naddr: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 216);        (* mremap *)
  SYSTEM.CODE( LWr14);            (* the new address, argument 5, from the stack *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Mremap;

(** polpo: mremap that keeps the mapping below 2 GB: where it is if it can grow there, else (MREMAP_MAYMOVE = 1) at a
  place Mmap20 finds, with MREMAP_FIXED *)
PROCEDURE Mremap0*( oldaddr, oldsize, newsize, flags, naddr: LONGINT): LONGINT;
CONST MayMove = 1; Fixed = 2;
VAR r, a: LONGINT;
BEGIN
  IF ODD( flags DIV Fixed) THEN RETURN Mremap( oldaddr, oldsize, newsize, flags, naddr) END;
  r := Mremap( oldaddr, oldsize, newsize, 0, 0);
  IF (r >= 0) OR ~ODD( flags) THEN RETURN r END;
  a := Mmap20( 0, newsize, 0, MAPPRIVATE + MAPANONYMOUS, -1, 0);  (* a place for it, taken over by mremap *)
  IF a < 0 THEN RETURN a END;
  RETURN Mremap( oldaddr, oldsize, newsize, MayMove + Fixed, a)
END Mremap0;

PROCEDURE FStatat0*( dfd, name, stat, flags: LONGINT): LONGINT;
VAR b: ARRAY 64 OF LONGINT; r: LONGINT;
BEGIN
  r := Statx( dfd, name, flags, 7FFH (* STATX_BASIC_STATS *), SYSTEM.ADR(b));
  IF r = 0 THEN StatxToStatus( b, stat) END;
  RETURN r
END FStatat0;

PROCEDURE GetDents0*( fd, bufptr, count: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 61);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END GetDents0;

PROCEDURE Socket0*( domain, type, protocol: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 198);        (* was 41, 198 Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Socket0;

PROCEDURE Connect0*( sockfd, servaddr, addrlen: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 203);        (* was 203 Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Connect0;

PROCEDURE Shmget0*( key, size, shmflag: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 194);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Shmget0;

PROCEDURE Shmat(shmid, addr, flags: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 196);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Shmat;

PROCEDURE Shmctl(shmid, cmd, buf: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 195);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Shmctl;

(** polpo: without an address the segment is attached below 2 GB, where Mmap20 puts its mappings *)
PROCEDURE Shmat0*(shmid, addr, flags: LONGINT): LONGINT;
CONST IPCStat = 2;
VAR ds: ARRAY 32 OF LONGINT; size, r, tries, hint: LONGINT;
BEGIN
  IF addr # 0 THEN RETURN Shmat( shmid, addr, flags) END;
  r := Shmctl( shmid, IPCStat, SYSTEM.ADR( ds[0]));
  IF r < 0 THEN RETURN r END;
  size := (ds[12] + PageSize - 1) DIV PageSize * PageSize;  (* shm_segsz, after the 48 bytes of ipc64_perm *)
  IF size > MmapHigh - MmapLow THEN RETURN -12 END;
  tries := 0;
  LOOP
    hint := Hint( size);
    r := Shmat( shmid, hint, flags);
    IF r >= 0 THEN IF r < mmapNext THEN mmapNext := r END; RETURN r END;
    IF (r # -22) OR (tries > MaxTries) THEN RETURN r END;  (* EINVAL: the place is taken *)
    INC( tries); mmapNext := hint - 1000000H
  END
END Shmat0;

PROCEDURE Shmdt0*(addr: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 197);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Shmdt0;

PROCEDURE ShmCtl0*(buf, cmd, shmid: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 195);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END ShmCtl0;

PROCEDURE IOCtl0*( d, r1, r2: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 29);        (* Syscall nr to R2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END IOCtl0;

(* polpo: for loksh as the first process (boot.Init): mount, load kernel modules, take a console, power off *)
PROCEDURE Mount0*( src, target, type, flags, data: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 40);
  SYSTEM.CODE( LWr14);  (* the fifth argument, from the stack *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Mount0;

PROCEDURE FinitModule0*( fd, params, flags: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 273);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END FinitModule0;

PROCEDURE Setsid0*(): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 157);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Setsid0;

PROCEDURE Sync0*(): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 81);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Sync0;

PROCEDURE Reboot0*( magic1, magic2, cmd, arg: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 142);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Reboot0;

PROCEDURE Select0*( n, readfds, writefds, execptfds, timeout: LONGINT): LONGINT;
VAR ts: Timespec64; usec, p: LONGINT;
BEGIN
  p := 0;
  IF timeout # 0 THEN  (* struct timeval to struct __kernel_timespec *)
    SYSTEM.GET( timeout, ts.sec); SYSTEM.GET( timeout+4, usec);
    IF ts.sec < 0 THEN ts.sech := -1 ELSE ts.sech := 0 END;
    ts.nsec := usec*1000; ts.nsech := 0; p := SYSTEM.ADR(ts)
  END;
  RETURN PSelect6T64( n, readfds, writefds, execptfds, p)
END Select0;

(* Linux0.Fixup and  MBootLinker.FixupV are same, don't optimize as in VDecoder.Obj  *)
PROCEDURE Fixup*( base, entry, L: LONGINT; data: BOOLEAN);  
CONST (* instruction format *)
  LB=3H; ADDI= 13H; SB=23H; LUI=37H; JALR=67H; JAL=6FH;
  IMM12=1000H;
VAR L1, c1, c2: LONGINT;
BEGIN
  IF (entry#0) & (L # 0) THEN
    REPEAT
      L1 := L; SYSTEM.GET( base+L1*4, c1);
      IF c1 MOD 80H= JAL THEN  (* procedure call, UJ format *)  (* to be fixed in OPL.Exit, adjustLink ? *)
        L := L1 + ASH(ASH( c1, -31), 18)+ASH( c1, -22) MOD 200H+ASH( ASH(c1, -20) MOD 2, 9)+ASH( ASH(c1, -12) MOD 100H, 10)+1;
        SYSTEM.PUT( base+L1*4, LUI+ASH(T2, 7)+ASH( ASH(entry,-12)  +ASH( entry, -11) MOD 2, 12)); 
        SYSTEM.PUT( base+L1*4+4, JALR+ASH(LR, 7)+ASH(T2, 15)+ASH( entry MOD IMM12, 20));
      ELSE
        L := L1  + ASH(c1, -15)+1;
        SYSTEM.GET( base+L1*4+4, c2); INC(c2, entry);
        SYSTEM.PUT( base+L1*4, LUI+ASH(T2, 7)+ASH( ASH(c2,-12)  +ASH( c2, -11) MOD 2, 12)); 
        IF c1 MOD 80H DIV 8 = SB DIV 8 THEN  (* store, store fp *)
          SYSTEM.PUT( base+L1*4+4, c1 MOD 80H +ASH( c2 MOD 20H, 7)+ASH(ASH( c1, -12) MOD 8H, 12)+
            ASH( T2, 15) +ASH(ASH(c1, -7) MOD 20H, 20)+ ASH( ASH( c2, -5) MOD 80H , 25));  (* s-type *)
        ELSE                            (* load, loadfp, addi *)
          SYSTEM.PUT( base+L1*4+4, ASH( c2 MOD 1000H, 20)+ ASH( T2, 15)+c1 MOD 8000H);
        END;
      END;
    UNTIL (L = L1) (*OR (L<0) OR (L>LEN(m.code^))*)
  END
END Fixup;

PROCEDURE SigAltStack0( ss, oss: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 132);        (* sigaltstack *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END SigAltStack0;

(** polpo: size bytes at adr as the stack of the handlers of SIGSEGV (SetSignal), so that a stack overflow still finds a
  stack *)
PROCEDURE SetAltStack*( adr, size: LONGINT): LONGINT;
VAR ss: RECORD sp, sph, flags, pad, size, sizeh: LONGINT END;  (* stack_t of RV64 *)
BEGIN
  ss.sp:= adr; ss.sph := 0; ss.flags:= 0; ss.pad := 0; ss.size:= size; ss.sizeh := 0;
  RETURN SigAltStack0( SYSTEM.ADR(ss), 0)
END SetAltStack;

(** polpo: the address of the memory fault of a signal, si_addr at 16 in the siginfo of RV64 (its low word) *)
PROCEDURE FaultAdr*( si: SigInfo; sc: SigContext): LONGINT;
VAR a: LONGINT;
BEGIN
  SYSTEM.GET( SYSTEM.VAL( LONGINT, si) + 16, a); RETURN a
END FaultAdr;

(* polpo: calls the handler h with a0, a1, a2 as given (the number of the signal, the siginfo, the ucontext) *)
PROCEDURE CallHandler( sig, info, uc, h: LONGINT);
BEGIN
  SYSTEM.CODE( 0FF010113H); SYSTEM.CODE( 113023H);  (* addi sp, sp, -16; sd ra, 0(sp) *)
  SYSTEM.CODE( 680E7H);  (* jalr ra, 0(a3) *)
  SYSTEM.CODE( 13083H); SYSTEM.CODE( 1010113H);  (* ld ra, 0(sp); addi sp, sp, 16 *)
  SYSTEM.CODE( JALR);
END CallHandler;

(* polpo: rt_sigreturn with the stack pointer at the signal frame *)
PROCEDURE SigReturn( frame: LONGINT);
BEGIN
  SYSTEM.CODE( 50113H);  (* addi sp, a0, 0 *)
  SYSTEM.CODE( 8B00893H);  (* li a7, 139 *)
  SYSTEM.CODE( ECALL);
END SigReturn;

(* polpo: the handler of the signals: Linux has it return to a sigreturn above 2 GB, which a 32-bit return address
  cannot hold. It calls the handler SetSignal was given, then returns from the signal itself: the frame of the signal
  begins at its siginfo (a1) *)
PROCEDURE Trampoline;
VAR sig, info, uc: LONGINT;
BEGIN
  SYSTEM.GETREG( 10, sig); SYSTEM.GETREG( 11, info); SYSTEM.GETREG( 12, uc);
  IF (sig > 0) & (sig < LEN(handlers)) & (handlers[sig] # NIL) THEN
    CallHandler( sig, info, uc, SYSTEM.VAL( LONGINT, handlers[sig]))
  END;
  SigReturn( info)
END Trampoline;

PROCEDURE SetSignal*( nr: LONGINT; handler: Proc): LONGINT;
TYPE
  SigAction = RECORD  (* struct sigaction of RV64: handler, flags, mask, 8 bytes each *)
    handler: Proc; hh: LONGINT;
    flags: SET; fh: LONGINT;
    mask: SET; mh: LONGINT
  END;
VAR h: SigAction;
BEGIN
  IF (SYSTEM.VAL( LONGINT, handler) = 0) OR (SYSTEM.VAL( LONGINT, handler) = 1) THEN h.handler:= handler  (* SIG_DFL, SIG_IGN *)
  ELSE
    IF (nr > 0) & (nr < LEN(handlers)) THEN handlers[nr] := handler END;
    h.handler := Trampoline
  END;
  h.hh := 0;
  h.flags:={ 30};  (* SA_NODEFER *)
  IF nr = SIGSEGV THEN h.flags := h.flags + { 2, 27} END;  (* polpo: SA_SIGINFO (qemu fills the siginfo then only), SA_ONSTACK *)
  h.fh := 0; h.mask:={}; h.mh := 0;
  RETURN SIGAction0( nr, SYSTEM.ADR(h), 0);
END SetSignal;

(** polpo: the signal nr is ignored (SIG_IGN) *)
PROCEDURE IgnoreSignal*( nr: LONGINT): LONGINT;
BEGIN
  RETURN SetSignal( nr, SYSTEM.VAL( Proc, 1))
END IgnoreSignal;

(** polpo: a pipe (pipe2): its end to read into the LONGINT at fds, the end to write into the one after it *)
PROCEDURE Pipe0*( fds, flags: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 59);        (* pipe2 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Pipe0;

(** polpo: a descriptor that can be read once the process pid has ended (pidfd_open, Linux 5.3); below 0 an error *)
PROCEDURE PidfdOpen0*( pid, flags: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 434);        (* pidfd_open *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END PidfdOpen0;

(* the string at the 64-bit address lo, hi: its length; to (if not 0) gets a copy, with the 0X *)
PROCEDURE CopyString( lo, hi, to: LONGINT): LONGINT;
VAR n, c: LONGINT;
BEGIN
  n := 0;
  REPEAT c := PeekByte( lo, hi, n); IF to # 0 THEN SYSTEM.PUT( to+n, CHR(c)) END; INC( n) UNTIL c = 0;
  RETURN n
END CopyString;

(** polpo: called by the Kernel at the start, with sp where the entry code of rlinker keeps the 64-bit stack pointer
  Linux gave (above 2 GB): argc, the arguments and the environment are copied into a block below 2 GB, as 32-bit words
  and pointers, whose address is returned. The lowest 64 KB of the main stack become a guard *)
PROCEDURE Start*( sp: LONGINT): LONGINT;
VAR lo, hi, argc, envc, k, n, ofs, size, blk, ptrs, str, r: LONGINT;
BEGIN
  SYSTEM.GET( sp, lo); SYSTEM.GET( sp+4, hi);
  argc := Peek( lo, hi, 0);
  envc := 0;
  WHILE (Peek( lo, hi, 8*(argc+2+envc)) # 0) OR (Peek( lo, hi, 8*(argc+2+envc)+4) # 0) DO INC( envc) END;
  n := argc + envc;
  size := 0; k := 0;
  WHILE k < n DO  (* the pointer of argument k at 8+8k, of variable k-argc after the 0 of the arguments *)
    IF k < argc THEN ofs := 8 + 8*k ELSE ofs := 16 + 8*k END;
    INC( size, CopyString( Peek( lo, hi, ofs), Peek( lo, hi, ofs+4), 0));
    INC( k)
  END;
  blk := Mmap20( 0, 4*(n+3) + size, 3, MAPPRIVATE+MAPANONYMOUS, -1, 0);
  IF blk < 0 THEN RETURN sp END;
  SYSTEM.PUT( blk, argc); ptrs := blk + 4; str := blk + 4*(n+3); k := 0;
  WHILE k < n DO
    IF k = argc THEN SYSTEM.PUT( ptrs, LONG(LONG(0))); INC( ptrs, 4) END;
    IF k < argc THEN ofs := 8 + 8*k ELSE ofs := 16 + 8*k END;
    SYSTEM.PUT( ptrs, str); INC( ptrs, 4);
    INC( str, CopyString( Peek( lo, hi, ofs), Peek( lo, hi, ofs+4), str));
    INC( k)
  END;
  IF argc = n THEN SYSTEM.PUT( ptrs, LONG(LONG(0))); INC( ptrs, 4) END;
  SYSTEM.PUT( ptrs, LONG(LONG(0)));
  r := MProtect0( StackTop - StackSize, 10000H, 0);
  RETURN blk
END Start;

PROCEDURE CopyRegs*( sc: SigContext);
VAR i: LONGINT;
BEGIN
  i:=32;
  REPEAT
    DEC(i);
    IF i > 0 THEN Regs[i]:=sc.regs[i*RegDist + RegOff] ELSE Regs[0]:=0 END;  (* polpo: x0 is not saved *)
    FRegs[i]:=sc.fpregs[i];
    FRegs[i+32]:=sc.fpregs[i+32];
  UNTIL i=0;
END CopyRegs;

(* polpo: sockets, direct system calls (not socketcall); data also with Read0/Write0 *)

PROCEDURE Bind0*( fd, addr, len: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 200);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Bind0;

PROCEDURE Listen0*( fd, backlog: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 201);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Listen0;

PROCEDURE Accept40*( fd, addr, lenadr, flags: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 242);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Accept40;

PROCEDURE GetSockName0*( fd, addr, lenadr: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 204);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END GetSockName0;

PROCEDURE GetPeerName0*( fd, addr, lenadr: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 205);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END GetPeerName0;

PROCEDURE SetSockOpt( fd, level, name, val, len: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 208);
  SYSTEM.CODE( LWr14);    (* 5th parameter from sp+16 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END SetSockOpt;

(** polpo: SO_RCVTIMEO and SO_SNDTIMEO take a struct timeval of 64-bit fields on RV64 *)
PROCEDURE SetSockOpt0*( fd, level, name, val, len: LONGINT): LONGINT;
VAR tv: ARRAY 4 OF LONGINT;
BEGIN
  IF (level = 1) & ((name = 20) OR (name = 21)) & (len = 8) THEN
    SYSTEM.GET( val, tv[0]); SYSTEM.GET( val+4, tv[2]); tv[1] := 0; tv[3] := 0;
    IF tv[0] < 0 THEN tv[1] := -1 END;
    RETURN SetSockOpt( fd, level, name, SYSTEM.ADR( tv[0]), 16)
  END;
  RETURN SetSockOpt( fd, level, name, val, len)
END SetSockOpt0;

PROCEDURE GetSockOpt0*( fd, level, name, val, lenadr: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 209);
  SYSTEM.CODE( LWr14);    (* 5th parameter from sp+16 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END GetSockOpt0;

PROCEDURE Shutdown0*( fd, how: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 210);
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END Shutdown0;

PROCEDURE SendTo0*( fd, buf, len, flags, addr, addrlen: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 206);
  SYSTEM.CODE( LWr14);    (* 5th parameter from sp+16 *)
  SYSTEM.CODE( LWr15);    (* 6th parameter from sp+20 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END SendTo0;

PROCEDURE RecvFrom0*( fd, buf, len, flags, addr, lenadr: LONGINT): LONGINT;
BEGIN
  SYSTEM.PUTREG( NRR, 207);
  SYSTEM.CODE( LWr14);    (* 5th parameter from sp+16 *)
  SYSTEM.CODE( LWr15);    (* 6th parameter from sp+20 *)
  SYSTEM.CODE( ECALL);
  SYSTEM.CODE( JALR);
END RecvFrom0;

(* polpo: the nonblocking sockets of Sockets, as unixNet of norayr/Internet has them, made of Socket0,
  Accept40, IOCtl0, GetSockOpt0, SetSockOpt0 and Select0 with the numbers of this architecture *)

PROCEDURE SocketNonblocking0*( domain, type, protocol: LONGINT): LONGINT;
CONST SockNonblock = 800H; SockCloexec = 80000H;
BEGIN
  RETURN Socket0( domain, type + SockNonblock + SockCloexec, protocol)
END SocketNonblocking0;

(** clear (blocking) or set O_NONBLOCK of fd *)
PROCEDURE SetBlocking0*( fd: LONGINT; blocking: BOOLEAN): LONGINT;
CONST FIONBIO = 5421H;
VAR on: LONGINT;
BEGIN
  IF blocking THEN on := 0 ELSE on := 1 END;
  RETURN IOCtl0( fd, FIONBIO, SYSTEM.ADR( on))
END SetBlocking0;

(** accept a connection of fd as a nonblocking socket, closed on exec *)
PROCEDURE AcceptNonblocking0*( fd, addr, lenadr: LONGINT): LONGINT;
CONST SockNonblock = 800H; SockCloexec = 80000H;
BEGIN
  RETURN Accept40( fd, addr, lenadr, SockNonblock + SockCloexec)
END AcceptNonblocking0;

(** a result of Connect0: the connection is still being made *)
PROCEDURE Pending0*( result: LONGINT): BOOLEAN;
CONST EINPROGRESS = 115; EALREADY = 114;
BEGIN
  RETURN (result = -EINPROGRESS) OR (result = -EALREADY)
END Pending0;

(** a result of a nonblocking call: it would have to wait *)
PROCEDURE WouldBlock0*( result: LONGINT): BOOLEAN;
CONST EAGAIN = 11;
BEGIN
  RETURN result = -EAGAIN
END WouldBlock0;

(** a result of a call interrupted by a signal *)
PROCEDURE Interrupted0*( result: LONGINT): BOOLEAN;
CONST EINTR = 4;
BEGIN
  RETURN result = -EINTR
END Interrupted0;

(** the pending error of socket fd (SO_ERROR), negative; 0 if none *)
PROCEDURE SocketError0*( fd: LONGINT): LONGINT;
CONST SolSocket = 1; SoError = 4;
VAR e, n, r: LONGINT;
BEGIN
  e := 0; n := 4; r := GetSockOpt0( fd, SolSocket, SoError, SYSTEM.ADR( e), SYSTEM.ADR( n));
  IF r < 0 THEN RETURN r END;
  RETURN -e
END SocketError0;

(** SO_LINGER of 0 seconds: closing fd resets the connection and drops the data not sent *)
PROCEDURE Abortive0*( fd: LONGINT): LONGINT;
CONST SolSocket = 1; SoLinger = 13;
VAR l: ARRAY 2 OF LONGINT;
BEGIN
  l[ 0] := 1; l[ 1] := 0;
  RETURN SetSockOpt0( fd, SolSocket, SoLinger, SYSTEM.ADR( l[ 0]), 8)
END Abortive0;

(** wait up to ms milliseconds (below 0: without a limit) until fd can be read (write: written), or has
  an error or was closed by the other side: 0 at the timeout, above 0 when ready, below 0 an error. Made
  with select, fd must be below 1024 *)
PROCEDURE Poll0*( fd: LONGINT; write: BOOLEAN; ms: LONGINT): LONGINT;
VAR set: ARRAY 32 OF SET; tv: ARRAY 2 OF LONGINT; i, t: LONGINT;
BEGIN
  IF fd < 0 THEN RETURN -9 END;
  IF fd >= 1024 THEN RETURN -22 END;
  i := 0; WHILE i < 32 DO set[ i] := {}; INC( i) END;
  INCL( set[ fd DIV 32], fd MOD 32);
  t := 0;
  IF ms >= 0 THEN tv[ 0] := ms DIV 1000; tv[ 1] := ms MOD 1000 * 1000; t := SYSTEM.ADR( tv[ 0]) END;
  IF write THEN RETURN Select0( fd + 1, 0, SYSTEM.ADR( set[ 0]), 0, t)
  ELSE RETURN Select0( fd + 1, SYSTEM.ADR( set[ 0]), 0, 0, t)
  END
END Poll0;

END Linux0.
