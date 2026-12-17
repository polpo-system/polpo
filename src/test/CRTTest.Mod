MODULE CRTTest;  (** loksh CRTTest.Run: crt and VT100 as voc's src/test/terminal/test-crt.py checks them *)

(* Each case runs TestCRT.Do in a child process. The cases of the screen output have /dev/null as standard input
  and output and send what Out writes into a pipe: the escape sequences must be the same bytes as voc writes. The
  terminal cases put a new pseudo terminal of 123 columns and 45 lines at the child's standard input and output,
  write keys into it, and check the keys read, raw mode while the keys are read, and the settings of the terminal
  afterwards, which must be those it had before, also after a HALT and when the program ends without crt.Close. *)

IMPORT SYSTEM, Linux0, Kernel, Out, Platform, termios, TestCRT;

CONST
  Timeout = 30000;  (* ms for a case; qemu is slow *)
  ESC = 1BX;

TYPE
  Bytes = ARRAY 4096 OF CHAR;

VAR
  checks, fails: LONGINT;
  pipeW: LONGINT;  (* the child's end of the output pipe *)
  expected: ARRAY 64 OF LONGINT; nexpected: LONGINT;

PROCEDURE Check(what: ARRAY OF CHAR; ok: BOOLEAN);
BEGIN
  INC(checks);
  IF ~ok THEN INC(fails); Out.String("FAIL "); Out.String(what); Out.Ln END
END Check;

(* the ioctls of pseudo terminals, by the numbering of this machine *)
PROCEDURE Ioctls(VAR getPtn, setLock, setWinSize: LONGINT);
BEGIN
  IF (Linux0.ARCH = "MIPS") OR (Linux0.ARCH = "MIPSBE") OR (Linux0.ARCH = "PPC") THEN
    getPtn := 40045430H; setLock := MIN(LONGINT) + 45431H; setWinSize := MIN(LONGINT) + 87467H
  ELSE
    getPtn := MIN(LONGINT) + 45430H; setLock := 40045431H; setWinSize := 5414H
  END
END Ioctls;

PROCEDURE Open(path: ARRAY OF CHAR; flags: LONGINT): LONGINT;
VAR name: ARRAY 64 OF CHAR;
BEGIN
  COPY(path, name); RETURN Linux0.Openat0(Linux0.ATFDCWD, SYSTEM.ADR(name[0]), flags, 0)
END Open;

PROCEDURE AppendInt(VAR s: ARRAY OF CHAR; x: LONGINT);
VAR d: ARRAY 12 OF CHAR; i, j: LONGINT;
BEGIN
  i := 0; REPEAT d[i] := CHR(x MOD 10 + 30H); x := x DIV 10; INC(i) UNTIL x = 0;
  j := 0; WHILE s[j] # 0X DO INC(j) END;
  WHILE i > 0 DO DEC(i); s[j] := d[i]; INC(j) END;
  s[j] := 0X
END AppendInt;

(* a new pseudo terminal: its master (nonblocking) and the path of its slave; FALSE if there is none *)
PROCEDURE NewPty(VAR master: LONGINT; VAR slave: ARRAY OF CHAR): BOOLEAN;
VAR getPtn, setLock, setWinSize, n, zero, r: LONGINT;
BEGIN
  Ioctls(getPtn, setLock, setWinSize);
  master := Open("/dev/ptmx", Linux0.ORDWR);
  IF master < 0 THEN RETURN FALSE END;
  zero := 0; r := Linux0.IOCtl0(master, setLock, SYSTEM.ADR(zero));
  n := -1; r := Linux0.IOCtl0(master, getPtn, SYSTEM.ADR(n));
  IF (r < 0) OR (n < 0) THEN r := Linux0.Close0(master); RETURN FALSE END;
  COPY("/dev/pts/", slave); AppendInt(slave, n);
  RETURN TRUE
END NewPty;

(* Out of the child writes into the pipe *)
PROCEDURE ToPipe(VAR s: ARRAY OF CHAR; len: LONGINT);
VAR r: LONGINT;
BEGIN
  IF len > 0 THEN r := Linux0.Write0(pipeW, SYSTEM.ADR(s[0]), len) END
END ToPipe;

(* a trap in the child ends it as a trap ends loksh, with the termination handlers (crt.Close) *)
PROCEDURE ChildStopped;
BEGIN Kernel.Shutdown(2)
END ChildStopped;

(* in the child: TestCRT.Do, then the end of the program (Kernel.Shutdown runs the termination handlers) *)
PROCEDURE Child(mode: ARRAY OF CHAR; keys: LONGINT);
BEGIN
  Kernel.InstallLoop(ChildStopped);
  TestCRT.Do(mode, keys);
  Kernel.Shutdown(1)
END Child;

(* waits up to ms for the child; its exit status, or -1 if it is still running *)
PROCEDURE Wait(pid, ms: LONGINT): LONGINT;
VAR st, r, t: LONGINT;
BEGIN
  t := Platform.Time() + ms;
  LOOP
    st := 0; r := Linux0.Waitpid0(pid, SYSTEM.ADR(st), 1 (* WNOHANG *));
    IF r = pid THEN RETURN st DIV 256 MOD 256 END;
    IF (r < 0) OR (Platform.Time() > t) THEN RETURN -1 END;
    Platform.Delay(5)
  END
END Wait;

(* reads what fd has, until wait ms passed without data or until the child ended and nothing more comes *)
PROCEDURE Collect(fd: LONGINT; VAR b: Bytes; VAR n: LONGINT; ms: LONGINT);
VAR r: LONGINT;
BEGIN
  LOOP
    IF Linux0.Poll0(fd, FALSE, ms) <= 0 THEN EXIT END;
    IF n >= LEN(b) - 1 THEN EXIT END;
    r := Linux0.Read0(fd, SYSTEM.ADR(b[n]), LEN(b) - 1 - n);
    IF r <= 0 THEN EXIT END;
    INC(n, r)
  END;
  b[n] := 0X
END Collect;

PROCEDURE Contains(VAR b: Bytes; n: LONGINT; s: ARRAY OF CHAR): BOOLEAN;
VAR i, k: LONGINT;
BEGIN
  i := 0;
  WHILE i < n DO
    k := 0; WHILE (s[k] # 0X) & (i + k < n) & (b[i + k] = s[k]) DO INC(k) END;
    IF s[k] = 0X THEN RETURN TRUE END;
    INC(i)
  END;
  RETURN FALSE
END Contains;

(* the screen output case mode: the bytes written, as want with ^ for Escape and | for a line end *)
PROCEDURE Screen(mode, want: ARRAY OF CHAR; status: LONGINT);
VAR fds: ARRAY 2 OF LONGINT; pid, r, n, st, i: LONGINT; b: Bytes; w: ARRAY 256 OF CHAR;
BEGIN
  r := Linux0.Pipe0(SYSTEM.ADR(fds[0]), 0);
  pid := Linux0.Fork0();
  IF pid = 0 THEN
    r := Linux0.Close0(fds[0]); pipeW := fds[1];
    r := Linux0.Close0(0); r := Open("/dev/null", Linux0.ORDonly);
    r := Linux0.Close0(1); r := Open("/dev/null", Linux0.OWRonly);
    r := Linux0.Close0(2); r := Open("/dev/null", Linux0.OWRonly);
    Out.writer := ToPipe;
    Child(mode, 0)
  END;
  r := Linux0.Close0(fds[1]);
  n := 0; st := Wait(pid, Timeout); Collect(fds[0], b, n, 100); r := Linux0.Close0(fds[0]);
  COPY(want, w); i := 0;
  WHILE w[i] # 0X DO IF w[i] = "^" THEN w[i] := ESC ELSIF w[i] = "|" THEN w[i] := 0AX END; INC(i) END;
  Check(mode, (st = status) & (n = i) & Contains(b, n, w));
  IF (st # status) OR (n # i) THEN Out.String("  status "); Out.Int(st, 0); Out.String(", bytes "); Out.Int(n, 0); Out.Ln END
END Screen;

PROCEDURE Same(VAR a, b: termios.Termios): BOOLEAN;
VAR i: LONGINT;
BEGIN
  IF (a.iflag # b.iflag) OR (a.oflag # b.oflag) OR (a.cflag # b.cflag) OR (a.lflag - {14, 29} # b.lflag - {14, 29}) THEN
    RETURN FALSE  (* PENDIN (14, on the PowerPC 29) may change *)
  END;
  i := 0; WHILE i < LEN(a.cc) DO IF a.cc[i] # b.cc[i] THEN RETURN FALSE END; INC(i) END;
  RETURN TRUE
END Same;

PROCEDURE Bool(b: BOOLEAN);
BEGIN IF b THEN Out.String("yes") ELSE Out.String("no") END
END Bool;

(* the "key:" numbers of the output *)
PROCEDURE Keys(VAR b: Bytes; n: LONGINT; VAR k: ARRAY OF LONGINT; VAR nk: LONGINT);
VAR i, x: LONGINT; neg: BOOLEAN;
BEGIN
  nk := 0; i := 0;
  WHILE i + 4 <= n DO
    IF (b[i] = "k") & (b[i + 1] = "e") & (b[i + 2] = "y") & (b[i + 3] = ":") & ((i = 0) OR (b[i - 1] = 0AX)) THEN
      INC(i, 4); neg := FALSE; IF b[i] = "-" THEN neg := TRUE; INC(i) END;
      x := 0; WHILE (i < n) & (b[i] >= "0") & (b[i] <= "9") DO x := x * 10 + ORD(b[i]) - 30H; INC(i) END;
      IF neg THEN x := -x END;
      IF nk < LEN(k) THEN k[nk] := x; INC(nk) END
    ELSE INC(i)
    END
  END
END Keys;

PROCEDURE Expect(a, b, c, d, e, f, g: LONGINT);
BEGIN
  expected[0] := a; expected[1] := b; expected[2] := c; expected[3] := d; expected[4] := e; expected[5] := f;
  expected[6] := g; nexpected := 0; WHILE (nexpected < 7) & (expected[nexpected] >= 0) DO INC(nexpected) END
END Expect;

(* a terminal case: the child reads nexpected keys (mode keys) from the chunks of input, separated by ^ in input
  when they are to be written one after another; ! is Escape, @ the byte 0 *)
PROCEDURE Terminal(mode, input: ARRAY OF CHAR);
VAR master, slave, pid, r, n, st, i, j, nk, lflags: LONGINT; path: ARRAY 32 OF CHAR; b: Bytes;
  ws: ARRAY 4 OF INTEGER; before, during, after: termios.Termios; raw, ok: BOOLEAN;
  chunk: ARRAY 128 OF CHAR; keys: ARRAY 64 OF LONGINT; getPtn, setLock, setWinSize: LONGINT; ready: ARRAY 8 OF CHAR;
BEGIN
  ready := "ready"; ready[5] := 0DX; ready[6] := 0AX; ready[7] := 0X;
  IF ~NewPty(master, path) THEN Check("a pseudo terminal", FALSE); RETURN END;
  Ioctls(getPtn, setLock, setWinSize);
  slave := Open(path, 2 (* O_RDWR, blocking *));
  ws[0] := 45; ws[1] := 123; ws[2] := 0; ws[3] := 0; r := Linux0.IOCtl0(slave, setWinSize, SYSTEM.ADR(ws[0]));
  r := termios.Get(slave, before);
  pid := Linux0.Fork0();
  IF pid = 0 THEN
    r := Linux0.Close0(master);
    r := Linux0.Close0(0); r := Linux0.Close0(1);
    r := Open(path, 2); r := Open(path, 2);  (* the standard input and output *)
    r := Linux0.Close0(2); r := Open("/dev/null", Linux0.OWRonly);
    Out.writer := NIL;
    Child(mode, nexpected)
  END;
  n := 0; i := Platform.Time() + Timeout;
  WHILE ~Contains(b, n, ready) & (Platform.Time() < i) DO Collect(master, b, n, 50) END;
  Check("ready", Contains(b, n, ready));
  raw := TRUE;
  IF (mode = "keys") OR (mode = "poll") THEN
    r := termios.Get(slave, during);
    IF Linux0.ARCH = "PPC" THEN lflags := 8 ELSE lflags := 1 END;  (* ICANON *)
    raw := ~(termios.ECHO IN during.lflag) & ~(lflags IN during.lflag) & ~(termios.isig IN during.lflag)
  END;
  i := 0;
  WHILE input[i] # 0X DO
    j := 0;
    WHILE (input[i] # 0X) & (input[i] # "^") DO
      IF input[i] = "!" THEN chunk[j] := ESC ELSIF input[i] = "@" THEN chunk[j] := 0X ELSE chunk[j] := input[i] END;
      INC(i); INC(j)
    END;
    IF j > 0 THEN r := Linux0.Write0(master, SYSTEM.ADR(chunk[0]), j) END;
    IF input[i] = "^" THEN INC(i); Platform.Delay(20) END
  END;
  st := Wait(pid, Timeout); Collect(master, b, n, 100);
  r := termios.Get(slave, after);
  Keys(b, n, keys, nk);
  ok := raw & Same(before, after) & (nk = nexpected);
  i := 0; WHILE ok & (i < nk) DO ok := keys[i] = expected[i]; INC(i) END;
  Check(mode, ok);
  IF ~ok THEN
    Out.String("  raw "); Bool(raw); Out.String(", restored "); Bool(Same(before, after));
    Out.String(", status "); Out.Int(st, 0); Out.String(", keys");
    i := 0; WHILE i < nk DO Out.Char(" "); Out.Int(keys[i], 0); INC(i) END; Out.Ln
  END;
  r := Linux0.Close0(slave); r := Linux0.Close0(master)
END Terminal;

(* keys of the cases with more than seven *)
PROCEDURE Many(from, to: LONGINT);
BEGIN
  nexpected := 0; WHILE from <= to DO expected[nexpected] := from; INC(nexpected); INC(from) END
END Many;

PROCEDURE Run*;
VAR s: ARRAY 64 OF CHAR; i: LONGINT;
BEGIN
  checks := 0; fails := 0;
  Screen("output", "^[12345A^[12345;23456H^[12L^[34M^[1;3;4;38;2;255;128;64m^[34;12H^[2J^[1;1H^[1M^[1L^[22m^[5m^[92m^[25m^[97m^[102m^[0m|", 0);
  Screen("clear", "^[2J^[1;1H", 0);
  Screen("pipe", "pipe checks passed|", 0);
  Expect(-1, -1, -1, -1, -1, -1, -1); Terminal("poll", "x");
  Expect(97, 256, 257, 259, 258, 260, 261); Terminal("keys", "a![A![B![C![D![H![F");
  Many(266, 277); Terminal("keys", "!OP!OQ!OR!OS![15~![17~![18~![19~![20~![21~![23~![24~");
  Expect(260, 264, 265, 261, 262, 263, -1); Terminal("keys", "![1~![2~![3~![4~![5~![6~");
  Expect(256, -1, -1, -1, -1, -1, -1); Terminal("keys", "!^[^A");
  Expect(27, -1, -1, -1, -1, -1, -1); Terminal("keys", "!");
  Expect(27, 122, 27, 91, 90, -1, -1); Terminal("keys", "!z![Z");
  Expect(27, 91, -1, -1, -1, -1, -1); Terminal("keys", "![");
  Expect(27, 91, 57, 57, 57, 57, 126); Terminal("keys", "![9999~");
  Expect(256, -1, -1, -1, -1, -1, -1); Terminal("keys", "![1;5A");
  Expect(27, 79, 120, -1, -1, -1, -1); Terminal("keys", "!Ox");
  s := "@"; s[1] := 0DX; s[2] := 3X; s[3] := 7FX; s[4] := 0X;
  Expect(0, 13, 3, 127, -1, -1, -1); Terminal("keys", s);
  s := "!["; i := 0; WHILE i < 40 DO s[2 + i] := "0"; INC(i) END; s[42] := "A"; s[43] := 0X;
  expected[0] := 27; expected[1] := 91; i := 0; WHILE i < 40 DO expected[2 + i] := 48; INC(i) END;
  expected[42] := 65; nexpected := 43; Terminal("keys", s);
  Expect(-1, -1, -1, -1, -1, -1, -1); Terminal("reopen", "");
  Terminal("cleanup", ""); Terminal("halt", "");
  Out.String("CRTTest: "); Out.Int(checks, 0); Out.String(" checks, "); Out.Int(fails, 0); Out.String(" failed"); Out.Ln
END Run;

END CRTTest.
