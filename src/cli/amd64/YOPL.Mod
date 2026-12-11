MODULE YOPL;  (* RC 14.3.90 / 8.9.93 *)  (* object model 9.2.94 *)
(* low level code generator for x86-64 with 32-bit values and addresses *)
(*
  polpo: made from the AArch64 back end QOPL (itself from POPL and Peter Matthias' RISC-V back end VOPL).

  Values have 32 bits: the 32-bit operations clear the upper half of a register, so that a register
  holding an address below 4 GB is that address as a 64-bit one. The memory of polpo lies below 2 GB.
  Floating point: SSE2, a REAL single precision, a LONGREAL double, in xmm0..xmm15.

  Code is a sequence of bytes; pc counts them. The object file holds the code as 32-bit words, and every
  procedure starts at a multiple of 4 bytes, as entries, commands and the positions of the references
  are counted in 32-bit words there.

  Registers (the hardware numbers): rax, rcx, rdx (T0, T1, T2) are temporaries of the code patterns
  (rax and rdx of division, cl the count of a shift), r11 (TI) holds addresses the loader writes;
  rsp the stack pointer, rbp the frame pointer; r8..r10 arguments (r8 also the result), xmm0..xmm2
  floating point arguments (xmm0 the result), xmm15 a temporary; rbx, rsi, rdi, r12..r15 and xmm1..xmm14
  for the expressions and variables. Number 31 stands for zero in conditions and stores.

  Frames: CALL leaves the return address below the stack pointer of the caller, which is the frame pointer
  of the callee: the arguments the caller stored at its stack pointer are at FP+0.., the return address at
  FP-8, then the variables, the saved registers and the area of the calls.

  Conditions are compared when they are used (CMP, UCOMISS, UCOMISD), then Jcc or SETcc.

  Links: a chain of 32-bit fields (of JMP, Jcc, CALL, MOV r32, imm32, or a RIP-relative displacement)
  keeps in each the distance in bytes to the previous one, minus 1 (-1 ends the chain); chain positions
  are those of the fields. The global variables and constants of the module are reached RIP-relative
  (they lie at fixed distances below the code); an address of another module (a variable, a procedure,
  a type descriptor) is MOV r11d, imm32 with the imm32 written by the loader, a call into another module
  CALL rel32 with the rel32 written by the loader (Linux0.Fixup tells them by the byte before the field).
*)

  IMPORT OPM:=ROPM, OPS:=ROPS, OPT:=ROPT, S := SYSTEM;

  TYPE
    Item* = RECORD
      mode*, mnolev*, descmode*: SHORTINT;  (* mnolev < 0 -> mno = -mnolev *)
      typ*: OPT.Struct;
      reg*, reg2*: LONGINT;  (* LONGINT instead of SHORTINT to avoid truncation during multiplication with constants *)
      offset*: LONGINT;
      Tjmp*, Fjmp*: LONGINT;
      obj*: OPT.Object
    END ;

  CONST
    NEWDATA=TRUE;  (* consts at negative offsets to sb, vars directly before code *)

    pcahead*=0;
    RegSize*=32;  (* integer register size *)
    FPRegDist*=1;
    ZeroTrap=10;

    (* item base modes (=object modes) *)
    Var* = 1; VarPar* = 2; Con* = 3; LProc* = 6; XProc* = 7; CProc* = 9; IProc* = 10; TProc* = 13;
    (* item modes (must not overlap item basemodes,  > 13) *)
    Based* = 14; Cond* = 15; Reg* = 16;

    (* register usage *)
    T0*= 0; T1*= 1; T2*=2; TI*=11;  (* temporary registers: rax, rcx, rdx; r11 *)
    FT0* = 47;  (* xmm15, temporary *)
    ARI*=8; RRI*=8; ARF*=32; RRF*=32; (* argument reg, Return reg *)
    SP* = 4; FP* = 5; ZR* = 31; RA* = -1; VirtualFP* = OPM.MaxRegNr + 1;
    ReservedIRegs={T0, T1, T2, SP, FP, ARI..ARI+2, TI};

    CallerSavedR = {6, 7, 8..10};
    CalleeSavedR = {3, 12..15};
    CallerSavedF = {0..7};
    CalleeSavedF = {8..14};

    Dbl* = 1;  (* added to a floating point operation: double precision *)

  TYPE
    RegSet* = RECORD
      r*, f*: SET;
      frozen*: SET  (* polpo: frozenR in SaveRegisters, back in RestoreRegisters *)
    END ;

(* Items:

  the fields mnolev and typ are set for all modes in OPV.
  mnolev is not set for non-allocated constants.

   mode  | reg   reg2  offset  Tjmp  Fjmp
------------------------------------------
 1 Var   |             adr
 2 VarPar|             adr
 3 Con   |             val
         |             adr     len         (for string)
 6 LProc |
 7 XProc |  (* exported or assigned *)
 9 CProc |
10 IProc |
13 TProc | tag         mthno   0/1         (0 = normal / 1 = super call)
14 Based | r           offset              (r may be VirtualFP)
15 Cond  | rs    rt    cond    Tjmp  Fjmp  (rs, rt >= 32: floating point registers; descmode 1: double)
16 Reg   | r                               ( if r < 32 then general register r else FPA register r - 32 )
                                           (r cannot be VirtualFP)

field descmode is the mode of an open array descriptor, reg2 -> reg, Tjmp -> offset
*)

  TYPE
    Label* = LONGINT;

  VAR
    level*: SHORTINT;
    pc*, resCallArea*: LONGINT;
    InterProcInf*: BOOLEAN;  (* inter-procedural information about register allocation *)
    sb*: LONGINT;
    defaultCalleeUsed*: RegSet;
    dynArrCopied*, LeafProc*: BOOLEAN;
    KNewRec*, KNewSys*, KNewArr*, GlobData*: OPT.Object;

  CONST
    (* structure forms *)
    Undef = 0; Byte* = 1; Bool* = 2; Char* = 3; SInt* = 4; Int* = 5; LInt* = 6;
    Real* = 7; LReal* = 8; Set* = 9; String* = 10; NilTyp* = 11; NoTyp* = 12;
    Pointer* = 13; ProcTyp* = 14; Comp* = 15;
    intSet* = {SInt..LInt}; realSet* = {Real, LReal};

    (* composite structure forms *)
    Basic* = 1; Array* = 2; DynArr* = 3; Record* = 4;

    (* object modes *)
    Fld = 4; Typ = 5; Head = 12;

    (* module visibility of objects *)
    internal = 0; external = 1; externalR = 2;

    (* history of imported objects *)
    inserted = 0; same = 1; pbmodified = 2; pvmodified = 3; removed = 4; inconsistent = 5;

    (* procedure flags (conval^.setval) *)
    hasBody = 1; isRedef = 2; slNeeded* = 3; alreadyCalled (*back-end only *) = 16;

    (* register usage *)
    TempReg* = 0; VarReg* = 1; FrozenReg* = 2; (* register classes *)

    (* conditions of Cond items and PutBC: EQ, NE, LT, GE, GT, LE, + 8 unsigned; ODD = negated *)
    BEQ*=0; BNE*=1; BLT*=2; BGE*=3; BGT*=4; BLE*=5; BLTU*=10; BGEU*=11; BGTU*=12; BLEU*=13;

    (* the operations of PutR (d := a op b) and PutI (d := a op imm), named as on the PowerPC *)
    ADD*=1; SUB*=2; AND*=3; ANDC*=4; ORR*=5; XOR*=6; NOR*=7; SLW*=8; SRW*=9; SRAW*=10;
    MULLW*=11; DIVW*=12; DIVWU*=13; ROTRW*=14;
    ADDI*=21; SLLI*=22; SRLI*=23; SRAI*=24; ANDI*=25; ORI*=26; XORI*=27; MULLI*=28; ROTRI*=29;

    (* loads and stores of PutD (rt, d(ra)) *)
    LBZ*=101; LBSX*=102; LHZ*=103; LHA*=104; LWZ*=105; STB*=106; STH*=107; STW*=108;
    LFS*=109; LFD*=110; STFS*=111; STFD*=112;

    (* floating point operations of PutF and PutFPA; + Dbl double *)
    FADD*=200; FSUB*=202; FMUL*=204; FDIV*=206; FNEG*=208; FABS*=210; FMOV*=212;
    FCVTDS*=214;  (* single to double *)
    FCVTSD*=216;  (* double to single *)

    (* restrictions *)
    CodeLength = 262144;  (* bytes: entries are 16-bit numbers of words *)
    CodeLim = CodeLength - 2000;
    MaxEntryCode = 256;  (* bytes *)
    ConstLength = 16384;  (* strings, reals, type descriptors; conx is an INTEGER *)
    MaxComs = 128;
    MaxExts = 15;
    MaxLittleFrame = 512;

    NoShift = MAX(INTEGER);

  VAR
    locUsedR, calleesUsedR, mayBeUsedR, tempLiveR, permLiveR, frozenR: SET;  (* r IN frozenR => r IN tempLiveR *)
    locUsedF, calleesUsedF, mayBeUsedF, tempLiveF, permLiveF: SET;
    saved: RegSet;
    thisProc: LONGINT;
    NoFP, RegsSaved: BOOLEAN;
    frameSize, callArea, stackExt: LONGINT;
    loadOp, storeOp: ARRAY 16 OF LONGINT;
    conx, adjlx, lacx, shiftx, curshiftx: INTEGER;
    CodeOvF: BOOLEAN;
    code:  ARRAY CodeLength OF CHAR;
    constant: ARRAY ConstLength OF CHAR;
    adjustLink: ARRAY 4096 OF LONGINT;  (* fields of this procedure whose distance changes when its code moves *)
    localAccess: ARRAY 4096 OF LONGINT;  (* displacements to SP the frame size is added to *)
    localOffset: ARRAY 4096 OF LONGINT;  (* their offsets to the virtual frame pointer *)
    shiftTab: ARRAY 512 OF INTEGER;  (* one for each procedure *)
    nofdesc: INTEGER;
    hostBig: BOOLEAN;  (* the compiler runs on a big-endian machine *)

  (* ---- bytes ---- *)

  PROCEDURE B1(b: LONGINT);
  BEGIN
    IF pc < CodeLength THEN code[pc] := CHR(b MOD 100H) END; INC(pc)
  END B1;

  PROCEDURE B4(w: LONGINT);
  BEGIN B1(w); B1(S.LSH(w, -8)); B1(S.LSH(w, -16)); B1(S.LSH(w, -24))
  END B4;

  PROCEDURE Get4(p: LONGINT): LONGINT;  (* the 32-bit field at p *)
  BEGIN
    RETURN ORD(code[p]) + ASH(ORD(code[p+1]), 8) + ASH(ORD(code[p+2]), 16) + ASH(ORD(code[p+3]), 24)
  END Get4;

  PROCEDURE Set4(p, w: LONGINT);
  BEGIN
    code[p] := CHR(w MOD 100H); code[p+1] := CHR(S.LSH(w, -8) MOD 100H);
    code[p+2] := CHR(S.LSH(w, -16) MOD 100H); code[p+3] := CHR(S.LSH(w, -24) MOD 100H)
  END Set4;

  PROCEDURE Put*(instr: LONGINT);  (* SYSTEM.CODE: 4 bytes, the lowest first *)
  BEGIN B4(instr)
  END Put;

  (* ---- instructions ---- *)

  PROCEDURE Op(op: LONGINT);  (* the opcode bytes: 0Fxx two of them *)
  BEGIN
    IF op > 0FFH THEN B1(op DIV 100H) END; B1(op)
  END Op;

  (* rex for the reg field r, the index x, the base or rm b; w: 64 bits; b8: byte registers *)
  PROCEDURE Rex(w, r, x, b: LONGINT; b8: BOOLEAN);
    VAR rex: LONGINT;
  BEGIN
    rex := 40H + 8*w + 4*(r DIV 8 MOD 2) + 2*(x DIV 8 MOD 2) + b DIV 8 MOD 2;
    IF (rex # 40H) OR b8 & ((r >= 4) & (r < 8) OR (b >= 4) & (b < 8)) THEN B1(rex) END
  END Rex;

  (* pre (66, F2, F3 or 0) op reg, rm: both registers *)
  PROCEDURE RR(pre, op, w, reg, rm: LONGINT; b8: BOOLEAN);
  BEGIN
    IF pre # 0 THEN B1(pre) END;
    Rex(w, reg, 0, rm, b8); Op(op); B1(0C0H + (reg MOD 8)*8 + rm MOD 8)
  END RR;

  (* pre op reg, [base + disp]; returns the position of the displacement (forced 32 bits with long) *)
  PROCEDURE RM(pre, op, w, reg, base, disp: LONGINT; b8, long: BOOLEAN): LONGINT;
    VAR bb, mod, p: LONGINT;
  BEGIN
    IF pre # 0 THEN B1(pre) END;
    IF b8 THEN Rex(w, reg, 0, base, TRUE) ELSE Rex(w, reg, 0, base, FALSE) END;
    Op(op);
    bb := base MOD 8;
    IF long THEN mod := 2
    ELSIF (disp = 0) & (bb # 5) THEN mod := 0
    ELSIF (disp >= -128) & (disp < 128) THEN mod := 1
    ELSE mod := 2
    END;
    B1(mod*40H + (reg MOD 8)*8 + bb); IF bb = 4 THEN B1(24H) END;
    p := pc;
    IF mod = 1 THEN B1(disp) ELSIF mod = 2 THEN B4(disp) END;
    RETURN p
  END RM;

  (* pre op reg, [rip + disp] to target (a position in the code, or below it), imm bytes after the field *)
  PROCEDURE Rip(pre, op, w, reg, target, imm: LONGINT; b8: BOOLEAN);
  BEGIN
    IF pre # 0 THEN B1(pre) END;
    Rex(w, reg, 0, 0, b8); Op(op); B1(05H + (reg MOD 8)*8);
    adjustLink[adjlx] := pc; INC(adjlx);  (* the code moves, the target stays *)
    B4(target - (pc + 4 + imm))
  END Rip;

  (* the group-1 operation /n (ADD 0, OR 1, AND 4, SUB 5, XOR 6, CMP 7) of r and imm *)
  PROCEDURE Grp1(n, r, imm: LONGINT);
  BEGIN
    IF (imm >= -128) & (imm < 128) THEN RR(0, 83H, 0, n, r, FALSE); B1(imm)
    ELSE RR(0, 81H, 0, n, r, FALSE); B4(imm)
    END
  END Grp1;

  PROCEDURE MovRR(d, s: LONGINT);  (* d := s, 32 bits *)
  BEGIN
    IF d # s THEN RR(0, 89H, 0, s, d, FALSE) END
  END MovRR;

  PROCEDURE LoadConst(rd, val: LONGINT);  (* rd := val *)
  BEGIN
    Rex(0, 0, 0, rd, FALSE); B1(0B8H + rd MOD 8); B4(val)
  END LoadConst;

  (* ---- links ---- *)

  PROCEDURE IsCall(p: LONGINT): BOOLEAN;  (* the field at p is that of CALL rel32 *)
  BEGIN RETURN code[p-1] = 0E8X
  END IsCall;

  PROCEDURE Jump(c, link: LONGINT): LONGINT;  (* Jcc (c < 16) or JMP (c < 0) with the field link; its position *)
    VAR p: LONGINT;
  BEGIN
    IF c < 0 THEN B1(0E9H) ELSE B1(0FH); B1(80H + c) END;
    p := pc; B4(link); RETURN p
  END Jump;

  PROCEDURE CC(c: LONGINT): LONGINT;  (* the x86 condition of c *)
  BEGIN
    CASE c OF
      BEQ: RETURN 4 | BNE: RETURN 5 | BLT: RETURN 12 | BGE: RETURN 13 | BGT: RETURN 15 | BLE: RETURN 14
    | BLTU: RETURN 2 | BGEU: RETURN 3 | BGTU: RETURN 7 | BLEU: RETURN 6
    END
  END CC;

  PROCEDURE SetLink*(VAR link: LONGINT);  (* link: the previous field of the chain or 0; pc: this field *)
  BEGIN
    IF link = 0 THEN link := -1;
    ELSE
      IF link < thisProc + MaxEntryCode THEN adjustLink[adjlx] := pc; INC(adjlx) END;
      link := (link - pc -1);
    END
  END SetLink;

  PROCEDURE Link*(obj: OPT.Object): LONGINT;  (* pc: the field *)
    VAR link: LONGINT;
  BEGIN
    IF (obj.linkadr # 0) & (obj.x < shiftx) THEN DEC(obj.linkadr, LONG(shiftTab[obj.x])) END ;
    obj.x := curshiftx; link := obj.linkadr; obj.linkadr := pc; SetLink(link);
    RETURN link
  END Link;

  (* the field at p jumps or calls to target *)
  PROCEDURE SetTarget(p, target: LONGINT);
  BEGIN Set4(p, target - (p + 4))
  END SetTarget;

  PROCEDURE Fixup*(L: Label);  (* the jump of the field L goes to pc *)
  BEGIN SetTarget(L, pc)
  END Fixup;

  PROCEDURE FixLink*(L: Label);  (* the chain L goes to pc *)
    VAR L1: Label;
  BEGIN
    IF ~CodeOvF & (L # 0) THEN
      REPEAT L1 := L; L := L1 + Get4(L1) + 1; SetTarget(L1, pc) UNTIL L = L1
    END
  END FixLink;

  PROCEDURE FixLinkWith*(L, val: Label);  (* the chain L goes to val - 1 (a label of a loop) *)
    VAR L1: Label;
  BEGIN
    IF ~CodeOvF & (L # 0) THEN
      REPEAT L1 := L; L := L1 + Get4(L1) + 1; SetTarget(L1, val - 1) UNTIL L = L1
    END
  END FixLinkWith;

  PROCEDURE MergedLinks*(L0, L1: Label): Label;
    VAR L2, L3: Label;
  BEGIN
    IF ~CodeOvF & (L0 # 0) THEN L2 := L0;
      LOOP L3 := L2 + Get4(L2) + 1; IF L3 = L2 THEN EXIT END; L2 := L3 END;
      Set4(L2, L1 - 1 - L2);
      RETURN L0
    ELSE RETURN L1
    END
  END MergedLinks;

  (* jump (JMP) to the chain loc, the field joins it *)
  PROCEDURE FJ*(VAR loc: Label);
    VAR link: LONGINT;
  BEGIN
    IF loc = 0 THEN link := -1 ELSE link := loc - (pc + 1) - 1 END;
    loc := Jump(-1, link)
  END FJ;

  PROCEDURE BJ*(loc: Label);  (* jump back to loc - 1 *)
    VAR p: LONGINT;
  BEGIN p := Jump(-1, 0); SetTarget(p, loc - 1)
  END BJ;

  PROCEDURE PutBCTo*(c, target: LONGINT);  (* jump on condition c to target *)
    VAR p: LONGINT;
  BEGIN p := Jump(CC(c), 0); SetTarget(p, target)
  END PutBCTo;

  PROCEDURE PutBCChain*(c: LONGINT; VAR L: Label);  (* jump on condition c, the field added to the chain L *)
    VAR link: LONGINT;
  BEGIN
    IF L = 0 THEN link := -1 ELSE link := L - (pc + 2) - 1 END;
    L := Jump(CC(c), link)
  END PutBCChain;

  PROCEDURE PutB*(VAR L: Label);  (* jump, the field added to the chain L *)
  BEGIN FJ(L)
  END PutB;

  PROCEDURE CallTo*(target: LONGINT);  (* CALL target, a procedure compiled before *)
  BEGIN
    B1(0E8H); adjustLink[adjlx] := pc; INC(adjlx); B4(target - (pc + 4))
  END CallTo;

  PROCEDURE CallChain*(obj: OPT.Object);  (* CALL obj, a procedure of the module compiled later *)
  BEGIN B1(0E8H); B4(Link(obj))
  END CallChain;

  PROCEDURE CallExt*(obj: OPT.Object);  (* call into another module (or the Kernel runtime), fixed by the loader *)
  BEGIN B1(0E8H); B4(Link(obj))
  END CallExt;

  PROCEDURE PutBLR*(r: LONGINT);  (* call the address in r *)
  BEGIN RR(0, 0FFH, 0, 2, r, FALSE)
  END PutBLR;

  PROCEDURE PutBR*(r: LONGINT);  (* jump to the address in r *)
  BEGIN RR(0, 0FFH, 0, 4, r, FALSE)
  END PutBR;

  PROCEDURE PutByte*(b: LONGINT);  (* a byte of a code procedure *)
  BEGIN B1(b)
  END PutByte;

  (* jump to entry r of the table of 5-byte JMPs that follows (made by CaseJump) *)
  PROCEDURE PutCase*(r: LONGINT);
  BEGIN
    RR(0, 6BH, 0, T0, r, FALSE); B1(5);  (* imul eax, r, 5 *)
    B1(4CH); B1(8DH); B1(1DH); B4(6);  (* lea r11, [rip + 6]: the table after the add and the jmp *)
    RR(0, 01H, 0, T0, TI, FALSE);  (* add r11d, eax *)
    RR(0, 0FFH, 0, 4, TI, FALSE)  (* jmp r11 *)
  END PutCase;

  PROCEDURE Align4*;  (* the next instruction at a multiple of 4 bytes *)
  BEGIN WHILE pc MOD 4 # 0 DO B1(0CCH) END
  END Align4;

  (* ---- operations ---- *)

  PROCEDURE Shift(n, d, a, b: LONGINT);  (* d := a shifted (/n of D3) by b *)
  BEGIN
    ASSERT(d # T1);
    IF d = b THEN MovRR(T1, b); MovRR(d, a) ELSE MovRR(d, a); MovRR(T1, b) END;
    RR(0, 0D3H, 0, n, d, FALSE)
  END Shift;

  PROCEDURE Divide(signed: BOOLEAN; a, b: LONGINT);  (* eax := a quot b, edx := a rem b *)
  BEGIN
    IF (b = T0) OR (b = T2) THEN MovRR(T1, b); b := T1 END;
    MovRR(T0, a);
    IF signed THEN B1(99H); RR(0, 0F7H, 0, 7, b, FALSE)  (* cdq; idiv *)
    ELSE RR(0, 31H, 0, T2, T2, FALSE); RR(0, 0F7H, 0, 6, b, FALSE)  (* xor edx, edx; div *)
    END
  END Divide;

  PROCEDURE PutR*(op, d, a, b: LONGINT);  (* d := a op b; SUB: a - b *)
    VAR c: LONGINT;
  BEGIN
    CASE op OF
      ADD, AND, ORR, XOR:
        CASE op OF ADD: c := 01H | AND: c := 21H | ORR: c := 09H | XOR: c := 31H END;
        IF d = b THEN b := a; a := d END;
        MovRR(d, a); RR(0, c, 0, b, d, FALSE)
    | SUB:
        IF d = b THEN RR(0, 0F7H, 0, 3, d, FALSE); RR(0, 01H, 0, a, d, FALSE)  (* neg; add *)
        ELSE MovRR(d, a); RR(0, 29H, 0, b, d, FALSE)
        END
    | ANDC: MovRR(T0, b); RR(0, 0F7H, 0, 2, T0, FALSE); MovRR(d, a); RR(0, 21H, 0, T0, d, FALSE)  (* not; and *)
    | NOR: PutR(ORR, d, a, b); RR(0, 0F7H, 0, 2, d, FALSE)
    | SLW: Shift(4, d, a, b)
    | SRW: Shift(5, d, a, b)
    | SRAW: Shift(7, d, a, b)
    | ROTRW: Shift(1, d, a, b)
    | MULLW:
        IF d = b THEN b := a; a := d END;
        MovRR(d, a); RR(0, 0FAFH, 0, d, b, FALSE)
    | DIVW: Divide(TRUE, a, b); MovRR(d, T0)
    | DIVWU: Divide(FALSE, a, b); MovRR(d, T0)
    END
  END PutR;

  PROCEDURE PutI*(op, d, a, imm: LONGINT);  (* d := a op imm; a may be VirtualFP for ADDI *)
    VAR p, n: LONGINT;
  BEGIN
    CASE op OF
      ADDI:
        IF a = VirtualFP THEN  (* the frame size is added in Exit *)
          p := RM(0, 8DH, 0, d, SP, 0, FALSE, TRUE); localAccess[lacx] := p; localOffset[lacx] := imm; INC(lacx)
        ELSIF d = a THEN IF imm # 0 THEN Grp1(0, d, imm) END
        ELSE p := RM(0, 8DH, 0, d, a, imm, FALSE, FALSE)  (* lea, 32 bits *)
        END
    | SLLI, SRLI, SRAI, ROTRI:
        MovRR(d, a); imm := imm MOD 32;
        IF imm # 0 THEN
          CASE op OF SLLI: n := 4 | SRLI: n := 5 | SRAI: n := 7 | ROTRI: n := 1 END;
          RR(0, 0C1H, 0, n, d, FALSE); B1(imm)
        END
    | ANDI, ORI, XORI:
        CASE op OF ANDI: n := 4 | ORI: n := 1 | XORI: n := 6 END;
        MovRR(d, a); Grp1(n, d, imm)
    | MULLI:
        IF (imm >= -128) & (imm < 128) THEN RR(0, 6BH, 0, d, a, FALSE); B1(imm)
        ELSE RR(0, 69H, 0, d, a, FALSE); B4(imm)
        END
    END
  END PutI;

  (* rt := [rn + off] or [rn + off] := rt; rn VirtualFP: the frame size is added in Exit; rt ZR: store 0 *)
  PROCEDURE PutD*(op, rt, rn, off: LONGINT);
    VAR p, pre, opc, w: LONGINT; b8, long: BOOLEAN;
  BEGIN
    long := rn = VirtualFP; IF long THEN rn := SP END;
    IF rt >= 32 THEN rt := rt - 32 END;
    w := 0; pre := 0; b8 := FALSE;
    IF rt = ZR THEN  (* MOV m, imm *)
      CASE op OF
        STB: p := RM(0, 0C6H, 0, 0, rn, off, FALSE, long); B1(0)
      | STH: p := RM(66H, 0C7H, 0, 0, rn, off, FALSE, long); B1(0); B1(0)
      | STW: p := RM(0, 0C7H, 0, 0, rn, off, FALSE, long); B4(0)
      END
    ELSE
      CASE op OF
        LBZ: opc := 0FB6H | LBSX: opc := 0FBEH | LHZ: opc := 0FB7H | LHA: opc := 0FBFH | LWZ: opc := 8BH
      | STB: opc := 88H; b8 := TRUE | STH: opc := 89H; pre := 66H | STW: opc := 89H
      | LFS: opc := 0F10H; pre := 0F3H | LFD: opc := 0F10H; pre := 0F2H
      | STFS: opc := 0F11H; pre := 0F3H | STFD: opc := 0F11H; pre := 0F2H
      END;
      p := RM(pre, opc, w, rt, rn, off, b8, long)
    END;
    IF long THEN localAccess[lacx] := p; localOffset[lacx] := off; INC(lacx) END
  END PutD;

  (* the same with the module's global variables and constants: [rip + off - (the code's start)] *)
  PROCEDURE PutDGlobal(op, rt, off: LONGINT);
    VAR pre, opc: LONGINT; b8: BOOLEAN;
  BEGIN
    IF rt >= 32 THEN rt := rt - 32 END;
    pre := 0; b8 := FALSE;
    IF rt = ZR THEN
      CASE op OF
        STB: Rip(0, 0C6H, 0, 0, off, 1, FALSE); B1(0)
      | STH: Rip(66H, 0C7H, 0, 0, off, 2, FALSE); B1(0); B1(0)
      | STW: Rip(0, 0C7H, 0, 0, off, 4, FALSE); B4(0)
      END
    ELSE
      CASE op OF
        LBZ: opc := 0FB6H | LBSX: opc := 0FBEH | LHZ: opc := 0FB7H | LHA: opc := 0FBFH | LWZ: opc := 8BH
      | STB: opc := 88H; b8 := TRUE | STH: opc := 89H; pre := 66H | STW: opc := 89H
      | LFS: opc := 0F10H; pre := 0F3H | LFD: opc := 0F10H; pre := 0F2H
      | STFS: opc := 0F11H; pre := 0F3H | STFD: opc := 0F11H; pre := 0F2H
      | ADDI: opc := 8DH
      END;
      Rip(pre, opc, 0, rt, off, 0, b8)
    END
  END PutDGlobal;

  PROCEDURE PutExt*(signed16: BOOLEAN; d, a: LONGINT);  (* d := a as SHORTINT or INTEGER, sign extended *)
  BEGIN
    IF signed16 THEN RR(0, 0FBFH, 0, d, a, FALSE) ELSE RR(0, 0FBEH, 0, d, a, TRUE) END
  END PutExt;

  PROCEDURE PutNeg*(d, a: LONGINT);  (* d := -a *)
  BEGIN MovRR(d, a); RR(0, 0F7H, 0, 3, d, FALSE)
  END PutNeg;

  PROCEDURE PutMov*(d, a: LONGINT);  (* d := a, general registers *)
  BEGIN MovRR(d, a)
  END PutMov;

  (* ft := fa op fb (single, + Dbl double); unary: ft := op fb; register numbers MOD 32 *)
  PROCEDURE PutF*(op, ft, fa, fb: LONGINT);
    VAR pre, base, c: LONGINT;
  BEGIN
    ft := ft MOD 32; fa := fa MOD 32; fb := fb MOD 32;
    base := op - op MOD 2; IF ODD(op) THEN pre := 0F2H ELSE pre := 0F3H END;
    CASE base OF
      FADD, FSUB, FMUL, FDIV:
        CASE base OF FADD: c := 0F58H | FSUB: c := 0F5CH | FMUL: c := 0F59H | FDIV: c := 0F5EH END;
        IF ft = fa THEN RR(pre, c, 0, ft, fb, FALSE)
        ELSIF ft # fb THEN RR(0, 0F28H, 0, ft, fa, FALSE); RR(pre, c, 0, ft, fb, FALSE)  (* movaps *)
        ELSIF (base = FADD) OR (base = FMUL) THEN RR(pre, c, 0, ft, fa, FALSE)
        ELSE RR(0, 0F28H, 0, FT0 - 32, fa, FALSE); RR(pre, c, 0, FT0 - 32, fb, FALSE); RR(0, 0F28H, 0, ft, FT0 - 32, FALSE)
        END
    | FNEG, FABS:  (* the sign bit in rax *)
        IF ODD(op) THEN RR(66H, 0F7EH, 1, fb, T0, FALSE)  (* movq rax, xmm *)
        ELSE RR(66H, 0F7EH, 0, fb, T0, FALSE)  (* movd eax, xmm *)
        END;
        IF base = FNEG THEN
          IF ODD(op) THEN RR(0, 0FBAH, 1, 7, T0, FALSE); B1(63) ELSE Grp1(6, T0, 80000000H) END  (* btc rax, 63; xor *)
        ELSE
          IF ODD(op) THEN RR(0, 0FBAH, 1, 6, T0, FALSE); B1(63) ELSE Grp1(4, T0, 7FFFFFFFH) END  (* btr rax, 63; and *)
        END;
        IF ODD(op) THEN RR(66H, 0F6EH, 1, ft, T0, FALSE) ELSE RR(66H, 0F6EH, 0, ft, T0, FALSE) END
    | FMOV: IF ft # fb THEN RR(0, 0F28H, 0, ft, fb, FALSE) END
    | FCVTDS: RR(0F3H, 0F5AH, 0, ft, fb, FALSE)  (* cvtss2sd *)
    | FCVTSD: RR(0F2H, 0F5AH, 0, ft, fb, FALSE)  (* cvtsd2ss *)
    END
  END PutF;

  PROCEDURE ReserveCallArea*;  (* sub esp, imm32 with the size of the call area written in Exit *)
  BEGIN resCallArea := pc; RR(0, 81H, 0, 5, SP, FALSE); B4(0)
  END ReserveCallArea;

  PROCEDURE PutTrap*( nr: LONGINT);  (* UD2, then the number (2 bytes) *)
  BEGIN B1(0FH); B1(0BH); B1(nr); B1(S.LSH(nr, -8))
  END PutTrap;

  PROCEDURE PutCmp*(unsigned: BOOLEAN; rs, rt: LONGINT);  (* 31: zero *)
  BEGIN
    IF (rs = ZR) & (rt = ZR) THEN RR(0, 39H, 0, T0, T0, FALSE)  (* equal *)
    ELSIF rt = ZR THEN RR(0, 85H, 0, rs, rs, FALSE)  (* test *)
    ELSIF rs = ZR THEN HALT(100)  (* Compare swaps the operands *)
    ELSE RR(0, 39H, 0, rt, rs, FALSE)  (* cmp rs, rt *)
    END
  END PutCmp;

  PROCEDURE PutCmpI*(unsigned: BOOLEAN; rs, imm: LONGINT);
  BEGIN
    IF imm = 0 THEN RR(0, 85H, 0, rs, rs, FALSE) ELSE Grp1(7, rs, imm) END
  END PutCmpI;

  PROCEDURE PutTrapUnless*(c, nr: LONGINT);  (* trap nr unless the condition c holds *)
  BEGIN B1(70H + CC(c)); B1(4); PutTrap(nr)
  END PutTrapUnless;

  (* ---- constants ---- *)

  PROCEDURE AllocConst(cadr, len: LONGINT; VAR adr: LONGINT; align: SHORTINT);
  BEGIN
    WHILE ((conx-len) MOD align) #0 DO DEC(conx); constant[conx] := 0X; END ;
    IF conx < 255 THEN OPM.err(230); conx := LEN(constant)-1 END ;
    DEC(conx, SHORT(len));
    adr := conx-LEN(constant)+sb;  (* sb is negative *)
    S.MOVE(cadr, S.ADR(constant[conx]), len);
  END AllocConst;

  PROCEDURE AllocString*(VAR s: ARRAY OF CHAR; len: LONGINT; VAR adr: LONGINT);
  BEGIN AllocConst(S.ADR(s[0]), SHORT(len), adr, 4)
  END AllocString;

  (* n bytes at adr in the byte order of the target, little-endian: reversed on a big-endian host *)
  PROCEDURE AllocNumber(adr, n: LONGINT; VAR cadr: LONGINT);
  VAR b: ARRAY 8 OF CHAR; i: LONGINT;
  BEGIN
    IF hostBig THEN
      i := 0; WHILE i < n DO S.GET(adr + n - 1 - i, b[i]); INC(i) END;
      AllocConst(S.ADR(b[0]), n, cadr, SHORT(SHORT(n)))
    ELSE AllocConst(adr, n, cadr, SHORT(SHORT(n)))
    END
  END AllocNumber;

  PROCEDURE AllocReal*(r: REAL; VAR adr: LONGINT);
  BEGIN AllocNumber(S.ADR(r), 4, adr)
  END AllocReal;

  PROCEDURE AllocLReal*(r: LONGREAL; VAR adr: LONGINT);
  BEGIN AllocNumber(S.ADR(r), 8, adr)
  END AllocLReal;

  PROCEDURE AllocTypDesc*(typ: OPT.Struct);   (* typ^.comp = Record *)
    VAR obj: OPT.Object; name: OPS.Name;
  BEGIN
    IF (typ^.strobj = NIL) OR (typ^.strobj^.mnolev > 0) THEN OPT.IdFPrint(typ);  (* before deleting name *)
      (* insert a global object of that type, in order to find it when in OutCode *)
      name := "@"; OPT.Insert(name, obj); obj^.name := "";  (* avoid err 1 *)
      obj^.mode := Typ; obj^.typ := typ; typ^.strobj := obj  (* obj.linkadr needed, obj^.typ^.strobj = obj else alias ! *)
    END ;
    IF typ^.extlev > MaxExts THEN OPM.err(233) END
  END AllocTypDesc;

  PROCEDURE BegStat*;  (* general-purpose procedure which is called before each statement *)
  BEGIN
    IF pc > CodeLim THEN
      IF ~CodeOvF THEN OPM.err(210); CodeOvF := TRUE END ;
      pc := 0
    END
  END BegStat;

  PROCEDURE EndStat*;  (* general-purpose procedure which is called after each statement *)
  BEGIN
    tempLiveR := {}; tempLiveF := {}; frozenR := {}
    (* frozenR used for open array bases, see OPC.DeRef, and for common design bases, see OPC.CommonDesign *)
  END EndStat;

  PROCEDURE Invert*(VAR cond: LONGINT);
  BEGIN
    IF ODD(cond) THEN DEC(cond) ELSE INC(cond) END
  END Invert;

  (* forward calls and loads of the address of proc, now compiled at pc *)
  PROCEDURE FixBranches(proc: OPT.Object);
    VAR L, L1: Label;
  BEGIN
    L := proc.linkadr;
    IF ~CodeOvF & (L # 0) THEN
      IF proc.x < shiftx THEN DEC(L, LONG(shiftTab[proc.x])); proc.x := NoShift END ;
      REPEAT L1 := L; L := L1 + Get4(L1) + 1; SetTarget(L1, pc) UNTIL L = L1
    END ;
    proc^.linkadr := 0; proc.x := NoShift
  END FixBranches;

  (* ---- registers ---- *)

  PROCEDURE PickR(pool: SET; VAR r: LONGINT): BOOLEAN;  (* TRUE if found *)
    VAR i: LONGINT;
  BEGIN
    pool := pool - ReservedIRegs - tempLiveR - permLiveR;
    IF pool = {} THEN RETURN FALSE END ;
    i := 0;
    WHILE ~(i IN pool) DO INC(i) END ;
    r := i; RETURN TRUE
  END PickR;

  PROCEDURE GetR*(class: SHORTINT; VAR rt: LONGINT);  (* class IN {TempReg, FrozenReg, VarReg} *)
  BEGIN
    ASSERT((rt # VirtualFP) & ((rt # SP) OR (class = TempReg)));
    IF (rt < 0) OR (rt > 31) THEN
      IF class IN {TempReg, FrozenReg} THEN
        IF PickR(locUsedR*CalleeSavedR, rt) OR
          InterProcInf & (~LeafProc & (
            PickR(mayBeUsedR*CallerSavedR, rt) OR PickR(CallerSavedR, rt) OR PickR(mayBeUsedR, rt))) OR
          PickR(CallerSavedR, rt) OR PickR(CalleeSavedR, rt)
        THEN
          INCL(locUsedR, rt); INCL(tempLiveR, rt);
          IF class = FrozenReg THEN INCL(frozenR, rt) END
        ELSE OPM.err(215); rt := 3
        END
      ELSE (* class = VarReg *)
        IF LeafProc & (PickR(CallerSavedR, rt) OR PickR(CalleeSavedR, rt)
          ) OR ~LeafProc & (
            InterProcInf & (
              PickR(mayBeUsedR*CalleeSavedR, rt) OR PickR(CalleeSavedR, rt) OR PickR(mayBeUsedR, rt)) OR
            PickR(CalleeSavedR, rt) OR PickR(CallerSavedR, rt)
          )
        THEN INCL(locUsedR, rt); INCL(permLiveR, rt)
        ELSE OPM.err(215); rt := 3
        END
      END
    ELSE
      IF class = TempReg THEN INCL(tempLiveR, rt)  (* param regs *)
      ELSIF class = FrozenReg THEN INCL(tempLiveR, rt); INCL(frozenR, rt)  (* freeze function *)
      ELSE INCL(permLiveR, rt)  (* param var regs *)
      END
    END
  END GetR;

  PROCEDURE ReleaseR*(r: LONGINT);
  BEGIN
    IF (r >= 0) & (r < 32) & ~(r IN frozenR) THEN EXCL(tempLiveR, r) END
  END ReleaseR;

  PROCEDURE ThawR*(class: SHORTINT; r: LONGINT);  (* class IN {FrozenReg, VarReg} *)
  BEGIN
    IF class = FrozenReg THEN EXCL(frozenR, r); EXCL(tempLiveR, r)
    ELSE EXCL(permLiveR, r)
    END
  END ThawR;

  PROCEDURE PickF(pool: SET; VAR f: LONGINT): BOOLEAN;  (* TRUE if found *)
    VAR i: LONGINT;
  BEGIN
    pool := pool - tempLiveF - permLiveF;
    IF pool = {} THEN RETURN FALSE END ;
    i := 0;
    WHILE (i # 32) & ~(i IN pool) DO INC(i, FPRegDist) END ;
    f := i; RETURN i # 32
  END PickF;

  PROCEDURE GetF*(class: SHORTINT; VAR ft: LONGINT);  (* class IN {TempReg, VarReg} *)
  BEGIN
    ASSERT(ft # VirtualFP);
    IF ft < 32 THEN
      IF class = TempReg THEN
        IF PickF(locUsedF*CalleeSavedF, ft) OR
          InterProcInf & (~LeafProc & (
            PickF(mayBeUsedF*CallerSavedF, ft) OR PickF(CallerSavedF, ft) OR PickF(mayBeUsedF, ft))) OR
          PickF(CallerSavedF, ft) OR PickF(CalleeSavedF, ft)
        THEN
          INCL(locUsedF, ft); INCL(tempLiveF, ft); INC(ft, 32)
        ELSE OPM.err(216); ft := 33
        END
      ELSE (* class = VarReg *)
        IF LeafProc & (PickF(CallerSavedF, ft) OR PickF(CalleeSavedF, ft)
          ) OR ~LeafProc & (
            InterProcInf & (
              PickF(mayBeUsedF*CalleeSavedF, ft) OR PickF(CalleeSavedF, ft) OR PickF(mayBeUsedF, ft)) OR
            PickF(CalleeSavedF, ft) OR PickF(CallerSavedF, ft)
          )
        THEN INCL(locUsedF, ft); INCL(permLiveF, ft); INC(ft, 32)
        ELSE OPM.err(216); ft := 33
        END
      END
    ELSE
      IF class = TempReg THEN INCL(tempLiveF, ft - 32)  (* param regs *)
      ELSE INCL(permLiveF, ft - 32)  (* param var regs *)
      END
    END
  END GetF;

  PROCEDURE ReleaseF*(f: LONGINT);
  BEGIN EXCL(tempLiveF, f - 32)
  END ReleaseF;

  PROCEDURE Release(r: LONGINT);  (* a general or floating point register *)
  BEGIN
    IF r >= 32 THEN ReleaseF(r) ELSE ReleaseR(r) END
  END Release;

  (* Compare the operands of the Cond item x into the flags and return its condition; floating point compares
    set the flags as unsigned ones *)
  PROCEDURE Compare(VAR x: Item): LONGINT;
    VAR rs, rt, c: LONGINT;
  BEGIN
    rs := x.reg; rt := x.reg2; c := x.offset;
    IF rs >= 32 THEN
      IF x.descmode = 1 THEN RR(66H, 0F2EH, 0, rs - 32, rt - 32, FALSE) ELSE RR(0, 0F2EH, 0, rs - 32, rt - 32, FALSE) END;
      IF c MOD 8 >= 2 THEN INC(c, 8)  (* LT, GE, GT, LE as unsigned *)
      ELSE B1(7BH); B1(2); RR(0, 85H, 0, SP, SP, FALSE)  (* unordered (a NaN): jnp over test esp, esp, which clears ZF *)
      END
    ELSIF (rs = ZR) & (rt # ZR) THEN  (* 0 op rt: rt op' 0 *)
      PutCmp(c >= 8, rt, ZR);
      IF c MOD 8 DIV 2 = 1 THEN INC(c, 2) ELSIF c MOD 8 DIV 2 = 2 THEN DEC(c, 2) END
    ELSE PutCmp(c >= 8, rs, rt)
    END;
    RETURN c
  END Compare;

  PROCEDURE PutCond*(VAR x: Item; VAR L: Label);  (* jump on the condition of x, the field added to the chain L *)
    VAR c: LONGINT;
  BEGIN
    c := Compare(x); PutBCChain(c, L);
    Release(x.reg); Release(x.reg2)
  END PutCond;

  PROCEDURE PutCondTo*(VAR x: Item; loc: Label);  (* jump on the condition of x back to loc - 1 *)
    VAR c: LONGINT;
  BEGIN
    c := Compare(x); PutBCTo(c, loc - 1);
    Release(x.reg); Release(x.reg2)
  END PutCondTo;

  PROCEDURE ^Load*(VAR x: Item; rt: LONGINT);  (* returned x.mode = Reg, x.typ must be defined *)

  PROCEDURE LoadFP*(lev: SHORTINT; rt: LONGINT): LONGINT;
    VAR sl: Item;
  BEGIN
    lev := level-lev;
    IF lev = 0 THEN (* local *)
      IF NoFP THEN RETURN VirtualFP ELSE RETURN FP END
    ELSE (* intermediate *)
      sl.mode := Var; sl.mnolev := level; sl.typ := OPT.linttyp;
      sl.offset := 64; Load(sl, rt);
      WHILE lev > 1 DO DEC(lev);
        sl.mode := Based; sl.offset := 0; Load(sl, rt)
      END ;
      RETURN sl.reg
    END
  END LoadFP;

  (* rt := the address of the object of x of another module, written by the loader *)
  PROCEDURE LoadExt(rt: LONGINT; obj: OPT.Object);
  BEGIN
    Rex(0, 0, 0, rt, FALSE); B1(0B8H + rt MOD 8); B4(Link(obj))
  END LoadExt;

  PROCEDURE Base*(VAR x: Item; rt: LONGINT);    (* x.mode IN {Var, VarPar, Based}, returned x.mode = Based *)
    VAR lev: SHORTINT; typ: OPT.Struct; offset: LONGINT;
  BEGIN
    IF rt >= 32 THEN rt := -1 END ;
    lev := x.mnolev;
    CASE x.mode OF
      Var:
        IF (x.offset > 0) & (x.offset < 64) THEN OPM.err(127) END ;
        IF x.offset >= 64 THEN DEC(x.offset, 64) END ;
        IF (lev = 0) & (x.obj = GlobData) THEN (* global, Var only and string const*)
          GetR(TempReg, rt); PutDGlobal(ADDI, rt, x.offset); x.offset := 0; x.reg := rt
        ELSIF lev <= 0 THEN (* extern, or a type descriptor *)
          GetR(TempReg, rt); LoadExt(rt, x.obj); x.reg := rt  (* x.offset stays *)
        ELSE x.reg := LoadFP(lev, rt)
        END
    | VarPar:
        offset := x.offset;
        IF (offset >= 0) & (offset < 64) THEN x.reg := offset; x.offset := 0
        ELSE
          IF offset >= 64 THEN DEC(x.offset, 64) END ;
          typ := x.typ; x.typ := OPT.linttyp;
          x.reg := LoadFP(lev, rt); x.mode := Based; Load(x, rt); x.offset := 0; x.typ := typ
        END
    | Based:
        (* ok *)
    ELSE OPM.err(127); x.reg := 0; x.offset := 0
    END ;
    x.mode := Based
  END Base;

  PROCEDURE AddUpperToBase(VAR x: Item);  (* x.mode = Based: the stack extension added for the virtual FP *)
  BEGIN
    ASSERT(x.mode = Based, 32);
    IF x.reg = VirtualFP THEN INC(x.offset, stackExt) END
  END AddUpperToBase;

  PROCEDURE LoadAddr*(VAR x: Item; rt: LONGINT);  (* returned x.mode = Reg, x.reg # VirtualFP *)
    VAR b: LONGINT;
  BEGIN
    Base(x, rt);
    IF (x.offset # 0) OR (x.reg = VirtualFP) THEN
      AddUpperToBase(x); b := x.reg; ReleaseR(b);
      GetR(TempReg, rt);
      PutI(ADDI, rt, b, x.offset);
      x.reg := rt
    END ;
    x.mode := Reg; x.typ := OPT.linttyp
  END LoadAddr;

  (* rt := the value of the condition c of the flags, 0 or 1: SETcc, MOVZX *)
  PROCEDURE CondValue(c, rt: LONGINT);
  BEGIN
    RR(0, 0F90H + CC(c), 0, 0, rt, TRUE); RR(0, 0FB6H, 0, rt, rt, TRUE)
  END CondValue;

  PROCEDURE Load*(VAR x: Item; rt: LONGINT);  (* returned x.mode = Reg, x.typ must be defined if not Reg*)
    VAR lower, c: LONGINT; f: SHORTINT; L, L2: Label;
  BEGIN
    CASE x.mode OF
      Var:
        f := x.typ^.form; lower := x.offset;
        IF (lower >= 0) & (lower < 64) THEN x.mode := Reg; x.reg := lower
        ELSIF (x.mnolev = 0) & (x.obj = GlobData) THEN (* global *)
          IF lower >= 64 THEN DEC(x.offset, 64) END ;
          IF f IN realSet THEN GetF(TempReg, rt) ELSE GetR(TempReg, rt) END;
          PutDGlobal(loadOp[f], rt, x.offset);
          x.mode := Reg; x.reg := rt;
        ELSE (* local, intermediate or extern *)
          Base(x, rt); Load(x, rt);
        END
    | VarPar:
        Base(x, rt); Load(x, rt)
    | Con:
        GetR(TempReg, rt); LoadConst(rt, x.offset);
        x.mode := Reg; x.reg := rt
    | XProc, IProc:
        GetR(TempReg, rt);
        IF x.mnolev < 0 THEN LoadExt(rt, x.obj)  (* another module's *)
        ELSIF x.obj^.adr MOD 10000H # 0 THEN PutDGlobal(ADDI, rt, x.obj^.adr MOD 10000H * 4)  (* compiled before *)
        ELSE Rex(0, rt, 0, 0, FALSE); B1(8DH); B1(05H + (rt MOD 8)*8); B4(Link(x.obj))  (* lea, fixed by FixBranches *)
        END;
        x.mode := Reg; x.reg := rt
    | Based:
        AddUpperToBase(x);
        f := x.typ^.form;
        ReleaseR(x.reg);
        IF f IN realSet THEN GetF(TempReg, rt) ELSE GetR(TempReg, rt) END;
        PutD(loadOp[f], rt, x.reg, x.offset);
        x.mode := Reg; x.reg := rt;
    | Cond:
        IF (x.Tjmp = 0) & (x.Fjmp = 0) THEN
          c := Compare(x); Release(x.reg); Release(x.reg2);
          GetR(TempReg, rt); CondValue(c, rt)
        ELSE
          GetR(TempReg, rt);
          L := x.Tjmp; PutCond(x, L); FixLink(x.Fjmp); LoadConst(rt, 0); L2 := 0; FJ(L2);
          FixLink(L); LoadConst(rt, 1); FixLink(L2)
        END;
        x.mode := Reg; x.reg := rt
    | Reg:
    ELSE OPM.err(127); x.mode := Reg; x.reg := 3
    END
  END Load;

  PROCEDURE Move*(VAR x, y: Item; xform: SHORTINT);  (* x := y *)
    VAR rx, ry, lower: LONGINT;
  BEGIN
    IF x.mode = Var THEN lower := x.offset;
      IF (lower >= 0) & (lower < 64) THEN x.mode := Reg; x.reg := lower END
    END ;
    IF y.mode # Reg THEN
      IF x.mode = Reg THEN ry := x.reg ELSE ry := -1 END ;
      Load(y, ry)
    END ;
    ry := y.reg;
    CASE x.mode OF
      Var:
        IF (x.mnolev = 0) & (x.obj = GlobData) THEN (* global *)
          IF lower >= 64 THEN DEC(lower, 64) END;
          PutDGlobal(storeOp[xform], ry, lower);
          Release(ry)
        ELSE (* local, intermediate or extern *)
          Base(x, -1); Move(x, y, xform)
        END
    | VarPar:
        Base(x, -1); Move(x, y, xform)
    | Based:
        AddUpperToBase(x); lower := x.offset;
        ReleaseR(x.reg);
        PutD(storeOp[xform], ry, x.reg, lower);
        Release(ry)
    | Reg:
        rx := x.reg;
        IF ry # rx THEN
          IF rx < 32 THEN
            IF ry < 32 THEN MovRR(rx, ry); ReleaseR(ry)
            ELSE OPM.err(713);
            END
          ELSIF rx < 64 THEN
            IF ry < 32 THEN OPM.err(712);
            ELSE PutF(FMOV, rx, 0, ry)
            END
          ELSE OPM.err(708);
          END
        END
    ELSE OPM.err(127)
    END
  END Move;

  PROCEDURE PutSPC*(funct, rt: LONGINT; VAR x, y: Item): LONGINT;  (* rt := x funct y *)
    VAR rx, ry: LONGINT;
  BEGIN
    Load(x, -1); Load(y, -1); rx := x.reg; ry := y.reg;
    ReleaseR(rx); ReleaseR(ry); GetR(TempReg, rt);
    PutR(funct, rt, rx, ry);
    RETURN rt
  END PutSPC;

  PROCEDURE PutIMM*(op, rt: LONGINT; VAR x: Item; imm: LONGINT): LONGINT;  (* rt := x op imm *)
    VAR rx: LONGINT;
  BEGIN
    Load(x, -1); rx := x.reg; ReleaseR(rx); GetR(TempReg, rt);
    PutI(op, rt, rx, imm);
    RETURN rt
  END PutIMM;

  PROCEDURE PutFPA*(func, ft: LONGINT; VAR x, y: Item): LONGINT;  (* ft := x func y; unary: func y *)
    VAR fx, fy: LONGINT;
  BEGIN
    Load(x, -1); Load(y, -1); fx := x.reg; fy := y.reg;
    ReleaseF(fx); ReleaseF(fy);
    GetF( TempReg, ft); ASSERT( (ft>=32) & (ft<64));
    PutF(func, ft, fx, fy);
    RETURN ft
  END PutFPA;

  PROCEDURE IntToReal*(VAR x: Item; ft: LONGINT; single: BOOLEAN);  (* x := FLOAT(x), rounded to the nearest *)
    VAR rx: LONGINT;
  BEGIN
    Load(x, -1); rx := x.reg; ReleaseR(rx); GetF(TempReg, ft);
    IF single THEN RR(0F3H, 0F2AH, 0, ft - 32, rx, FALSE) ELSE RR(0F2H, 0F2AH, 0, ft - 32, rx, FALSE) END;  (* cvtsi2ss/sd *)
    x.mode := Reg; x.reg := ft
  END IntToReal;

  PROCEDURE RealToInt*(VAR x: Item; rt: LONGINT);  (* x := ENTIER(x), rounding toward minus infinity *)
    VAR fx, pre, p: LONGINT;
  BEGIN
    IF x.typ^.form = LReal THEN pre := 0F2H ELSE pre := 0F3H END;
    Load(x, -1); fx := x.reg; ReleaseF(fx); GetR(TempReg, rt);
    RR(pre, 0F2CH, 0, rt, fx - 32, FALSE);  (* cvttss2si/cvttsd2si: toward zero *)
    RR(pre, 0F2AH, 0, FT0 - 32, rt, FALSE);  (* back *)
    IF pre = 0F2H THEN RR(66H, 0F2EH, 0, fx - 32, FT0 - 32, FALSE) ELSE RR(0, 0F2EH, 0, fx - 32, FT0 - 32, FALSE) END;
    B1(73H); p := pc; B1(0);  (* jae: x >= the truncated value *)
    Grp1(5, rt, 1);  (* sub rt, 1 *)
    code[p] := CHR(pc - p - 1);
    x.mode := Reg; x.reg := rt
  END RealToInt;

  PROCEDURE MoveBits*(VAR x: Item; rt: LONGINT; toReal: BOOLEAN);  (* SYSTEM.VAL between REAL and LONGINT *)
    VAR r: LONGINT;
  BEGIN
    Load(x, -1); r := x.reg;
    IF toReal THEN ReleaseR(r); GetF(TempReg, rt); RR(66H, 0F6EH, 0, rt - 32, r, FALSE)  (* movd xmm, r32 *)
    ELSE ReleaseF(r); GetR(TempReg, rt); RR(66H, 0F7EH, 0, r - 32, rt, FALSE)  (* movd r32, xmm *)
    END;
    x.mode := Reg; x.reg := rt
  END MoveBits;

  PROCEDURE Add*(VAR x, y: Item; rt: LONGINT; sub: BOOLEAN);  (* x := x+-y *)
    VAR z: Item; c: LONGINT; xc, yc: BOOLEAN;
  BEGIN
    xc := x.mode = Con; yc := y.mode = Con;
    IF xc & yc THEN
      IF sub THEN DEC(x.offset, y.offset) ELSE INC(x.offset, y.offset) END ;
      RETURN
    END ;
    IF xc & ~sub THEN z := x; x := y; y := z; yc := TRUE END ;
    IF yc THEN
      IF sub & (y.offset # MIN(LONGINT)) THEN y.offset := -y.offset; sub := FALSE END ;
      c := y.offset;
      IF c # 0 THEN
        IF ~sub THEN x.reg := PutIMM(ADDI, rt, x, c)
        ELSE x.reg := PutSPC(SUB, rt, x, y)
        END
      END
    ELSIF sub THEN x.reg := PutSPC(SUB, rt, x, y)
    ELSE x.reg := PutSPC(ADD, rt, x, y)
    END
  END Add;

  PROCEDURE Mul*(VAR x, y: Item; rt: LONGINT);  (* x := x*y *)
    VAR c, n: LONGINT; xc, yc: BOOLEAN;
  BEGIN
    xc := x.mode = Con; yc := y.mode = Con;
    IF xc & yc THEN x.offset := x.offset*y.offset
    ELSE
      IF xc THEN c := x.offset; x := y; y.mode := Con; y.offset := c; yc := TRUE END;
      IF yc THEN c := y.offset;
        n := 0; WHILE (n < 31) & (ASH(1, n) < c) DO INC(n) END;
        IF (c > 0) & (ASH(1, n) = c) THEN
          IF n # 0 THEN x.reg := PutIMM(SLLI, rt, x, n) ELSE Load(x, rt) END
        ELSE x.reg := PutIMM(MULLI, rt, x, c)
        END
      ELSE x.reg := PutSPC(MULLW, rt, x, y)
      END;
      x.mode := Reg
    END
  END Mul;

  PROCEDURE Div*(VAR x, y: Item; rt: LONGINT; mod: BOOLEAN);  (* floored; y > 0, else trap 10 *)
    VAR zeroTrap: BOOLEAN; d, p: LONGINT;
  BEGIN
    zeroTrap := (y.mode # Con) OR (y.offset <= 0);
    Load(x, -1); Load(y, -1);
    ReleaseR(x.reg); GetR(TempReg, rt); ReleaseR(y.reg);
    IF rt = y.reg THEN rt := -1; GetR(TempReg, rt) END;
    IF zeroTrap THEN PutCmpI(FALSE, y.reg, 0); PutTrapUnless(BGT, ZeroTrap) END;
    d := y.reg; IF (d = T0) OR (d = T2) THEN MovRR(T1, d); d := T1 END;
    Divide(TRUE, x.reg, d);  (* eax quotient, edx remainder (with the sign of x) *)
    IF mod THEN  (* r := rem; IF r < 0 THEN INC(r, y) END *)
      RR(0, 85H, 0, T2, T2, FALSE); B1(79H); p := pc; B1(0);  (* test edx, edx; jns *)
      RR(0, 01H, 0, d, T2, FALSE);  (* add edx, y *)
      code[p] := CHR(pc - p - 1);
      MovRR(rt, T2)
    ELSE  (* q := quot; IF rem < 0 THEN DEC(q) END *)
      RR(0, 0C1H, 0, 7, T2, FALSE); B1(31);  (* sar edx, 31: -1 or 0 *)
      RR(0, 01H, 0, T2, T0, FALSE);  (* add eax, edx *)
      MovRR(rt, T0)
    END;
    x.reg := rt
  END Div;

  PROCEDURE LenDesc*(VAR x, len: Item; typ: OPT.Struct);  (* set len to LEN(x, typ^.n), x.typ^.comp = DynArr *)
  BEGIN
    len.mode := x.descmode; len.mnolev := x.mnolev; len.reg := x.reg2; len.offset := x.Tjmp; len.typ := OPT.linttyp;
    IF len.mode = Reg THEN INC(len.reg, typ^.n + 1)
    ELSIF (len.mode IN {Var, VarPar}) & (len.offset >= 0) & (len.offset < 64) THEN (* Reg *) INC(len.offset, typ^.n + 1)
    ELSE INC(len.offset, typ^.n*4 + 4)
    END
  END LenDesc;

  PROCEDURE Size*(VAR x, size: Item; rt: LONGINT; typ: OPT.Struct);  (* size := SIZE(x), x of type typ *)
    VAR len: Item;
  BEGIN
    IF typ^.comp # DynArr THEN size.mode := Con; size.offset := typ^.size
    ELSE Size(x, size, rt, typ^.BaseTyp); LenDesc(x, len, typ); Mul(size, len, rt)
    END
  END Size;

  PROCEDURE SaveRegs(r, f: SET; offset: LONGINT; VAR size: LONGINT);
    VAR i, s: LONGINT; rg, sp: Item;
  BEGIN i := 0; s := 0;
    WHILE i <32 DO
      IF i IN f THEN
        rg.mode := Reg; rg.reg := i + 32; sp.mode := Based; sp.reg := SP; sp.offset := offset;
        Move(sp, rg, LReal); INC(offset, 8); INC(s, 8)
      END ;
      INC(i, FPRegDist)
    END ;
    i := 0;
    WHILE i <32 DO
      IF i IN r THEN
        rg.mode := Reg; rg.reg := i; sp.mode := Based; sp.reg := SP; sp.offset := offset;
        Move(sp, rg, LInt); INC(offset, 4); INC(s, 4)
      END ;
      INC(i)
    END ;
    size := s + s MOD 8
  END SaveRegs;

  PROCEDURE RestoreRegs(r, f: SET; offset, base: LONGINT; VAR size: LONGINT);
    VAR i, s: LONGINT; rg, sp: Item;
  BEGIN i := 0; s := 0;
    WHILE i <32 DO
      IF i IN f THEN
        rg.mode := Reg; rg.reg := i + 32; sp.mode := Based; sp.reg := base; sp.offset := offset; sp.typ := OPT.lrltyp;
        Move(rg, sp, LReal); INC(offset, 8); INC(s, 8)
      END ;
      INC(i, FPRegDist)
    END ;
    i := 0;
    WHILE i <32 DO
      IF (i IN r) THEN
        rg.mode := Reg; rg.reg := i; sp.mode := Based; sp.reg := base; sp.offset := offset; sp.typ := OPT.linttyp;
        Move(rg, sp, LInt); INC(offset, 4); INC(s, 4)
      END ;
      INC(i)
    END ;
    size := s + s MOD 8
  END RestoreRegs;

  PROCEDURE Enter*(proc: OPT.Object; calleeUsed: RegSet);
    VAR par: OPT.Object;
  BEGIN (* IProc ? *)
    callArea := 0; dynArrCopied := FALSE;
    adjlx := 0; lacx := 0; thisProc := -MaxEntryCode;
    calleesUsedR := calleeUsed.r; calleesUsedF := calleeUsed.f;
    IF InterProcInf THEN
      mayBeUsedR := CallerSavedR + CalleeSavedR - calleeUsed.r;
      mayBeUsedF := CallerSavedF + CalleeSavedF - calleeUsed.f
    END ;
    locUsedR := {}; locUsedF := {}; tempLiveR := {}; tempLiveF := {};
    permLiveR := {}; permLiveF := {}; frozenR := {};
    curshiftx := NoShift;
    Align4;
    IF proc = NIL THEN (* module *)
      NoFP := TRUE; LeafProc := FALSE
    ELSE
      par := proc^.link;
      WHILE par # NIL DO
        IF (par^.mode = Var) & (par^.typ^.comp = DynArr) THEN dynArrCopied := TRUE END ;
        par := par^.link
      END ;
      LeafProc := proc^.leaf;
      NoFP := ~dynArrCopied & (proc^.conval^.intval - proc^.conval^.intval2 <= MaxLittleFrame);
      INC(proc^.adr, pc DIV 4);  (* do not destroy mthd no *)
      FixBranches(proc)
    END ;
    thisProc := pc; INC(pc, MaxEntryCode); curshiftx := shiftx
  END Enter;

  (* polpo: after the stack pointer went down by n bytes, more than a page: one word in every page of the frame is
    written, from the top down, then the one at the stack pointer, so that an overflow meets the pages below a coroutine
    stack that cannot be touched before any store reaches memory beyond them. T0 is free at the entry; what is stored
    does not matter *)
  PROCEDURE Probe(n: LONGINT);
    VAR loop, p: LONGINT;
  BEGIN
    p := RM(0, 8DH, 0, T0, SP, n, FALSE, FALSE);  (* lea eax, [rsp + n]: the stack pointer before *)
    loop := pc;
    Grp1(5, T0, 4096);  (* sub eax, 4096 *)
    RR(0, 39H, 0, T0, SP, FALSE);  (* cmp esp, eax *)
    B1(73H); B1(4);  (* jae done: at or below the stack pointer *)
    RR(0, 89H, 0, T0, T0, FALSE); pc := pc - 1;  (* mov [rax], eax: the ModRM byte 00 *)
    B1(00H); B1(0EBH); B1(loop - (pc + 1));  (* jmp loop *)
    p := RM(0, 89H, 0, T0, SP, 0, FALSE, FALSE)  (* mov [rsp], eax *)
  END Probe;

  (* the displacements to SP of localAccess, with the frame size added *)
  PROCEDURE FixLocals;
    VAR i: LONGINT;
  BEGIN
    i := 0;
    WHILE i < lacx DO Set4(localAccess[i], localOffset[i] + frameSize); INC(i) END
  END FixLocals;

  PROCEDURE Exit*(proc: OPT.Object; VAR calleeUsed: RegSet; VAR pcOffset: INTEGER);
    VAR i, j, savedPC, shift, p: LONGINT; fp, y: Item;
        spdisp, offset, varSize, calleeSize, dummy: LONGINT;
        saveR, saveF: SET; openProc: BOOLEAN;
  BEGIN
    calleeUsed.r := locUsedR + calleesUsedR; calleeUsed.f := locUsedF + calleesUsedF;
    IF proc = NIL THEN (* module *)
      openProc := TRUE; varSize := -8
    ELSE
      openProc := (proc^.mode = XProc) (* exported or assigned *) OR (alreadyCalled IN proc^.conval^.setval);
      varSize := proc^.conval^.intval2
    END ;
    IF ~InterProcInf OR openProc THEN
      saveR := calleeUsed.r*CalleeSavedR; saveF := calleeUsed.f*CalleeSavedF;
      calleeUsed.r := calleeUsed.r*CallerSavedR; calleeUsed.f := calleeUsed.f*CallerSavedF
    ELSE
      saveR := {}; saveF := {}
    END ;
    INC(callArea, (-callArea) MOD 8);
    IF dynArrCopied THEN
      IF code[resCallArea] = 81X THEN  (* sub esp, imm32 from OPC.Enter *)
        Set4(resCallArea + 2, callArea)
      ELSE OPM.err(920)
      END
    END ;
    (* entry code: *)
    savedPC := pc; pc := thisProc; curshiftx := NoShift;
    IF ~NoFP THEN INCL(saveR, FP) END ;
    calleeSize := 0; i := 0;
    WHILE i < 32 DO
      IF i IN saveF THEN INC(calleeSize, 8) END ;
      INC(i, FPRegDist)
    END ;
    i := 0;
    WHILE i < 32 DO
      IF i IN saveR THEN INC(calleeSize, 4) END ;
      INC(i)
    END ;
    INC(calleeSize, (-(calleeSize - varSize + callArea)) MOD 8);  (* the frame a multiple of 8: a procedure without
      variables needs no SUB, and the stubs of Linux0 return with their own RET *)
    frameSize := calleeSize - varSize + callArea;  (* the return address in it *)
    IF dynArrCopied THEN spdisp := calleeSize - varSize ELSE spdisp := frameSize END ;
    IF spdisp > 8 THEN Grp1(5, SP, spdisp - 8) END;  (* sub esp *)
    IF spdisp > 4096 THEN Probe(spdisp - 8) END ;  (* polpo *)
    IF dynArrCopied THEN offset := 0 ELSE offset := callArea END ;
    SaveRegs(saveR, saveF, offset, dummy);
    IF ~NoFP THEN p := RM(0, 8DH, 0, FP, SP, spdisp, FALSE, FALSE)  (* lea ebp, [rsp + spdisp] *)
    ELSE FixLocals
    END ;
    IF pc > thisProc + MaxEntryCode THEN OPM.err(211) END;
    shift := thisProc + MaxEntryCode - pc; pcOffset := SHORT(shift);
    i := 0;
    WHILE i < adjlx DO j := adjustLink[i]; INC(i); Set4(j, Get4(j) + shift) END ;
    shiftTab[shiftx] := SHORT(shift); INC(shiftx);
    i := thisProc + MaxEntryCode;
    WHILE i < savedPC DO code[i - shift] := code[i]; INC(i) END ;
    pc := savedPC - shift;
    (* exit code: *)
    IF NoFP THEN RestoreRegs(saveR, saveF, callArea, SP, dummy)
    ELSE
      fp.mode := Reg; fp.reg := FP; y.mode := Reg; y.reg := T0; Move(y, fp, LInt);
      RestoreRegs(saveR, saveF, varSize - calleeSize, T0, dummy)
    END ;
    IF NoFP THEN
      IF frameSize > 8 THEN Grp1(0, SP, frameSize - 8) END  (* add esp *)
    ELSE p := RM(0, 8DH, 0, SP, T0, -8, FALSE, FALSE)  (* lea esp, [rax - 8]: the return address *)
    END;
    B1(0C3H);  (* ret *)
    saved.r := saveR; saved.f := saveF;
  END Exit;

  PROCEDURE SaveRegisters*(calleeUsed: RegSet; argSize: LONGINT; VAR saved, live: RegSet);  (* argSize aligned to 8 *)
    VAR saveSize, patch: LONGINT;
  BEGIN
    saved.r := (tempLiveR + permLiveR)*calleeUsed.r; live.r := tempLiveR; live.frozen := frozenR;
    saved.f := (tempLiveF + permLiveF)*calleeUsed.f; live.f := tempLiveF;
    saveSize := 0; patch := 0;
    IF (saved.r # {}) OR (saved.f # {}) THEN (* something to save *)
      IF RegsSaved THEN  (* extend stack *)
        RR(0, 81H, 0, 5, SP, FALSE); patch := pc; B4(0)  (* sub esp, imm32, to be patched *)
      ELSE RegsSaved := TRUE
      END ;
      SaveRegs(saved.r, saved.f, argSize, saveSize);
      tempLiveR := tempLiveR - saved.r; tempLiveF := tempLiveF - saved.f;
      frozenR := frozenR - saved.r  (* polpo: a call in between may take one and thaw it: frozenR lost it for good *)
    END ;
    INC(saveSize, argSize);
    IF saveSize > callArea THEN callArea := saveSize END ;
    IF patch # 0 THEN
      INC(saveSize, (-saveSize) MOD 16);
      Set4(patch, saveSize);
      OPM.err(-715);
      INC(stackExt, saveSize)
    END
  END SaveRegisters;

  PROCEDURE RestoreRegisters*(VAR x: Item; argSize: LONGINT; saved, live: RegSet);
    VAR y: Item; rt, rx, saveSize: LONGINT; f: SHORTINT;
  BEGIN
    tempLiveR := live.r; tempLiveF := live.f; frozenR := live.frozen;
    IF x.typ # OPT.notyp THEN
      x.mode := Reg; f := x.typ^.form; rt := -1;
      IF f IN {Real, LReal} THEN rx := RRF; INCL(tempLiveF, RRF-32);
        IF RRF-32 IN saved.f THEN GetF(TempReg, rt) END
      ELSE rx := RRI; INCL(tempLiveR, RRI);
        IF RRI IN saved.r THEN GetR(TempReg, rt) END
      END ;
      IF rt # -1 THEN y.mode := Reg; y.reg := rx; x.reg := rt; Move(x, y, f)
      ELSE x.reg := rx
      END ;
    END ;
    IF (saved.r # {}) OR (saved.f # {}) THEN (* something to restore *)
      RestoreRegs(saved.r, saved.f, argSize, SP, saveSize);
      IF stackExt = 0 THEN
        RegsSaved := FALSE
      ELSE
        INC(saveSize, argSize); INC(saveSize, (-saveSize) MOD 16);
        Grp1(0, SP, saveSize);
        DEC(stackExt, saveSize)
      END
    END
  END RestoreRegisters;

  PROCEDURE OutRefPoint*;
  BEGIN
    OPM.RefW(0F8X); OPM.RefWNum((pc + 3) DIV 4);
    OPM.RefWNum(S.VAL(LONGINT, saved.r));
    OPM.RefWNum(S.VAL(LONGINT, saved.f));
    OPM.RefWNum(frameSize); OPM.RefWNum(callArea)
  END OutRefPoint;

  PROCEDURE OutRefName*(VAR name: ARRAY OF CHAR);
    VAR ch: CHAR; i: INTEGER;
  BEGIN i := 0;
    REPEAT ch := name[i]; OPM.RefW(ch); INC(i) UNTIL ch = 0X
  END OutRefName;

  PROCEDURE OutRefs*(obj: OPT.Object);
    VAR f: SHORTINT;
  BEGIN
    IF obj # NIL THEN
      OutRefs(obj^.left);
      IF (obj^.mode = Var) OR (obj^.mode = VarPar) THEN
        f := obj^.typ^.form;
        IF (f IN {Byte .. Set, Pointer, ProcTyp})
          OR (obj^.typ^.comp = Array) & (obj^.typ^.BaseTyp^.form = Char) THEN
          IF obj^.mode = Var THEN OPM.RefW(1X) ELSE OPM.RefW(3X) END ;
          IF obj^.typ^.comp = Array THEN OPM.RefW(0FX)
          ELSE OPM.RefW(CHR(f))
          END ;
          OPM.RefWNum(obj^.linkadr);
          OutRefName(obj^.name)
        END
      END ;
      OutRefs(obj^.right)
    END
  END OutRefs;

  PROCEDURE FindPtrs*(typ: OPT.Struct; adr: LONGINT; VAR tab: ARRAY OF LONGINT; VAR last: INTEGER);
    VAR fld: OPT.Object; btyp: OPT.Struct; i, n: LONGINT; last1: INTEGER;

    PROCEDURE Add(adr: LONGINT);
    BEGIN IF last < LEN(tab) THEN tab[last] := adr; INC(last) END
    END Add;

  BEGIN
    IF typ^.form = Pointer THEN Add(adr)
    ELSIF typ^.comp = Record THEN
      btyp := typ^.BaseTyp;
      IF btyp # NIL THEN FindPtrs(btyp, adr, tab, last) END ;
      fld := typ^.link;
      WHILE (fld # NIL) & (fld^.mode = Fld) DO
        IF fld^.name = OPM.HdPtrName THEN Add(fld^.adr + adr)
        ELSE FindPtrs(fld^.typ, fld^.adr + adr, tab, last)
        END ;
        fld := fld^.link
      END
    ELSIF typ^.comp = Array THEN
      btyp := typ^.BaseTyp; n := typ^.n;
      WHILE btyp^.comp = Array DO n := btyp^.n * n; btyp := btyp^.BaseTyp END ;
      IF (btyp^.form = Pointer) OR (btyp^.comp = Record) THEN
        last1 := last; FindPtrs(btyp, adr, tab, last);
        IF last # last1 THEN i := 1;
          WHILE (i < n) & (last < LEN(tab)) DO
            INC(adr, btyp^.size); FindPtrs(btyp, adr, tab, last); INC(i)
          END
        END
      END
    END
  END FindPtrs;

  PROCEDURE WLink(obj: OPT.Object);
    VAR link: LONGINT;
  BEGIN
    link := obj.linkadr;
    IF (link # 0) & (obj.x < shiftx) THEN DEC(link, LONG(shiftTab[obj.x])); obj.linkadr := link; obj.x := NoShift END ;
    OPM.ObjWNum(link)
  END WLink;

  PROCEDURE WName(VAR name: OPS.Name);
    VAR ch: CHAR; i: INTEGER;
  BEGIN i := 0;
    REPEAT ch := name[i]; OPM.ObjW(ch); INC(i) UNTIL ch = 0X
  END WName;

  PROCEDURE WTDesc(typ: OPT.Struct);
    VAR btyp: OPT.Struct; nofinhmth, nofnewmeth, nofptr, i: INTEGER;
      ptrTab: ARRAY OPM.MaxPtr + 1 OF LONGINT;
      NewMthTab: ARRAY 256 OF OPT.Object;

    PROCEDURE FindNewMths(obj: OPT.Object);
    BEGIN
      IF obj # NIL THEN
        FindNewMths(obj^.left);
        IF obj^.mode = TProc THEN NewMthTab[nofnewmeth] := obj; INC(nofnewmeth) END ;
        FindNewMths(obj^.right)
      END
    END FindNewMths;

  BEGIN
    IF typ^.ref >= 0 THEN
      btyp := typ^.BaseTyp;
      typ^.ref := -nofdesc-1; INC(nofdesc);
      OPM.ObjW(8X); WName(typ^.strobj^.name);
      IF typ^.strobj^.name = "" THEN OPT.FPrintStr(typ); OPM.ObjWNum(typ^.pvfp) END ;
      WLink(typ^.strobj); OPM.ObjWNum(typ^.size);
      IF btyp = NIL THEN nofinhmth := 0; OPM.ObjWNum(-1)
      ELSE nofinhmth := SHORT(btyp^.n);
        OPM.ObjWNum(btyp^.mno); WName(btyp^.strobj^.name);
        IF btyp^.strobj^.name = "" THEN OPT.FPrintStr(btyp); OPM.ObjWNum(btyp^.pvfp) END
        (* extension table of base td copied by loader *)
      END ;
      OPM.ObjWNum(typ^.n); (* total nof method *)
      OPM.ObjWNum(nofinhmth); (* nof of inherited method *)
      nofnewmeth := 0; FindNewMths(typ^.link);
      OPM.ObjWNum(nofnewmeth);
      nofptr := 0; FindPtrs(typ, 0, ptrTab, nofptr);
      IF nofptr > OPM.MaxPtr THEN OPM.err(221) END ;
      OPM.ObjWNum(nofptr);
      WHILE nofnewmeth > 0 DO DEC(nofnewmeth);
        OPM.ObjWNum(NewMthTab[nofnewmeth]^.adr DIV 10000H);  (*mthno*)
        OPM.ObjWNum(NewMthTab[nofnewmeth]^.adr MOD 10000H)  (*pc*)
      END ;
      i := 0;
      WHILE i < nofptr DO OPM.ObjWNum(ptrTab[i]); INC(i) END ;
    END
  END WTDesc;

  PROCEDURE OutCode*;
    VAR i, nofexp, nofcom, nofptr: INTEGER; n: LONGINT;
      obj: OPT.Object;
      ptrTab: ARRAY OPM.MaxGPtr + 1 OF LONGINT;
      ComTab: ARRAY MaxComs OF OPT.Object;

    PROCEDURE WriteName(VAR name: OPS.Name);
      VAR i: INTEGER; ch: CHAR;
    BEGIN i := 0;
      REPEAT ch := name[i]; OPM.ObjW(ch); INC(i)
      UNTIL ch = 0X
    END WriteName;

    PROCEDURE Export(obj: OPT.Object);

      PROCEDURE WStruct(obj: OPT.Object);
        VAR strobj: OPT.Object; typ: OPT.Struct;
      BEGIN
        typ := obj^.typ; strobj := typ^.strobj;
        IF (strobj = obj) & (typ^.form = Comp) THEN  (* not an alias *)  ASSERT(obj^.typ^.mno = 0);
          IF (strobj^.name # "") & (typ^.ref # OPM.MaxStruct) THEN  (* named and exported type *)
            INC(nofexp, 2);  (* 2 entries in module desc, pbfp and pvfp *)
            OPM.ObjW(6X); WName(strobj^.name); OPT.FPrintStr(typ);
            OPM.ObjWNum(typ^.pbfp); OPM.ObjWNum(typ^.pvfp)
          END ;
          IF typ^.comp = Record THEN WTDesc(obj^.typ) END
        END
      END WStruct;

    BEGIN
      IF obj # NIL THEN
        Export(obj^.left);
        IF obj^.history # removed THEN
          IF obj^.vis # internal THEN OPT.FPrintObj(obj);
            IF obj^.mode = Con THEN INC(nofexp);
              OPM.ObjW(1X); WName(obj^.name); OPM.ObjWNum(obj^.fprint)
            ELSIF obj^.mode = Typ THEN INC(nofexp);
              OPM.ObjW(2X); WName(obj^.name); OPM.ObjWNum(obj^.fprint); WStruct(obj)
            ELSIF obj^.mode = Var THEN INC(nofexp);
              OPM.ObjW(3X); WName(obj^.name); OPM.ObjWNum(obj^.fprint); OPM.ObjWNum(obj^.adr);
              FindPtrs(obj^.typ, obj^.adr, ptrTab, nofptr)
            ELSIF obj^.mode IN {XProc, IProc} THEN INC(nofexp);
              OPM.ObjW(4X); WName(obj^.name); OPM.ObjWNum(obj^.fprint); OPM.ObjWNum(obj^.adr);
              IF obj^.linkadr # 0 (*assigned*) THEN OPM.ObjW(9X); OPM.ObjWNum(obj^.adr); WLink(obj) END ;
              IF (obj^.link = NIL) & (obj^.typ = OPT.notyp) THEN  (*command*)
                IF nofcom < MaxComs THEN ComTab[nofcom] := obj; INC(nofcom)
                ELSE OPM.err(232); nofcom := 0
                END
              END
            ELSIF obj^.mode = CProc THEN INC(nofexp);
              OPM.ObjW(5X); WName(obj^.name); OPM.ObjWNum(obj^.fprint)
            END
          ELSIF obj^.mode = Typ THEN WStruct(obj)
          ELSIF obj^.mode = Var THEN FindPtrs(obj^.typ, obj^.adr, ptrTab, nofptr)
          ELSIF (obj^.mode IN {XProc, IProc}) & (obj^.linkadr # 0) THEN  (* assigned *)
            OPM.ObjW(9X); OPM.ObjWNum(obj^.adr); WLink(obj)
          END
        END ;
        Export(obj^.right)
      END
    END Export;

    PROCEDURE Use(obj: OPT.Object);
      VAR typ: OPT.Struct; strobj: OPT.Object;
    BEGIN
      IF obj # NIL THEN
        Use(obj^.left);
        IF obj^.used THEN OPT.FPrintObj(obj);
          IF obj^.mode = Con THEN
            OPM.ObjW(1X); WName(obj^.name); OPM.ObjWNum(obj^.fprint)
          ELSIF obj^.mode = Typ THEN
            OPM.ObjW(2X); WName(obj^.name); OPM.ObjWNum(obj^.fprint)
          ELSIF obj^.mode = Var THEN
            OPM.ObjW(3X); WName(obj^.name); OPM.ObjWNum(obj^.fprint); WLink(obj)
          ELSIF obj^.mode IN {XProc, IProc} THEN
            OPM.ObjW(4X); WName(obj^.name); OPM.ObjWNum(obj^.fprint); WLink(obj)
          ELSIF obj^.mode = CProc THEN
            OPM.ObjW(5X); WName(obj^.name); OPM.ObjWNum(obj^.fprint)
          END
        END ;
        IF obj^.mode = Typ THEN typ := obj^.typ; strobj := typ^.strobj;
          IF (typ^.form = Comp) & (strobj = obj) THEN OPT.FPrintStr(typ);
            IF strobj^.name # "" THEN  (* not only Record, e.g. non-exported dereferenced external array *)
              IF typ^.pvused THEN OPM.ObjW(7X); WName(strobj^.name); OPM.ObjWNum(typ^.pvfp);
                IF obj^.history = inconsistent THEN OPT.FPrintErr(obj, 249) END
              ELSIF typ^.pbused THEN OPM.ObjW(6X); WName(strobj^.name); OPM.ObjWNum(typ^.pbfp)
              END
            (* ELSE fp already checked *)
            END ;
            IF (typ^.comp = Record) & (strobj^.linkadr # 0) THEN
              OPM.ObjW(8X); WName(strobj^.name);
              IF strobj^.name = "" THEN OPM.ObjWNum(typ^.pvfp) END ;
              WLink(strobj)
            END
          END
        END ;
        Use(obj^.right)
      END
    END Use;

  BEGIN
    WHILE pc MOD 8 # 0 DO B1(0CCH) END;
    WHILE (conx MOD 8) # 0 DO DEC(conx); constant[conx] := 0X END;
  (*HeaderBlk*)
    nofexp := 0; nofdesc := 0; nofcom := 0; nofptr := 0;
    OPM.ObjWNum(OPT.nofGmod-1); WLink(KNewRec); WLink(KNewSys); WLink(KNewArr);
    WLink(GlobData); OPM.ObjWNum(-sb);
    OPM.ObjWNum( LEN(constant)-conx);
    OPM.ObjWNum(pc DIV 4); WriteName(OPT.SelfName);
  (*ImpBlk*)
    OPM.ObjW(81X); i := 1;
    WHILE i < OPT.nofGmod DO WriteName(OPT.GlbMod[i].name); INC(i) END ;
  (*ExpBlk*)
    OPM.ObjW(82X);
    Export(OPT.topScope^.right);  (* export objects and collect commands and pointers*)
    IF nofptr > OPM.MaxGPtr THEN OPM.err(222) END ;
    OPM.ObjW(0X);
  (*CmdBlk*)
    OPM.ObjW(83X); i := 0;
    WHILE i < nofcom DO
      obj := ComTab[i]; WriteName(obj^.name); OPM.ObjWNum(obj^.adr); INC(i)
    END ;
  (*PtrBlk*)
    OPM.ObjW(84X); i := 0;
    WHILE i < nofptr DO OPM.ObjWNum(ptrTab[i]); INC(i) END ;
  (*ConstBlk*)
    OPM.ObjW(87X);
    i:=0;
    WHILE i<LEN(constant)-conx DO
      constant[ i]:= constant[ conx+i];
      INC(i);
    END;
    OPM.ObjWBytes(constant, LEN(constant)-conx);
  (*CodeBlk*)
    OPM.ObjW(88X); n := 0;
    WHILE n < pc DO OPM.ObjWLInt(Get4(n)); INC(n, 4) END ;
  (*UseBlk*)
    OPM.ObjW(89X); i := 1;
    WHILE i < OPT.nofGmod DO Use(OPT.GlbMod[i].right); OPM.ObjW(0X); INC(i) END;
  (*RefBlk written in OPM.RegisterRefObj*)
    IF OPM.noerr THEN OPM.RegisterRefObj(nofexp, nofdesc, nofcom, nofptr) END;
    OPM.pc:=SHORT(pc DIV 4); OPM.sb:=sb;
  END OutCode;

  PROCEDURE Init*(opt: SET);
    CONST intprinf = 6;
    VAR w: LONGINT; c: CHAR;
  BEGIN
    InterProcInf := intprinf IN opt;
    w := 1; S.GET(S.ADR(w), c); hostBig := c = 0X;
    pc := 0; level := 0; sb := 0; conx := 0; shiftx := 0; curshiftx := NoShift;
    conx:=LEN(constant);
    CodeOvF := FALSE; RegsSaved := FALSE; stackExt := 0;
    KNewRec.linkadr := 0; KNewSys.linkadr := 0; KNewArr.linkadr := 0; GlobData.linkadr := 0
  END Init;

  PROCEDURE Close*;
  END Close;

BEGIN
  NEW(KNewRec); NEW(KNewSys); NEW(KNewArr); NEW(GlobData);
  defaultCalleeUsed.r := CallerSavedR;
  defaultCalleeUsed.f := CallerSavedF;
  loadOp[Byte] := LBZ;
  loadOp[Bool] := LBZ;
  loadOp[Char] := LBZ;
  loadOp[SInt] := LBSX;
  loadOp[Int] := LHA;
  loadOp[LInt] := LWZ;
  loadOp[Real] := LFS;
  loadOp[LReal] := LFD;
  loadOp[Set] := LWZ;
  loadOp[String] := LWZ;
  loadOp[NilTyp] := LWZ;
  loadOp[NoTyp] := LWZ;
  loadOp[ProcTyp] := LWZ;
  loadOp[Pointer] := LWZ;
  loadOp[Comp] := LWZ;
  storeOp[Byte] := STB;
  storeOp[Bool] := STB;
  storeOp[Char] := STB;
  storeOp[SInt] := STB;
  storeOp[Int] := STH;
  storeOp[LInt] := STW;
  storeOp[Real] := STFS;
  storeOp[LReal] := STFD;
  storeOp[Set] := STW;
  storeOp[String] := STW;
  storeOp[NilTyp] := STW;
  storeOp[NoTyp] := STW;
  storeOp[ProcTyp] := STW;
  storeOp[Pointer] := STW;
  storeOp[Comp] := STW;

END YOPL.
