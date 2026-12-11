MODULE Coroutines0;  (** polpo: the change of stacks under Coroutines, AArch64 *)

(* A waiting coroutine keeps a frame of 160 bytes on its stack and its stack pointer in Coroutines: x19..x28 (the
  registers the compiler keeps values in across calls), x29 (the frame pointer), x30 (the return address) at 0..95,
  d8..d15 at 96..159, 8 bytes each. Switch and Launch build the same frame, so that one stored by Launch can be
  returned through by Switch. Both are leaf procedures: the parameters are in x0..x2 (the address of from, to, p). *)

IMPORT SYSTEM;

CONST
  SPReg = 31;

TYPE
  Proc* = PROCEDURE;

(** Switch: the registers onto this stack and its stack pointer into from, then the stack pointer to and the registers
  stored there; it returns where the coroutine of to called Switch or Launch *)
PROCEDURE Switch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  (* sub sp, sp, #160; stp x19..x30; stp d8..d15 *)
  SYSTEM.CODE(0D10283FFH); SYSTEM.CODE(0A90053F3H); SYSTEM.CODE(0A9015BF5H); SYSTEM.CODE(0A90263F7H);
  SYSTEM.CODE(0A9036BF9H); SYSTEM.CODE(0A90473FBH); SYSTEM.CODE(0A9057BFDH); SYSTEM.CODE(6D0627E8H);
  SYSTEM.CODE(6D072FEAH); SYSTEM.CODE(6D0837ECH); SYSTEM.CODE(6D093FEEH);
  SYSTEM.CODE(910003E9H); SYSTEM.CODE(0B9000009H); SYSTEM.CODE(9100003FH);  (* mov x9, sp; str w9, [x0]; mov sp, x1 *)
  (* ldp x19..x30; ldp d8..d15; add sp, sp, #160; ret *)
  SYSTEM.CODE(0A94053F3H); SYSTEM.CODE(0A9415BF5H); SYSTEM.CODE(0A94263F7H); SYSTEM.CODE(0A9436BF9H);
  SYSTEM.CODE(0A94473FBH); SYSTEM.CODE(0A9457BFDH); SYSTEM.CODE(6D4627E8H); SYSTEM.CODE(6D472FEAH);
  SYSTEM.CODE(6D4837ECH); SYSTEM.CODE(6D493FEEH); SYSTEM.CODE(910283FFH); SYSTEM.CODE(0D65F03C0H);
END Switch;

(** Launch: the registers and the stack pointer into from, as Switch, then p on the stack whose top is to; p must not
  return, it ends by switching to another coroutine *)
PROCEDURE Launch*(VAR from: LONGINT; to: LONGINT; p: Proc);
BEGIN
  SYSTEM.CODE(0D10283FFH); SYSTEM.CODE(0A90053F3H); SYSTEM.CODE(0A9015BF5H); SYSTEM.CODE(0A90263F7H);
  SYSTEM.CODE(0A9036BF9H); SYSTEM.CODE(0A90473FBH); SYSTEM.CODE(0A9057BFDH); SYSTEM.CODE(6D0627E8H);
  SYSTEM.CODE(6D072FEAH); SYSTEM.CODE(6D0837ECH); SYSTEM.CODE(6D093FEEH);
  (* mov x9, sp; str w9, [x0]; mov sp, x1; blr x2 *)
  SYSTEM.CODE(910003E9H); SYSTEM.CODE(0B9000009H); SYSTEM.CODE(9100003FH); SYSTEM.CODE(0D63F0040H);
  SYSTEM.CODE(64H)  (* udf #100: trap 100, as HALT(100) *)
END Launch;

(** the stack pointer *)
PROCEDURE SP*(): LONGINT;
  VAR sp: LONGINT;
BEGIN
  SYSTEM.GETREG(SPReg, sp); RETURN sp
END SP;

END Coroutines0.
