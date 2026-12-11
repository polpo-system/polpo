MODULE QOPL;  (* RC 14.3.90 / 8.9.93 *)  (* object model 9.2.94 *)
(* low level code generator for AArch64 with 32-bit values and addresses *)
(*
  polpo: made from the PowerPC back end POPL, itself made from the RISC-V back end VOPL
  (Peter Matthias 2015-2017).

  Values have 32 bits: the W forms of the instructions write the low half of a register and clear
  the high half, so that a register holding an address below 4 GB is that address as a 64-bit one.
  The memory of polpo lies below 2 GB.

  Registers: x31 is the stack pointer SP as a base and in ADD and SUB with an immediate, the zero
  register ZR elsewhere; x29 frame pointer, x30 return address (saved by procedures that call
  others), x0..x3 arguments (x0 also the result), d0..d2 floating point arguments (d0 the result; a
  REAL is the S half); x14 (TI: immediates and offsets), x15 (T2, also of the loader), x16, x17
  (T0, T1) and d31 temporaries of the code patterns; x18 is not used.

  Conditions are compared when they are used (CMP, CMN, FCMP), then B.cond or CSET. In a Cond item
  register 31 stands for the constant zero.

  Links: a chain of instructions that wait for an address keeps in each the distance to the
  previous one, minus 1 (-1 ends the chain): in the 19-bit field of B.cond, the 26-bit one of B
  and BL, and the 16-bit immediate of MOVZ. A global variable, a constant or the address of a
  procedure is reached by three words: MOVZ w15 with the link, the offset, and the instruction
  that uses x15; the loader (Linux0.Fixup) makes the first two MOVZ w15, lo(adr); MOVK w15,
  hi(adr), LSL 16. A call into another module is BL with the link, then three words; the loader
  makes them MOVZ w15, lo(adr); MOVK w15, hi(adr), LSL 16; BLR x15; NOP.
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
    T0*= 16; T1*= 17; T2*=15; TI=14;  (* temporary registers; T0 is never a base *)
    FT0* = 63;  (* d31, temporary *)
    ARI*=0; RRI*=0; ARF*=32; RRF*=32; (* argument reg, Return reg *)
    SP* = 31; ZR* = 31; FP* = 29; RA* = 30; VirtualFP* = OPM.MaxRegNr + 1;
    ReservedIRegs={ARI..ARI+3, TI, T2, T0, T1, 18, FP, RA, SP};

    CallerSavedR = {0..13};
    CalleeSavedR = {19..28};
    CallerSavedF = {0..7, 16..30};
    CalleeSavedF = {8..15};

    Dbl* = 400000H;  (* the type bit of the floating point instructions: double precision *)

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
    pc*, resCallArea*: INTEGER;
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

    IMM16 = 10000H;

    (* register usage *)
    TempReg* = 0; VarReg* = 1; FrozenReg* = 2; (* register classes *)

    (* conditions of Cond items and PutBC: EQ, NE, LT, GE, GT, LE, + 8 unsigned; ODD = negated *)
    BEQ*=0; BNE*=1; BLT*=2; BGE*=3; BGT*=4; BLE*=5; BLTU*=10; BGEU*=11; BGTU*=12; BLEU*=13;

    (* the operations of PutR (d := a op b) and PutI (d := a op imm), named as on the PowerPC *)
    ADD*=1; SUB*=2; AND*=3; ANDC*=4; ORR*=5; XOR*=6; NOR*=7; SLW*=8; SRW*=9; SRAW*=10;
    MULLW*=11; DIVW*=12; DIVWU*=13; ROTRW*=14;
    ADDI*=21; SLLI*=22; SRLI*=23; SRAI*=24; ANDI*=25; ORI*=26; XORI*=27; MULLI*=28; ROTRI*=29;

    (* loads and stores of PutD (rt, d(ra)): the AArch64 instructions with an unsigned scaled offset *)
    LBZ*=39400000H; LBSX*=39C00000H; LHZ*=79400000H; LHA*=79C00000H; LWZ*=0B9400000H;
    STB*=39000000H; STH*=79000000H; STW*=0B9000000H;
    LFS*=0BD400000H; LFD*=0FD400000H; STFS*=0BD000000H; STFD*=0FD000000H;

    (* AArch64 instructions, the 32-bit forms *)
    ADDWI=11000000H; SUBWI=51000000H; ADDXI=91000000H; SUBXI=0D1000000H;
    CMPWI=7100001FH; CMNWI=3100001FH;
    MOVZW=52800000H; MOVNW=12800000H; MOVKW=72800000H;
    SBFMW=13000000H; UBFMW=53000000H;
    ANDWI=12000000H; ORRWI=32000000H; EORWI=52000000H;
    ADDW=0B000000H; SUBW=4B000000H; CMPW=6B00001FH;
    ANDW=0A000000H; BICW=0A200000H; ORRW=2A000000H; ORNW=2A200000H; EORW=4A000000H;
    SDIVW=1AC00C00H; UDIVW=1AC00800H; LSLVW=1AC02000H; LSRVW=1AC02400H; ASRVW=1AC02800H; RORVW=1AC02C00H;
    MADDW=1B000000H; MSUBW=1B008000H; CSINCW=1A800400H;
    ADDXUXTW=8B204000H; SUBXUXTW=0CB204000H;  (* Xd|SP := Xn|SP +- Wm, zero extended *)
    B*=14000000H; BL*=94000000H; BCOND=54000000H; BR=0D61F0000H; BLR*=0D63F0000H; RET=0D65F03C0H;
    ADR*=10000000H;
    NOP* = 0D503201FH;
    (* floating point, single precision; + Dbl double *)
    FADD*=1E202800H; FSUB*=1E203800H; FMUL*=1E200800H; FDIV*=1E201800H;
    FNEG*=1E214000H; FABS*=1E20C000H; FMOV*=1E204000H; FCMP=1E202000H;
    FCVTDS*=1E22C000H; FCVTSD*=1E624000H;  (* single to double, double to single *)
    SCVTF=1E220000H; FCVTMS=1E300000H; FMOVWS=1E260000H; FMOVSW=1E270000H;

    (* restrictions *)
    CodeLength =  32000; (* words *)
    CodeLim = CodeLength - 500;
    MaxEntryCode = 64;
    ConstLength = 16384;  (* strings, reals, type descriptors; conx is an INTEGER *)
    MaxComs = 128;
    MaxExts = 15;
    MaxLittleFrame = 512;

    NoShift = MAX(INTEGER);

  VAR
    locUsedR, calleesUsedR, mayBeUsedR, tempLiveR, permLiveR, frozenR: SET;  (* r IN frozenR => r IN tempLiveR *)
    locUsedF, calleesUsedF, mayBeUsedF, tempLiveF, permLiveF: SET;
    saved: RegSet;
    thisProc: INTEGER;
    NoFP, RegsSaved: BOOLEAN;
    frameSize, callArea, stackExt: LONGINT;
    loadOp, storeOp: ARRAY 16 OF LONGINT;
    conx, adjlx, lacx, shiftx, curshiftx: INTEGER;
    CodeOvF: BOOLEAN;
    code:  ARRAY CodeLength OF LONGINT;
    constant: ARRAY ConstLength OF CHAR;
    adjustLink: ARRAY 1024 OF INTEGER;
    localAccess: ARRAY 4096 OF INTEGER;  (* instructions with an offset to SP the frame size is added to *)
    localOffset: ARRAY 4096 OF LONGINT;  (* their offsets to the virtual frame pointer *)
    shiftTab: ARRAY 512 OF INTEGER;  (* one for each procedure *)
    nofdesc: INTEGER;
    hostBig: BOOLEAN;  (* the compiler runs on a big-endian machine *)

  PROCEDURE Put*(instr: LONGINT);
  BEGIN code[pc] := instr; INC(pc)
  END Put;

  (* the bits from lo to lo + n - 1 of c *)
  PROCEDURE Bits(c, lo, n: LONGINT): LONGINT;
  BEGIN RETURN S.LSH(c, -lo) MOD ASH(1, n)
  END Bits;

  (* c with the n bits from lo replaced by v *)
  PROCEDURE SetBits(c, lo, n, v: LONGINT): LONGINT;
  BEGIN RETURN c - ASH(Bits(c, lo, n), lo) + ASH(v MOD ASH(1, n), lo)
  END SetBits;

  PROCEDURE Signed(v, n: LONGINT): LONGINT;  (* the n-bit field v, sign extended *)
  BEGIN
    IF v >= ASH(1, n - 1) THEN DEC(v, ASH(1, n)) END;
    RETURN v
  END Signed;

  PROCEDURE IsB(c: LONGINT): BOOLEAN;  (* B or BL *)
  BEGIN RETURN Bits(c, 26, 5) = 5
  END IsB;

  PROCEDURE IsBL(c: LONGINT): BOOLEAN;
  BEGIN RETURN Bits(c, 26, 6) = 37
  END IsBL;

  PROCEDURE IsBCond(c: LONGINT): BOOLEAN;
  BEGIN RETURN Bits(c, 24, 8) = 54H
  END IsBCond;

  PROCEDURE IsMovz(c: LONGINT): BOOLEAN;  (* MOVZ w *)
  BEGIN RETURN Bits(c, 23, 9) = 0A5H
  END IsMovz;

  PROCEDURE GetLI(c: LONGINT): LONGINT;  (* the displacement of B and BL in words *)
  BEGIN RETURN Signed(Bits(c, 0, 26), 26)
  END GetLI;

  PROCEDURE SetLI(c, d: LONGINT): LONGINT;
  BEGIN RETURN SetBits(c, 0, 26, d)
  END SetLI;

  PROCEDURE GetBD(c: LONGINT): LONGINT;  (* the displacement of B.cond in words *)
  BEGIN RETURN Signed(Bits(c, 5, 19), 19)
  END GetBD;

  PROCEDURE SetBD(c, d: LONGINT): LONGINT;
  BEGIN
    IF (d < -40000H) OR (d >= 40000H) THEN OPM.err(917) END;  (* conditional branch too far *)
    RETURN SetBits(c, 5, 19, d)
  END SetBD;

  PROCEDURE GetD(c: LONGINT): LONGINT;  (* the link in the 16-bit immediate of MOVZ *)
  BEGIN RETURN Signed(Bits(c, 5, 16), 16)
  END GetD;

  PROCEDURE SetD(c, d: LONGINT): LONGINT;
  BEGIN
    IF (d < -8000H) OR (d >= 8000H) THEN OPM.err(909) END;
    RETURN SetBits(c, 5, 16, d)
  END SetD;

  (* rd := val *)
  PROCEDURE LoadConst(rd, val: LONGINT);
    VAR lo, hi: LONGINT;
  BEGIN
    lo := val MOD IMM16; hi := S.LSH(val, -16) MOD IMM16;
    IF hi = 0 THEN Put(MOVZW + ASH(lo, 5) + rd)
    ELSIF hi = 0FFFFH THEN Put(MOVNW + ASH(0FFFFH - lo, 5) + rd)
    ELSIF lo = 0 THEN Put(MOVZW + ASH(1, 21) + ASH(hi, 5) + rd)
    ELSE Put(MOVZW + ASH(lo, 5) + rd); Put(MOVKW + ASH(1, 21) + ASH(hi, 5) + rd)
    END
  END LoadConst;

  (* the immr:imms field of the 32-bit logical immediate v, if there is one: v is an element of e bits repeated,
    the element a run of k ones rotated right by r *)
  PROCEDURE LogImm(v: LONGINT; VAR enc: LONGINT): BOOLEAN;
    VAR e, k, r, i, run, pat, w: LONGINT; mask, s: SET;
  BEGIN
    IF (v = 0) OR (v = -1) THEN RETURN FALSE END;
    e := 2;
    WHILE e <= 32 DO
      IF e = 32 THEN mask := {0..31} ELSE mask := S.VAL(SET, ASH(1, e) - 1) END;
      k := 1;
      WHILE k < e DO
        run := ASH(1, k) - 1; r := 0;
        WHILE r < e DO
          IF r = 0 THEN pat := run
          ELSE pat := S.VAL(LONGINT, (S.VAL(SET, S.LSH(run, -r)) + S.VAL(SET, S.LSH(run, e - r))) * mask)
          END;
          w := pat; i := e;
          WHILE i < 32 DO w := S.VAL(LONGINT, S.VAL(SET, w) + S.VAL(SET, S.LSH(pat, i))); INC(i, e) END;
          IF w = v THEN
            s := S.VAL(SET, 3FH) - S.VAL(SET, 2*e - 1);  (* the size of the element in the high bits of imms *)
            enc := ASH(r, 6) + S.VAL(LONGINT, s) + k - 1;
            RETURN TRUE
          END;
          INC(r)
        END;
        INC(k)
      END;
      e := 2*e
    END;
    RETURN FALSE
  END LogImm;

  (* Xd|SP := Xn|SP + imm; also SP or the base register of an address *)
  PROCEDURE AddX(d, n, imm: LONGINT);
  BEGIN
    IF (imm >= 0) & (imm < 1000H) THEN Put(ADDXI + ASH(imm, 10) + ASH(n, 5) + d)
    ELSIF (imm < 0) & (imm > -1000H) THEN Put(SUBXI + ASH(-imm, 10) + ASH(n, 5) + d)
    ELSIF imm >= 0 THEN LoadConst(TI, imm); Put(ADDXUXTW + ASH(TI, 16) + ASH(n, 5) + d)
    ELSE LoadConst(TI, -imm); Put(SUBXUXTW + ASH(TI, 16) + ASH(n, 5) + d)
    END
  END AddX;

  PROCEDURE PutR*(op, d, a, b: LONGINT);  (* d := a op b; SUB: a - b *)
  BEGIN
    IF ((a = SP) OR (b = SP) OR (d = SP)) & ((op = ADD) OR (op = SUB)) THEN  (* the stack pointer: extended register forms *)
      IF b = SP THEN ASSERT(op = ADD); b := a; a := SP END;
      IF op = ADD THEN Put(ADDXUXTW + ASH(b, 16) + ASH(a, 5) + d) ELSE Put(SUBXUXTW + ASH(b, 16) + ASH(a, 5) + d) END
    ELSE
      CASE op OF
        ADD: Put(ADDW + ASH(b, 16) + ASH(a, 5) + d)
      | SUB: Put(SUBW + ASH(b, 16) + ASH(a, 5) + d)
      | AND: Put(ANDW + ASH(b, 16) + ASH(a, 5) + d)
      | ANDC: Put(BICW + ASH(b, 16) + ASH(a, 5) + d)
      | ORR: Put(ORRW + ASH(b, 16) + ASH(a, 5) + d)
      | XOR: Put(EORW + ASH(b, 16) + ASH(a, 5) + d)
      | NOR: Put(ORRW + ASH(b, 16) + ASH(a, 5) + d); Put(ORNW + ASH(d, 16) + ASH(ZR, 5) + d)
      | SLW: Put(LSLVW + ASH(b, 16) + ASH(a, 5) + d)
      | SRW: Put(LSRVW + ASH(b, 16) + ASH(a, 5) + d)
      | SRAW: Put(ASRVW + ASH(b, 16) + ASH(a, 5) + d)
      | ROTRW: Put(RORVW + ASH(b, 16) + ASH(a, 5) + d)
      | MULLW: Put(MADDW + ASH(b, 16) + ASH(ZR, 10) + ASH(a, 5) + d)
      | DIVW: Put(SDIVW + ASH(b, 16) + ASH(a, 5) + d)
      | DIVWU: Put(UDIVW + ASH(b, 16) + ASH(a, 5) + d)
      END
    END
  END PutR;

  PROCEDURE PutI*(op, d, a, imm: LONGINT);  (* d := a op imm; a may be VirtualFP for ADDI *)
    VAR enc: LONGINT;
  BEGIN
    CASE op OF
      ADDI:
        IF a = VirtualFP THEN  (* the frame size is added in Exit *)
          localAccess[lacx] := pc; localOffset[lacx] := imm; INC(lacx); Put(ADDXI + ASH(SP, 5) + d)
        ELSIF (d = SP) OR (a = SP) THEN AddX(d, a, imm)
        ELSIF (imm >= 0) & (imm < 1000H) THEN Put(ADDWI + ASH(imm, 10) + ASH(a, 5) + d)
        ELSIF (imm < 0) & (imm > -1000H) THEN Put(SUBWI + ASH(-imm, 10) + ASH(a, 5) + d)
        ELSE LoadConst(TI, imm); Put(ADDW + ASH(TI, 16) + ASH(a, 5) + d)
        END
    | SLLI: imm := imm MOD 32; Put(UBFMW + ASH((32 - imm) MOD 32, 16) + ASH(31 - imm, 10) + ASH(a, 5) + d)
    | SRLI: Put(UBFMW + ASH(imm MOD 32, 16) + ASH(31, 10) + ASH(a, 5) + d)
    | SRAI: Put(SBFMW + ASH(imm MOD 32, 16) + ASH(31, 10) + ASH(a, 5) + d)
    | ROTRI: imm := imm MOD 32;  (* EXTR d, a, a, #imm *)
        Put(13800000H + ASH(a, 16) + ASH(imm, 10) + ASH(a, 5) + d)
    | ANDI, ORI, XORI:
        IF LogImm(imm, enc) THEN
          IF op = ANDI THEN Put(ANDWI + ASH(enc, 10) + ASH(a, 5) + d)
          ELSIF op = ORI THEN Put(ORRWI + ASH(enc, 10) + ASH(a, 5) + d)
          ELSE Put(EORWI + ASH(enc, 10) + ASH(a, 5) + d)
          END
        ELSIF imm = 0 THEN
          IF op = ANDI THEN Put(MOVZW + d) ELSE Put(ORRW + ASH(a, 16) + ASH(ZR, 5) + d) END
        ELSIF imm = -1 THEN
          IF op = ANDI THEN Put(ORRW + ASH(a, 16) + ASH(ZR, 5) + d)
          ELSIF op = ORI THEN Put(MOVNW + d)
          ELSE Put(ORNW + ASH(a, 16) + ASH(ZR, 5) + d)
          END
        ELSE LoadConst(TI, imm);
          IF op = ANDI THEN PutR(AND, d, a, TI) ELSIF op = ORI THEN PutR(ORR, d, a, TI) ELSE PutR(XOR, d, a, TI) END
        END
    | MULLI: LoadConst(TI, imm); PutR(MULLW, d, a, TI)
    END
  END PutI;

  (* rt := rn + off or rn + off := rt, op a load or a store with an unsigned scaled offset; rn VirtualFP: the
    frame size is added in Exit *)
  PROCEDURE PutD*(op, rt, rn, off: LONGINT);
    VAR scale: LONGINT;
  BEGIN
    rt := rt MOD 32;
    IF rn = VirtualFP THEN localAccess[lacx] := pc; localOffset[lacx] := off; INC(lacx); Put(op + ASH(SP, 5) + rt)
    ELSE
      scale := ASH(1, Bits(op, 30, 2));
      IF (off >= 0) & (off MOD scale = 0) & (off DIV scale < 1000H) THEN Put(op + ASH(off DIV scale, 10) + ASH(rn, 5) + rt)
      ELSIF (off >= -256) & (off < 256) THEN Put(op - 1000000H + ASH(off MOD 200H, 12) + ASH(rn, 5) + rt)  (* LDUR, STUR *)
      ELSE LoadConst(TI, off); Put(op - 1000000H + 20C800H + ASH(TI, 16) + ASH(rn, 5) + rt)  (* [xn, wTI, SXTW] *)
      END
    END
  END PutD;

  PROCEDURE PutExt*(signed16: BOOLEAN; d, a: LONGINT);  (* d := a as SHORTINT or INTEGER, sign extended *)
  BEGIN
    IF signed16 THEN Put(SBFMW + ASH(15, 10) + ASH(a, 5) + d) ELSE Put(SBFMW + ASH(7, 10) + ASH(a, 5) + d) END
  END PutExt;

  PROCEDURE PutNeg*(d, a: LONGINT);  (* d := -a *)
  BEGIN Put(SUBW + ASH(a, 16) + ASH(ZR, 5) + d)
  END PutNeg;

  PROCEDURE PutMov*(d, a: LONGINT);  (* d := a, general registers, SP too *)
  BEGIN
    IF (d = SP) OR (a = SP) THEN Put(ADDXI + ASH(a, 5) + d) ELSE Put(ORRW + ASH(a, 16) + ASH(ZR, 5) + d) END
  END PutMov;

  PROCEDURE PutF*(op, ft, fa, fb: LONGINT);  (* floating point; register numbers MOD 32; unary: ft := op fb *)
    VAR base: LONGINT;
  BEGIN
    ft := ft MOD 32; fa := fa MOD 32; fb := fb MOD 32;
    base := op; IF ODD(op DIV Dbl) THEN DEC(base, Dbl) END;
    IF (base = FNEG) OR (base = FABS) OR (base = FMOV) OR (op = FCVTDS) OR (op = FCVTSD) THEN Put(op + ASH(fb, 5) + ft)
    ELSE Put(op + ASH(fb, 16) + ASH(fa, 5) + ft)
    END
  END PutF;

  PROCEDURE PutTrap*( nr: LONGINT);  (* UDF #nr *)
  BEGIN Put(nr MOD IMM16)
  END PutTrap;

  PROCEDURE CondCode(c: LONGINT): LONGINT;  (* the AArch64 condition *)
  BEGIN
    CASE c OF
      BEQ: RETURN 0 | BNE: RETURN 1 | BLT: RETURN 11 | BGE: RETURN 10 | BGT: RETURN 12 | BLE: RETURN 13
    | BLTU: RETURN 3 | BGEU: RETURN 2 | BGTU: RETURN 8 | BLEU: RETURN 9
    END
  END CondCode;

  PROCEDURE PutBC*(c, disp: LONGINT);  (* branch on condition c of the flags, disp in words *)
  BEGIN Put(SetBD(BCOND + CondCode(c), disp))
  END PutBC;

  PROCEDURE PutB*(disp: LONGINT);  (* branch, disp in words *)
  BEGIN Put(SetLI(B, disp))
  END PutB;

  PROCEDURE PutBL*(disp: LONGINT);
  BEGIN Put(SetLI(BL, disp))
  END PutBL;

  PROCEDURE PutBLR*(r: LONGINT);  (* call the address in r *)
  BEGIN Put(BLR + ASH(r, 5))
  END PutBLR;

  PROCEDURE PutBR*(r: LONGINT);  (* jump to the address in r *)
  BEGIN Put(BR + ASH(r, 5))
  END PutBR;

  PROCEDURE PutAdr*(r, disp: LONGINT);  (* r := the address disp words ahead *)
  BEGIN Put(ADR + ASH(disp MOD 80000H, 5) + r)  (* disp*4: immhi in 5..23, immlo 0 *)
  END PutAdr;

  PROCEDURE PutCmp*(unsigned: BOOLEAN; rs, rt: LONGINT);  (* 31: the zero register *)
  BEGIN Put(CMPW + ASH(rt, 16) + ASH(rs, 5))
  END PutCmp;

  PROCEDURE PutCmpI*(unsigned: BOOLEAN; rs, imm: LONGINT);
  BEGIN
    IF (imm >= 0) & (imm < 1000H) THEN Put(CMPWI + ASH(imm, 10) + ASH(rs, 5))
    ELSIF (imm < 0) & (imm > -1000H) THEN Put(CMNWI + ASH(-imm, 10) + ASH(rs, 5))
    ELSE LoadConst(TI, imm); PutCmp(unsigned, rs, TI)
    END
  END PutCmpI;

  PROCEDURE PutTrapUnless*(c, nr: LONGINT);  (* trap nr unless the condition c holds *)
  BEGIN PutBC(c, 2); PutTrap(nr)
  END PutTrapUnless;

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

  PROCEDURE Fixup*(L: Label);  (* enter pc at L, pc > L *)
    VAR c: LONGINT;
  BEGIN
    c:=code[L];
    IF IsB(c) THEN code[L] := SetLI(c, pc - L)
    ELSE OPM.err(901)
    END
  END Fixup;

  PROCEDURE FixLink*(L: Label);
    VAR L1: Label; c: LONGINT;
  BEGIN
    IF ~CodeOvF & (L # 0) THEN
      REPEAT
        L1 := L; c := code[L1];
        IF IsBCond(c) THEN L := L1 + GetBD(c) + 1; code[L1] := SetBD(c, pc - L1)
        ELSIF IsB(c) THEN L := L1 + GetLI(c) + 1; code[L1] := SetLI(c, pc - L1)
        ELSE OPM.err(918); OPM.LogWHex(c); L := L1
        END;
      UNTIL L = L1
    END
  END FixLink;

  PROCEDURE FixLinkWith*(L, val: Label);
    VAR L1: Label; c: LONGINT;
  BEGIN
    IF ~CodeOvF & (L # 0) THEN
      REPEAT
        L1 := L; c := code[L1];
        IF IsBCond(c) THEN L := L1 + GetBD(c) + 1; code[L1] := SetBD(c, val - L1 - 1)
        ELSIF IsB(c) THEN L := L1 + GetLI(c) + 1; code[L1] := SetLI(c, val - L1 - 1)
        ELSE OPM.err(903); L := L1
        END
      UNTIL L = L1
    END
  END FixLinkWith;

  PROCEDURE MergedLinks*(L0, L1: Label): Label;
    VAR L2, L3: Label; c: LONGINT;
  BEGIN
    IF ~CodeOvF & (L0 # 0) THEN L2 := L0;
      LOOP
        c := code[L2];
        IF IsBCond(c) THEN L3 := L2 + GetBD(c) + 1
        ELSIF IsB(c) THEN L3 := L2 + GetLI(c) + 1
        ELSE OPM.err(904); OPM.LogWHex(c); EXIT
        END;
        IF L3 = L2 THEN EXIT END ;
        L2 := L3
      END;
      IF IsBCond(c) THEN code[L2] := SetBD(c, L1 - 1 - L2) ELSE code[L2] := SetLI(c, L1 - 1 - L2) END;
      RETURN L0
    ELSE RETURN L1
    END
  END MergedLinks;

  PROCEDURE FixBranches(proc: OPT.Object);  (* forward calls; addresses of proc are left to the loader *)
    VAR L, L1, keep: Label; c: LONGINT;
  BEGIN
    L := proc.linkadr; keep := 0;
    IF ~CodeOvF & (L # 0) THEN
      IF proc.x < shiftx THEN DEC(L, LONG(shiftTab[proc.x])); proc.x := NoShift END ;
      REPEAT
        L1 := L; c := code[L1];
        IF IsB(c) THEN  (* forward declared procedure *)
          L := L1 + GetLI(c) + 1; code[L1] := SetLI(c, pc - L1)
        ELSIF IsMovz(c) THEN  (* the address of proc: a chain for the loader *)
          L := L1 + GetD(c) + 1;
          IF keep = 0 THEN code[L1] := SetD(c, -1) ELSE code[L1] := SetD(c, keep - L1 - 1) END;
          keep := L1
        ELSE OPM.err(905); OPM.LogWHex( c); L := L1
        END;
      UNTIL L = L1;
    END ;
    proc^.linkadr := keep; proc.x := NoShift
  END FixBranches;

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
        ELSE OPM.err(215); rt := 4
        END
      ELSE (* class = VarReg *)
        IF LeafProc & (PickR(CallerSavedR, rt) OR PickR(CalleeSavedR, rt)
          ) OR ~LeafProc & (
            InterProcInf & (
              PickR(mayBeUsedR*CalleeSavedR, rt) OR PickR(CalleeSavedR, rt) OR PickR(mayBeUsedR, rt)) OR
            PickR(CalleeSavedR, rt) OR PickR(CallerSavedR, rt)
          )
        THEN INCL(locUsedR, rt); INCL(permLiveR, rt)
        ELSE OPM.err(215); rt := 4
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

  (* Compare the operands of the Cond item x into the flags and return its condition. *)
  PROCEDURE Compare(VAR x: Item): LONGINT;
    VAR rs, rt: LONGINT;
  BEGIN
    rs := x.reg; rt := x.reg2;
    IF rs >= 32 THEN
      IF x.descmode = 1 THEN Put(FCMP + Dbl + ASH(rt MOD 32, 16) + ASH(rs MOD 32, 5))
      ELSE Put(FCMP + ASH(rt MOD 32, 16) + ASH(rs MOD 32, 5))
      END
    ELSE PutCmp(x.offset >= 8, rs, rt)
    END;
    RETURN x.offset
  END Compare;

  PROCEDURE PutCond*(VAR x: Item; loc: Label; locok: BOOLEAN);
    VAR c, disp: LONGINT;
  BEGIN
    c := Compare(x);
    IF loc = 0 THEN (* end of chain *) disp := -1
    ELSIF ~locok THEN disp := loc - pc - 1
    ELSE disp := loc
    END;
    IF disp < -40000H THEN  (* far backwards *)
      Invert(c); PutBC(c, 2); PutB(disp - 1)
    ELSE PutBC(c, disp)
    END;
    Release(x.reg); Release(x.reg2)
  END PutCond;

  PROCEDURE SetLink*(VAR link: LONGINT);
  BEGIN
    IF link = 0 THEN link := -1;
    ELSE
      IF link < thisProc + MaxEntryCode THEN adjustLink[adjlx] := pc; INC(adjlx) END;
      link := (link - pc -1);
    END
  END SetLink;

  PROCEDURE Link*(obj: OPT.Object): LONGINT;
    VAR link: LONGINT;
  BEGIN
    IF (obj.linkadr # 0) & (obj.x < shiftx) THEN DEC(obj.linkadr, LONG(shiftTab[obj.x])) END ;
    obj.x := curshiftx; link := obj.linkadr; obj.linkadr := pc; SetLink(link);
    RETURN link
  END Link;

  (* the three words of an access to obj (global variable, constant, procedure): see the top; op uses x15 with
    the offset 0, or is ADDI (the address) *)
  PROCEDURE PutLinked(op, rt: LONGINT; obj: OPT.Object; offset: LONGINT);
  BEGIN
    Put(SetD(MOVZW + T2, Link(obj))); Put(offset);
    IF op = ADDI THEN PutMov(rt, T2) ELSE PutD(op, rt, T2, 0) END
  END PutLinked;

  PROCEDURE CallExt*(obj: OPT.Object);  (* call into another module (or the Kernel runtime), fixed by the loader *)
  BEGIN Put(SetLI(BL, Link(obj))); Put(NOP); Put(NOP); Put(NOP)
  END CallExt;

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

  PROCEDURE Base*(VAR x: Item; rt: LONGINT);    (* x.mode IN {Var, VarPar, Based}, returned x.mode = Based *)
    VAR lev: SHORTINT; typ: OPT.Struct; offset: LONGINT;
  BEGIN
    IF rt >= 32 THEN rt := -1 END ;
    lev := x.mnolev;
    CASE x.mode OF
      Var:
        IF (x.offset > 0) & (x.offset < 64) THEN OPM.err(127) END ;
        IF x.offset >= 64 THEN DEC(x.offset, 64) END ;
        IF lev <= 0 THEN (* global or extern, Var only and string const*)
          GetR(TempReg, rt);
          PutLinked(ADDI, rt, x.obj, x.offset);
          x.offset := 0; x.reg := rt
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

  (* x.mode = Based: the stack extension added to an offset to the virtual frame pointer (PutD and PutI take any
    offset) *)
  PROCEDURE AddUpperToBase(VAR x: Item);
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

  (* rt := the value of the condition c of the flags, 0 or 1: CSET *)
  PROCEDURE CondValue(c, rt: LONGINT);
  BEGIN
    Put(CSINCW + ASH(ZR, 16) + ASH(S.VAL(LONGINT, S.VAL(SET, CondCode(c)) / {0}), 12) + ASH(ZR, 5) + rt)
  END CondValue;

  PROCEDURE Load*(VAR x: Item; rt: LONGINT);  (* returned x.mode = Reg, x.typ must be defined if not Reg*)
    VAR lower, c: LONGINT; f: SHORTINT;
  BEGIN
    CASE x.mode OF
      Var:
        f := x.typ^.form; lower := x.offset;
        IF (lower >= 0) & (lower < 64) THEN x.mode := Reg; x.reg := lower
        ELSIF x.mnolev <= 0 THEN (* global or extern *)
          IF lower >= 64 THEN DEC(x.offset, 64) END ;
          IF f IN realSet THEN GetF(TempReg, rt) ELSE GetR(TempReg, rt) END;
          PutLinked(loadOp[f], rt MOD 32, x.obj, x.offset);
          x.mode := Reg; x.reg := rt;
        ELSE (* local or intermediate *)
          Base(x, rt); Load(x, rt);
        END
    | VarPar:
        Base(x, rt); Load(x, rt)
    | Con:
        GetR(TempReg, rt); LoadConst(rt, x.offset);
        x.mode := Reg; x.reg := rt
    | XProc, IProc:
        GetR(TempReg, rt);
        PutLinked(ADDI, rt, x.obj, 0);
        x.mode := Reg; x.reg := rt
    | Based:
        AddUpperToBase(x);
        f := x.typ^.form;
        ReleaseR(x.reg);
        IF f IN realSet THEN GetF(TempReg, rt) ELSE GetR(TempReg, rt) END;
        PutD(loadOp[f], rt MOD 32, x.reg, x.offset);
        x.mode := Reg; x.reg := rt;
    | Cond:
        IF (x.Tjmp = 0) & (x.Fjmp = 0) THEN
          c := Compare(x); Release(x.reg); Release(x.reg2);
          GetR(TempReg, rt); CondValue(c, rt)
        ELSE
          GetR(TempReg, rt);
          PutCond(x, 3, TRUE); FixLink(x.Fjmp); LoadConst(rt, 0); PutB(2);
          FixLink(x.Tjmp); LoadConst(rt, 1)
        END;
        x.mode := Reg; x.reg := rt
    | Reg:
    ELSE OPM.err(127); x.mode := Reg; x.reg := 4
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
    IF (ry = SP) & (x.mode # Reg) THEN PutMov(TI, SP); ry := TI END;  (* 31 in a store is the zero register *)
    CASE x.mode OF
      Var:
        IF x.mnolev <= 0 THEN (* global or extern *)
          IF lower >= 64 THEN DEC(lower, 64) END;
          PutLinked(storeOp[xform], ry MOD 32, x.obj, lower);
          Release(ry)
        ELSE (* local or intermediate *)
          Base(x, -1); Move(x, y, xform)
        END
    | VarPar:
        Base(x, -1); Move(x, y, xform)
    | Based:
        AddUpperToBase(x); lower := x.offset;
        ReleaseR(x.reg);
        PutD(storeOp[xform], ry MOD 32, x.reg, lower);
        Release(ry)
    | Reg:
        rx := x.reg;
        IF ry # rx THEN
          IF rx < 32 THEN
            IF ry < 32 THEN PutMov(rx, ry); ReleaseR(ry)
            ELSE OPM.err(713);
            END
          ELSIF rx < 64 THEN
            IF ry < 32 THEN OPM.err(712);
            ELSE Put(FMOV + Dbl + ASH(ry MOD 32, 5) + rx MOD 32)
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
    PutF(func, ft MOD 32, fx MOD 32, fy MOD 32);
    RETURN ft
  END PutFPA;

  PROCEDURE IntToReal*(VAR x: Item; ft: LONGINT; single: BOOLEAN);  (* x := FLOAT(x), rounded to the nearest *)
    VAR rx: LONGINT;
  BEGIN
    Load(x, -1); rx := x.reg; ReleaseR(rx); GetF(TempReg, ft);
    IF single THEN Put(SCVTF + ASH(rx, 5) + ft MOD 32) ELSE Put(SCVTF + Dbl + ASH(rx, 5) + ft MOD 32) END;
    x.mode := Reg; x.reg := ft
  END IntToReal;

  PROCEDURE RealToInt*(VAR x: Item; rt: LONGINT);  (* x := ENTIER(x), rounding toward minus infinity *)
    VAR fx: LONGINT; double: BOOLEAN;
  BEGIN
    double := x.typ^.form = LReal;
    Load(x, -1); fx := x.reg; ReleaseF(fx); GetR(TempReg, rt);
    IF double THEN Put(FCVTMS + Dbl + ASH(fx MOD 32, 5) + rt) ELSE Put(FCVTMS + ASH(fx MOD 32, 5) + rt) END;
    x.mode := Reg; x.reg := rt
  END RealToInt;

  PROCEDURE MoveBits*(VAR x: Item; rt: LONGINT; toReal: BOOLEAN);  (* SYSTEM.VAL between REAL and LONGINT *)
    VAR r: LONGINT;
  BEGIN
    Load(x, -1); r := x.reg;
    IF toReal THEN ReleaseR(r); GetF(TempReg, rt); Put(FMOVSW + ASH(r, 5) + rt MOD 32)
    ELSE ReleaseF(r); GetR(TempReg, rt); Put(FMOVWS + ASH(r MOD 32, 5) + rt)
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
    VAR zeroTrap: BOOLEAN;
  BEGIN
    zeroTrap := (y.mode # Con) OR (y.offset <= 0);
    Load(x, -1); Load(y, -1);
    ReleaseR(x.reg); GetR(TempReg, rt); ReleaseR(y.reg);
    IF rt = y.reg THEN rt := -1; GetR(TempReg, rt) END;
    IF zeroTrap THEN PutCmpI(FALSE, y.reg, 0); PutTrapUnless(BGT, ZeroTrap) END;
    IF mod THEN  (* r := x - (x quot y) * y; IF r < 0 THEN INC(r, y) END *)
      PutR(DIVW, T0, x.reg, y.reg);
      Put(MSUBW + ASH(y.reg, 16) + ASH(x.reg, 10) + ASH(T0, 5) + rt);
      PutI(SRAI, T1, rt, 31);
      PutR(AND, T1, T1, y.reg);
      PutR(ADD, rt, rt, T1)
    ELSE  (* q := (x - s) quot y + s, s = -1 for x < 0, else 0 *)
      PutI(SRAI, T1, x.reg, 31);
      PutR(SUB, T0, x.reg, T1);
      PutR(DIVW, rt, T0, y.reg);
      PutR(ADD, rt, rt, T1)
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
      INC(proc^.adr, LONG(pc));  (* do not destroy mthd no *)
      FixBranches(proc)
    END ;
    thisProc := pc; INC(pc, MaxEntryCode); curshiftx := shiftx
  END Enter;

  (* polpo: after the stack pointer went down by n bytes, more than a page: one word in every page of the frame is
    written, from the top down, then the one at the stack pointer, so that an overflow meets the pages below a coroutine
    stack that cannot be touched before any store reaches memory beyond them. T0 is free at the entry; what is stored
    does not matter *)
  PROCEDURE Probe(n: LONGINT);
    VAR loop: LONGINT;
  BEGIN
    LoadConst(T0, n); Put(ADDXUXTW + ASH(T0, 16) + ASH(SP, 5) + T0);  (* the stack pointer before *)
    loop := pc;
    Put(SUBXI + ASH(1, 22) + ASH(1, 10) + ASH(T0, 5) + T0);  (* sub x16, x16, #4096 *)
    PutMov(TI, SP); PutCmp(TRUE, TI, T0); PutBC(BGEU, 3);  (* at or below the stack pointer: done *)
    PutD(STW, T0, T0, 0);
    PutB(loop - pc);
    PutD(STW, T0, SP, 0)
  END Probe;

  (* the offsets to SP of the instructions of localAccess, with the frame size added *)
  PROCEDURE FixLocals;
    VAR i, j, instr, off, scale: LONGINT;
  BEGIN
    i := 0;
    WHILE i < lacx DO
      j := localAccess[i]; off := localOffset[i] + frameSize; instr := code[j];
      IF Bits(instr, 23, 9) = 122H THEN  (* ADD x, sp, #imm *)
        IF (off < 0) OR (off >= 1000H) THEN OPM.err(909) END;
        code[j] := SetBits(instr, 10, 12, off)
      ELSE
        scale := ASH(1, Bits(instr, 30, 2));
        IF (off >= 0) & (off MOD scale = 0) & (off DIV scale < 1000H) THEN code[j] := SetBits(instr, 10, 12, off DIV scale)
        ELSIF (off >= -256) & (off < 256) THEN code[j] := instr - 1000000H + ASH(off MOD 200H, 12)
        ELSE OPM.err(909)
        END
      END;
      INC(i)
    END
  END FixLocals;

  PROCEDURE Exit*(proc: OPT.Object; VAR calleeUsed: RegSet; VAR pcOffset: INTEGER);
    VAR i, j, savedPC, shift: INTEGER; sp, fp, y: Item;
        instr, spdisp, offset, varSize, calleeSize, dummy: LONGINT;
        saveR, saveF: SET; openProc: BOOLEAN;
  BEGIN
    calleeUsed.r := locUsedR + calleesUsedR; calleeUsed.f := locUsedF + calleesUsedF;
    IF proc = NIL THEN (* module *)
      openProc := TRUE; varSize := 0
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
    INC(callArea, (-callArea) MOD 16);  (* the stack pointer stays a multiple of 16 *)
    IF dynArrCopied THEN
      IF code[resCallArea] = ADDXI + ASH(SP, 5) + SP THEN  (* add sp, sp, #0 from OPC.Enter *)
        IF callArea >= 1000H THEN OPM.err(909) END;
        code[resCallArea] := SUBXI + ASH(callArea, 10) + ASH(SP, 5) + SP
      ELSE OPM.err(920); OPM.LogWHex( code[resCallArea]);
      END;
    END ;
    (* entry code: *)
    savedPC := pc; pc := thisProc; curshiftx := NoShift;
    IF ~LeafProc THEN INCL(saveR, RA) END ;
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
    INC(calleeSize, (-(calleeSize - varSize + callArea)) MOD 16);  (* the frame a multiple of 16 *)
    frameSize := calleeSize - varSize + callArea;
    IF dynArrCopied THEN spdisp := calleeSize - varSize ELSE spdisp := frameSize END ;
    IF spdisp > 0 THEN AddX(SP, SP, -spdisp) END;
    IF spdisp > 4096 THEN Probe(spdisp) END ;  (* polpo *)
    IF dynArrCopied THEN offset := 0 ELSE offset := callArea END ;
    SaveRegs(saveR, saveF, offset, dummy);
    IF ~NoFP THEN AddX(FP, SP, spdisp)
    ELSE FixLocals
    END ;
    shift := thisProc + MaxEntryCode - pc; pcOffset := shift;
    i := 0;
    WHILE i < adjlx DO
      j := adjustLink[i]; INC(i); instr := code[j];
      IF IsB(instr) THEN code[j] := SetLI(instr, GetLI(instr) + shift)
      ELSE code[j] := SetD(instr, GetD(instr) + shift)  (* three words to the loader *)
      END
    END ;
    shiftTab[shiftx] := shift; INC(shiftx);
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
      IF (frameSize > 0) THEN AddX(SP, SP, frameSize) END;
    ELSE PutMov(SP, T0)
    END;
    Put(RET);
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
        patch := pc; Put(SUBXI + ASH(1, 10) + ASH(SP, 5) + SP)  (* sub sp, sp, #1, to be patched *)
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
      IF saveSize >= 1000H THEN OPM.err(909) END;
      code[patch] := SetBits(code[patch], 10, 12, saveSize);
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
        AddX(SP, SP, saveSize);
        DEC(stackExt, saveSize)
      END
    END
  END RestoreRegisters;

  PROCEDURE OutRefPoint*;
  BEGIN
    OPM.RefW(0F8X); OPM.RefWNum(pc);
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
    VAR link: INTEGER;
  BEGIN
    link := SHORT(obj.linkadr);
    IF (link # 0) & (obj.x < shiftx) THEN DEC(link, shiftTab[obj.x]); obj.linkadr := link; obj.x := NoShift END ;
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
    VAR i, nofexp, nofcom, nofptr: INTEGER;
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
    INC(pc, pc MOD 2);
    WHILE (conx MOD 8) # 0 DO DEC(conx); constant[conx] := 0X END;
  (*HeaderBlk*)
    nofexp := 0; nofdesc := 0; nofcom := 0; nofptr := 0;
    OPM.ObjWNum(OPT.nofGmod-1); WLink(KNewRec); WLink(KNewSys); WLink(KNewArr);
    WLink(GlobData); OPM.ObjWNum(-sb);
    OPM.ObjWNum( LEN(constant)-conx);
    OPM.ObjWNum(pc); WriteName(OPT.SelfName);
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
    OPM.ObjW(88X); i := 0;
    WHILE i < pc DO OPM.ObjWLInt(code[i]); INC(i) END ;
  (*UseBlk*)
    OPM.ObjW(89X); i := 1;
    WHILE i < OPT.nofGmod DO Use(OPT.GlbMod[i].right); OPM.ObjW(0X); INC(i) END;
  (*RefBlk written in OPM.RegisterRefObj*)
    IF OPM.noerr THEN OPM.RegisterRefObj(nofexp, nofdesc, nofcom, nofptr) END;
    OPM.pc:=pc; OPM.sb:=sb;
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

END QOPL.
