MODULE Platform;  (** the part of voc's Platform that the modules shared with voc use *)

(* The procedures here have the names and parameters of the ones in voc's Platform
  (src/runtime/Platformunix.Mod), so that such modules compile unchanged; procedures are added
  when a shared module needs them. polpo's own modules use Kernel, Linux0 and Files.

  Differences from voc:
  - GetClock gives the time of polpo's clock, UTC; voc gives the local time. As in voc, the year
    in d is the year MOD 100.
  - The handler of SetInterruptHandler is called when Ctrl+C arrives (trap 13 of the kernel);
    when it returns, the program ends as after a trap, with exit status 2 (in voc it goes on where
    it was interrupted). The other traps are shown by traps.Handler.
  - getEnv takes the environment from Kernel.GetConfig, which reads it where the process starts;
    a variable set to "" counts as not set. In loksh, Kernel.Log records each variable looked up,
    with its value.
  - Exit(1) leaves without the termination handlers of the modules: Kernel.Shutdown(1) means a
    normal end, with exit status 0.
  - A TerminalState is the number of a saved state of a terminal (32 at most), not an address; the
    terminal procedures work through termios. StdIn, StdOut and StdErr are plain constants. *)

IMPORT SYSTEM, Kernel, Linux0, traps, termios;

CONST
  StdIn* = 0; StdOut* = 1; StdErr* = 2;  (** the standard files *)
  MaxStates = 32;
  EINTR = 4; EBADF = 9; ENOMEM = 12; ENOTTY = 25;

TYPE
  SignalHandler* = PROCEDURE (signal: LONGINT);
  ErrorCode* = INTEGER;  (** 0, or the error number of Linux *)
  FileHandle* = LONGINT;
  TerminalState* = LONGINT;
  Settings = POINTER TO termios.Termios;

VAR
  interrupt: SignalHandler;
  states: ARRAY MaxStates OF Settings;

(** milliseconds since the program started, MOD 7FFFFFFFH *)
PROCEDURE Time*(): LONGINT;
BEGIN RETURN Kernel.GetTimer() MOD 7FFFFFFFH
END Time;

(** wait ms milliseconds *)
PROCEDURE Delay*(ms: LONGINT);
VAR tv: ARRAY 2 OF LONGINT; r: LONGINT;
BEGIN
  IF ms > 0 THEN
    tv[0] := ms DIV 1000; tv[1] := ms MOD 1000 * 1000;
    r := Linux0.Select0(0, 0, 0, 0, SYSTEM.ADR(tv[0]))
  END
END Delay;

(** seconds and microseconds since 1970 *)
PROCEDURE GetTimeOfDay*(VAR sec, usec: LONGINT);
VAR tv: ARRAY 2 OF LONGINT; r: LONGINT;
BEGIN
  r := Linux0.GetTimeOfDay(SYSTEM.ADR(tv[0]), 0); sec := tv[0]; usec := tv[1]
END GetTimeOfDay;

(** the time and the date in Oberon's form: t = hour*4096 + minute*64 + second,
  d = (year MOD 100)*512 + month*32 + day *)
PROCEDURE GetClock*(VAR t, d: LONGINT);
BEGIN
  Kernel.GetClock(t, d); d := d DIV 512 MOD 100 * 512 + d MOD 512
END GetClock;

(** the value of the environment variable var; FALSE when it is not set or empty *)
PROCEDURE getEnv*(var: ARRAY OF CHAR; VAR val: ARRAY OF CHAR): BOOLEAN;
BEGIN
  Kernel.GetConfig(var, val); RETURN val[0] # 0X
END getEnv;

(** the value of the environment variable var, "" when it is not set *)
PROCEDURE GetEnv*(var: ARRAY OF CHAR; VAR val: ARRAY OF CHAR);
BEGIN
  IF ~getEnv(var, val) THEN val[0] := 0X END
END GetEnv;

PROCEDURE Trap(trap, fp, pc, page: LONGINT);
BEGIN
  IF (trap = 13) & (interrupt # NIL) THEN interrupt(2) ELSE traps.Handler(trap, fp, pc, page) END
END Trap;

(** handler is called with 2 (SIGINT) when Ctrl+C arrives *)
PROCEDURE SetInterruptHandler*(handler: SignalHandler);
BEGIN
  interrupt := handler; Kernel.InstallTrap(Trap)
END SetInterruptHandler;

(** end the program with the exit status code *)
PROCEDURE Exit*(code: LONGINT);
BEGIN
  IF (code = 1) OR (code < 0) THEN Linux0.Exit0(code) ELSE Kernel.Shutdown(code) END
END Exit;

(** e is the error of a system call interrupted by a signal: it can be tried again *)
PROCEDURE Interrupted*(e: ErrorCode): BOOLEAN;
BEGIN RETURN e = EINTR
END Interrupted;

(** reads up to l bytes from h to p; n of them came *)
PROCEDURE Read*(h: FileHandle; p, l: LONGINT; VAR n: LONGINT): ErrorCode;
VAR r: LONGINT;
BEGIN
  r := Linux0.Read0(h, p, l);
  IF r < 0 THEN n := 0; RETURN SHORT(-r) END;
  n := r; RETURN 0
END Read;

PROCEDURE NewState(VAR state: TerminalState): BOOLEAN;
VAR i: LONGINT;
BEGIN
  i := 0; WHILE (i < MaxStates) & (states[i] # NIL) DO INC(i) END;
  IF i = MaxStates THEN state := 0; RETURN FALSE END;
  NEW(states[i]); state := i + 1; RETURN TRUE
END NewState;

PROCEDURE Valid(state: TerminalState): BOOLEAN;
BEGIN RETURN (state > 0) & (state <= MaxStates) & (states[state - 1] # NIL)
END Valid;

(** releases a state of CaptureTerminalState or CopyTerminalState; state becomes 0 *)
PROCEDURE ReleaseTerminalState*(VAR state: TerminalState);
BEGIN
  IF Valid(state) THEN states[state - 1] := NIL END;
  state := 0
END ReleaseTerminalState;

(** the settings of the terminal h, kept as state *)
PROCEDURE CaptureTerminalState*(h: FileHandle; VAR state: TerminalState): ErrorCode;
VAR r: LONGINT;
BEGIN
  state := 0;
  IF h < 0 THEN RETURN EBADF END;
  IF ~NewState(state) THEN RETURN ENOMEM END;
  r := termios.Get(h, states[state - 1]^);
  IF r < 0 THEN ReleaseTerminalState(state); RETURN SHORT(-r) END;
  RETURN 0
END CaptureTerminalState;

(** the terminal h gets the settings of state *)
PROCEDURE RestoreTerminalState*(h: FileHandle; state: TerminalState): ErrorCode;
VAR r: LONGINT;
BEGIN
  ASSERT(Valid(state), 100);
  IF h < 0 THEN RETURN EBADF END;
  r := termios.Set(h, states[state - 1]^);
  IF r < 0 THEN RETURN SHORT(-r) END;
  RETURN 0
END RestoreTerminalState;

(** a new state with the settings of source *)
PROCEDURE CopyTerminalState*(source: TerminalState; VAR copy: TerminalState): ErrorCode;
BEGIN
  ASSERT(Valid(source), 100);
  IF ~NewState(copy) THEN RETURN ENOMEM END;
  states[copy - 1]^ := states[source - 1]^;
  RETURN 0
END CopyTerminalState;

(** state without echo, lines, signals and flow control: a read returns each byte, Enter is CR *)
PROCEDURE MakeTerminalRaw*(state: TerminalState);
BEGIN
  ASSERT(Valid(state), 100);
  termios.MakeRaw(states[state - 1]^)
END MakeTerminalRaw;

(** a read with state returns what came within tenths tenths of a second, maybe nothing *)
PROCEDURE SetTerminalTimeout*(state: TerminalState; tenths: INTEGER);
BEGIN
  ASSERT(Valid(state) & (tenths >= 0) & (tenths <= 255), 100);
  termios.Timeout(states[state - 1]^, tenths)
END SetTerminalTimeout;

(** the lines and columns of the terminal h *)
PROCEDURE GetTerminalSize*(h: FileHandle; VAR lines, columns: INTEGER): ErrorCode;
VAR rows, cols: LONGINT;
BEGIN
  IF termios.WinSize(h, rows, cols) THEN lines := SHORT(rows); columns := SHORT(cols); RETURN 0 END;
  RETURN ENOTTY
END GetTerminalSize;

BEGIN
  interrupt := NIL
END Platform.
