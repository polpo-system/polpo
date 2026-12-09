(* ETH Oberon, Copyright 1990-2003 Computer Systems Institute, ETH Zurich, CH-8092 Zurich.
Refer to the license.txt file provided with this distribution. *)

MODULE Coroutines;	(** portable, the change of stacks itself in Coroutines0 *)
(* NW 3. 8. 89/JG 22. 5. 92/ARD 2. 9. 92 *)
(* ARD 6. 10. 93, Oberon version, compile with /no *)
(* pjm 14.11.96, port to Native Oberon *)
(* eos 13.8.98, added Init *)

(* polpo: a coroutine's stack is mapped outside the heap, with 64 KB below it that cannot be touched (an overflow stops
	the command there instead of writing over other memory; the compilers write to every page of a large frame from the
	top down, so that no frame reaches beyond them) and zeros above its top (the list of procedures after
	a trap ends there). Kernel.GC scans the stacks through Scan: the running one from its stack pointer, each waiting one
	from the stack pointer Coroutines0 stored. A coroutine whose procedure returns has ended and the main coroutine goes
	on; a trap in a coroutine ends it as well, and the main coroutine goes on in the loop of the kernel. The stack of an
	ended coroutine is given back after the next change of coroutines. *)

IMPORT SYSTEM, Kernel, Linux0, Coroutines0;

CONST
	MinStack = 10000H;	(* bytes at least; only the pages a coroutine uses take memory *)
	Above = 64;	(* bytes of zeros above the top of a stack *)
	Guard = 10000H;	(* bytes below a stack that cannot be touched *)
	MapFixed = 10H;
	New = 0; Started = 1; Ended = 2;	(* states *)

TYPE Coroutine* = POINTER TO CorDesc;

		Proc* = PROCEDURE(me: Coroutine);

		Stack* = POINTER TO RECORD END;

		CorDesc* = RECORD
			SP: LONGINT; P*: Proc; S*: Stack; L*: LONGINT;
			map, len: LONGINT;	(* polpo: the mapped memory of the stack, its lowest Guard bytes the guard *)
			state: SHORTINT;
			next: Coroutine	(* in the list of started coroutines *)
		END;

VAR
	main*: Coroutine;	(** main Coroutine *)
	cur: Coroutine;
	started: Coroutine;	(* the started coroutines that have not ended, whose stacks GC scans *)
	starting: Coroutine;	(* the coroutine Run starts *)
	ended: Coroutine;	(* its stack is given back after the next change *)

PROCEDURE Remove(me: Coroutine);
	VAR c: Coroutine;
BEGIN
	IF started = me THEN started := me.next
	ELSE
		c := started; WHILE (c # NIL) & (c.next # me) DO c := c.next END;
		IF c # NIL THEN c.next := me.next END
	END;
	me.next := NIL
END Remove;

PROCEDURE Unmap(me: Coroutine);
	VAR res: LONGINT;
BEGIN
	IF me.map # 0 THEN res := Linux0.Munmap0(me.map, me.len); me.map := 0; me.len := 0 END
END Unmap;

(* the stack of a coroutine that ended, given back from another stack *)
PROCEDURE Free;
BEGIN
	IF ended # NIL THEN Unmap(ended); ended := NIL END
END Free;

(* is sp on the stack of me? *)
PROCEDURE On(me: Coroutine; sp: LONGINT): BOOLEAN;
BEGIN
	RETURN (me.map # 0) & (sp >= me.map) & (sp - me.map < me.len)
END On;

(* after a trap in a coroutine the kernel goes on with the main stack: the coroutine has ended *)
PROCEDURE Check;
	VAR c: Coroutine;
BEGIN
	IF (cur # main) & ~On(cur, Coroutines0.SP()) THEN
		c := cur; cur := main; Remove(c); c.state := Ended; Unmap(c)
	END
END Check;

(* from Kernel.GC: the used part of every stack *)
PROCEDURE Scan(sp, org: LONGINT);
	VAR c, run: Coroutine;
BEGIN
	run := main;
	IF (cur # main) & On(cur, sp) THEN run := cur END;
	IF run = main THEN Kernel.MarkStack(sp, org)
	ELSE Kernel.MarkStack(sp, run.map + run.len); Kernel.MarkStack(main.SP, org)
	END;
	c := started;
	WHILE c # NIL DO
		IF (c # run) & On(c, c.SP) THEN Kernel.MarkStack(c.SP, c.map + c.len) END;
		c := c.next
	END
END Scan;

(* the first procedure on the stack of a new coroutine *)
PROCEDURE Run;
	VAR me: Coroutine;
BEGIN
	me := starting; starting := NIL;
	me.P(me);
	Remove(me); me.state := Ended; ended := me;
	cur := main; Coroutines0.Switch(me.SP, main.SP, NIL)
END Run;

(** Initialising a Coroutine c:
	NEW(c);  Init(c, Handler, stackSize); *)

PROCEDURE Init*(me: Coroutine; proc: Proc; size: LONGINT);
	VAR len, map, res: LONGINT;
BEGIN
	me.P := proc; me.L := size; me.S := NIL;
	IF size < MinStack THEN size := MinStack END;
	len := (size + Above + Linux0.PageSize - 1) DIV Linux0.PageSize * Linux0.PageSize + Guard;
	map := Linux0.Mmap20(0, len, 3, Linux0.MAPPRIVATE + Linux0.MAPANONYMOUS, 0, 0);
	IF (map < 0) & (map > -4096) THEN HALT(100) END;	(* no memory for the stack *)
	res := Linux0.Mmap20(map, Guard, 0, Linux0.MAPPRIVATE + Linux0.MAPANONYMOUS + MapFixed, 0, 0);
	me.map := map; me.len := len; me.SP := 0; me.state := New; me.next := NIL
END Init;

(** Start - Transfer control to a coroutine for the first time *)

PROCEDURE Start*(me: Coroutine);
	VAR from: Coroutine;
BEGIN
	Check;
	IF me.state # New THEN HALT(100) END;
	me.state := Started; me.next := started; started := me;
	starting := me; from := cur; cur := me;
	Coroutines0.Launch(from.SP, me.map + me.len - Above, Run);
	Free
END Start;

(** Transfer - Transfer control to a coroutine *)

PROCEDURE Transfer*(to: Coroutine);
	VAR from: Coroutine;
BEGIN
	Check;
	IF to.state = New THEN Start(to)
	ELSIF to.state = Ended THEN HALT(100)
	ELSIF to # cur THEN
		from := cur; cur := to;
		Coroutines0.Switch(from.SP, to.SP, NIL);
		Free
	END
END Transfer;

(** Discard - polpo: give back the stack of a coroutine that is not running; it cannot be transferred to again *)

PROCEDURE Discard*(me: Coroutine);
BEGIN
	Check;
	IF (me = cur) OR (me = main) THEN HALT(100) END;
	IF me.state # Ended THEN
		IF me.state = Started THEN Remove(me) END;
		me.state := Ended; Unmap(me)
	END
END Discard;

BEGIN
	NEW(main); main.state := Started; cur := main;
	Kernel.stackHook := Scan
END Coroutines.
