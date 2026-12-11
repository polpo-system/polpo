(* OBERON System 3

Copyright 1996 Team of the Institute of Computer Systems of ETH Zurich, ETH Center, CH-8092 Zurich,
e-mail: oberon@inf.ethz.ch.

This module may be used under the conditions of the general Oberon System 3 license contract.
The full text can be downloaded from ftp://ftp.inf.ethz.ch/pub/software/Oberon/System3/License.Text
or requested from the above-mentioned address.

Under the license terms dated it is in particular (a) prohibited to modify the interface of this module
in any way that disagrees with style or content of the system and (b) requested to provide all conversions
of the source code to another platform with the name OBERON. *)

MODULE Input;  (* pjm *)

(*
  Linux Native Oberon Input, p.matthias 1998

    2015-03-03  p.m.  first version for OLR on X11 and Framebuffer, derived from Display.Mod
    2015-03-10        fixed German characters in PollTTY
    2015-03-19  cleaned up, fixed PollX to make X11 working on MIPS & ARM again
    2015-03-26  prepared for copy&paste, added idle time when mouse button pressed
    2015-04-12  merged IdleFB and IdleX11, fixed Time for possible MIPS compiler bug
    2015-04-28  reduced idle time to 10ms
    2015-04-29  removed wait in PollX
    2015-05-15  turning of scrollwheel in X11 mouse does not send button press events any more
    2015-05-25  changed PollMouseFB
    2015-05-29  changed X11 character mapping
    2015-06-05  input event support  ( PollMouseFB, InitMouseFB ); use OMEVENT=/dev/input/eventX if correct device is not found
    2015-07-26  reading 32 bytes for events in PollX
    2015-12-01  PollX: Changed time arg. of Avail to 0 (otherwise pointer lags on MIPS)
    2016-08-24  Added HiDPI mode

see www.kernel.org/doc/Documentation/input/imput.txt and /usr/include/linux/input.h for information how to use input events (for mouse)

*)

(**
Module Input is responsible for event timing, mouse and keyboard input.
*)

IMPORT  Linux0, Kernel, FileDir, Display, Utf8, Oberon0, Texts0, SYSTEM;

CONST
  FdWords = 32;  (* polpo: the words of the fd_set of select, 1024 descriptors *)

  STDERR=2;
  KDSETMODE=4B3AH;

  TimeUnit* = Kernel.TimeUnit;  (** timer ticks per second ( fixed at 1000 for OLR).  *)

  SHIFT* = 0;  CTRL* = 1;  ALT* = 2;  (** for GetShiftState *)

(* X11 keystate *)
  Shift = 0; Lock = 1; Control = 2; NumLock=4; Win=6; Alt=7;
  CR = 0DX; LF = 0AX;

TYPE
(*
  PollMouse* = PROCEDURE (VAR keys: SET; VAR dx, dy, dz: INTEGER): BOOLEAN;  (** non-portable *)
  PollKeyboard* = PROCEDURE (VAR ch: CHAR; VAR keys: SET): BOOLEAN;  (** non-portable *)
*)
  TermIOs= RECORD
    ciflags, coflags, ccflags, clflags: SET;
    d: CHAR;
    ccc: ARRAY 31 OF CHAR;  (* polpo: room for every port's struct termios: PowerPC's has 44 bytes *)
  END;

  InputEvent=RECORD
        sec, usec: LONGINT;
        type, code: INTEGER;
        value: LONGINT;
  END;

  Chars* = POINTER TO ARRAY OF CHAR;  (* polpo: selection and clipboard text *)
  Event= RECORD
        code, detail: CHAR;
        sequence: INTEGER;
        time, a, b, c, d: LONGINT;
        ex, ey: INTEGER;
        f: LONGINT;
  END;
(* Events:

  KeyPress=2, KeyRelease=3, ButtonPress=4, ButtonRelease=5, MotionNotify=6, EnterNotify=7, LeaveNotify=8:
  a=root, b=event, c=child, d=rootx+100H*rooty, ex=eventx, xy=eventy, f=state+10000H*samescreen+1000000H*unused

  Expose=12:
  time=window, a=x+10000H*y, b=width+10000H*height

  PropertyNotify = 28
  time=window, a= Atom, b= timestamp, c=state

  SelectionClear=29:
  a=window, b=selection

  SelectionRequest=30:
  a=owner, b=requestor, c=selection, d=target, e=property, f=unused1

  SelectionNotify=31:
  a=requestor, b=selection, c=target, d=property, e= unused1, f=unused2

    KeyPress= RECORD
        code, detail: CHAR;
        sequence: INTEGER;
        time, root, event, child: LONGINT;
        rootx, rooty, eventx, eventy, state: INTEGER;
        samescreen, unused: CHAR;
    END;

    SelectionNotify= RECORD
        code, detail: CHAR;
        sequence: INTEGER;
        time, requestor, selection, target, property: LONGINT;
        unused1, unused2: LONGINT;
    END;
*)
CONST
  CURRENTTIME=0;
  XAPRIMARY = 1;
  XASTRING = 31;
  None= 0;

VAR
  clip*: Chars;  (* clipboard *)
  dfd: LONGINT;  (* Display Filedescriptor (X11 socket or /dev/fb0 *)
  mouseX, mouseY: INTEGER;
  inWin: BOOLEAN; winX, winY: INTEGER;  (* polpo: the mouse is in a window of its own, at winX, winY *)
  keyss, keyState: SET;
  modState: LONGINT;  (* polpo: X modifier mask of the last key or mouse event: 1 Shift, 4 Control, 8 Alt *)
  touch: BOOLEAN;  (* polpo: System.Touch = Yes in Oberon.Text: a tap with Ctrl is a middle click, with Shift a right click *)
  tapKey: INTEGER;  (* polpo: the key the left button stands for while it is down: 2 left, 1 middle, 0 right; -1 up *)
  err: LONGINT;
  cb1, cb2: LONGINT;
  buf: ARRAY 32 OF CHAR; (* input char buffer *)
  utf: ARRAY 32 OF BOOLEAN;
  keywarn: BOOLEAN;

  fds: ARRAY 3 OF LONGINT; nfds: LONGINT;  (* polpo: the descriptors Idle waits on, any numbers *)
  trace: BOOLEAN;

(* FB *)
  switching, onoberon: BOOLEAN;
  kbdfd: LONGINT;  (* keyboard fd *)
  mfd: LONGINT;  (* mouse fd *)
  oldtermios: TermIOs;

(* X11 *)
  CopyClip*, PasteClip*: PROCEDURE;  (* initialized in System *)
  Pause*: PROCEDURE;  (** polpo: Ctrl+Alt+P pauses or continues a command, set by Oberon *)
  lastPoll: LONGINT;  (* the time Time last read the keyboard *)
  pauseReq: BOOLEAN;  (* Ctrl+Alt+P was read, Pause is to be called *)
  x11, mmbe, iemouse: BOOLEAN;
  myProperty: LONGINT;
  (* polpo: the X CLIPBOARD, Ctrl+C / Ctrl+V *)
  xaClipboard, xaTargets, xaUtf8: LONGINT;  (* atoms *)
  board: Chars;  (* text copied with Ctrl+C *)
  pend: ARRAY 32 OF Event; npend: LONGINT;  (* events that arrived while waiting for a reply *)
  boardOwned: BOOLEAN;  (* Oberon owns CLIPBOARD *)

PROCEDURE WriteSH( str: ARRAY OF CHAR; i: LONGINT);
BEGIN
  Kernel.WriteString( str); Kernel.WriteHex( i, 8); Kernel.WriteLn;
END WriteSH;

PROCEDURE WriteString( str: ARRAY OF CHAR);
BEGIN
  Kernel.WriteString( str); Kernel.WriteLn;
END WriteString;

PROCEDURE WriteErr( str: ARRAY OF CHAR);
VAR res, len: LONGINT;
BEGIN
  Kernel.WriteString( str); Kernel.WriteLn;
  len:=0;
  WHILE (str[len]#0X) & (len < LEN(str)-1) DO INC( len) END;
  str[len]:=0AX;
  res:=Linux0.Write0(STDERR, SYSTEM.ADR(str), len+1);
END WriteErr;

PROCEDURE RequireSelectable(fd: LONGINT);
BEGIN
  IF (fd < 0) OR (fd >= FdWords * 32) THEN
    WriteErr("Input: file descriptor outside select range 0..1023");
    WriteSH("Input file descriptor: ", fd);
    Kernel.Shutdown(1)
  END
END RequireSelectable;

PROCEDURE Put(ch: CHAR; isUTF: BOOLEAN);
BEGIN
  buf[cb2 MOD 32] := ch; utf[cb2 MOD 32] := isUTF; INC(cb2)
END Put;

PROCEDURE PutUnicode(u: LONGINT);
VAR s: ARRAY 4 OF CHAR; n, i: INTEGER;
BEGIN
  Utf8.Chr(u, s, n); i := 0;
  WHILE i < n DO Put(s[i], n > 1); INC(i) END
END PutUnicode;

(* polpo: the fd_set of select as 1024 descriptors (32 SETs, the layout of the kernel's array of
  32-bit words); the descriptors are not limited to 0..31 any more *)
PROCEDURE AvailFds(VAR fd: ARRAY OF LONGINT; n, usec: LONGINT): BOOLEAN;
TYPE  TimeVal= RECORD tvsec, tvusec: LONGINT END;
VAR num, i, max: LONGINT; timeout: TimeVal; set: ARRAY FdWords OF SET;
BEGIN
  i := 0; WHILE i < FdWords DO set[i] := {}; INC(i) END;
  max := -1; i := 0;
  WHILE i < n DO
    IF (fd[i] >= 0) & (fd[i] < FdWords * 32) THEN
      INCL(set[fd[i] DIV 32], fd[i] MOD 32); IF fd[i] > max THEN max := fd[i] END
    END;
    INC(i)
  END;
  timeout.tvsec:=0; timeout.tvusec:= usec;    (* don't block at all *)
  num:= Linux0.Select0(max + 1, SYSTEM.ADR(set), 0, 0, SYSTEM.ADR(timeout));
  RETURN num>0;
END AvailFds;

PROCEDURE Ready(fd, usec: LONGINT): BOOLEAN;
VAR one: ARRAY 1 OF LONGINT;
BEGIN one[0] := fd; RETURN AvailFds(one, 1, usec)
END Ready;

PROCEDURE Idle( code: LONGINT);    (* code ignored *)
VAR x: BOOLEAN;
BEGIN
  x:=AvailFds( fds, nfds, 10*1000)
END Idle;

PROCEDURE PollMouseFB;
VAR e: InputEvent;  res, n: LONGINT; b: ARRAY 4 OF CHAR; ev: ARRAY 6 OF LONGINT;
BEGIN
  n:= SIZE(InputEvent);
  IF (Linux0.ARCH = "RISCV64") OR (Linux0.ARCH = "AARCH64") OR (Linux0.ARCH = "AMD64") THEN n:= 24 END;  (* polpo: the timeval of 64-bit Linux has 16 bytes *)
  WHILE Ready(mfd, 0) DO
    IF iemouse THEN
      res:= Linux0.Read0( mfd, SYSTEM.ADR( ev), n);
      SYSTEM.MOVE( SYSTEM.ADR( ev) + n - 8, SYSTEM.ADR( e.type), 8);  (* type, code, value *)
      IF e.type=1H THEN    (* EV_KEY *)
        IF e.value= 1 THEN  (* button press *)
          IF e.code=110H THEN INCL( keyss, 2);    (* left *)
          ELSIF e.code= 112H THEN INCL( keyss, 1); (* middle *)
          ELSIF e.code= 111H THEN INCL( keyss, 0);  (* right *)
          END;
        ELSIF e.value= 0 THEN  (* button release *)
          IF e.code= 110H THEN  EXCL( keyss, 2);  (* left *)
          ELSIF e.code= 112H THEN EXCL( keyss, 1); (* middle *)
          ELSIF e.code= 111H THEN EXCL( keyss, 0);  (* right *)
          END;
        END;
      ELSIF e.type=2H THEN  (* EV_REL *)
        IF e.code=0H THEN  (* relx *)
          INC(mouseX, SHORT(e.value));
        ELSIF e.code= 1H THEN   (* rely *)
          INC(mouseY, SHORT(e.value));
        END;
      END;
    ELSE  (* PS/2 mouse interface *)
      res:= Linux0.Read0( mfd, SYSTEM.ADR( b), 3);
    keyss:=SYSTEM.VAL( SET, LONG( ORD( b[0]) DIV 2 MOD 4 + ORD( b[0])  MOD 2*4));
      INC(mouseX,ORD(b[1])-ORD(b[0]) DIV 16 MOD 2 *256);
      DEC(mouseY, ORD(b[2])-ORD(b[0]) DIV 32 MOD 2 *256);
    END;
  END;
END PollMouseFB;

PROCEDURE ReadChar( VAR ch: CHAR);
BEGIN
  IF Linux0.Read0( kbdfd, SYSTEM.ADR(ch), 1)#1 THEN ch:=0X END;
  IF trace THEN Kernel.WriteHex( ORD( ch), 3) END;
END ReadChar;

PROCEDURE PollTTY;
VAR ch, ch2: CHAR; isUTF: BOOLEAN;
BEGIN
IF Ready(kbdfd, 0) THEN  ReadChar( ch);
  isUTF := ORD(ch) >= 080H;
  IF ( ch= 1BX) & Ready(kbdfd, 0) THEN
    isUTF := FALSE;
    ReadChar( ch);
    IF ( ch= "[") & Ready(kbdfd, 0) THEN
      ReadChar( ch);
      IF ( ch>="A") & (ch<="D") THEN ch:= CHR( ORD(ch)+80H);
      ELSIF Ready(kbdfd, 0) THEN
        ReadChar(ch2);
        IF ch= "[" THEN     (*F1..F5 *)
          CASE ORD( ch2) OF
            65: ch:=0A4X;
          | 66: ch:=0A5X;
          | 67: ch:= 0A6X;
          | 68: ch:= 0A7X;
          | 69: ch:= 0F5X;
          END
        ELSIF ch=CHR(49) THEN  (* F6..F8 *)
          ch:=CHR( 0F6H-55+ORD( ch2));
          ReadChar( ch2);  (* dummy *)
        ELSIF ch=CHR(50) THEN  (* F9, F10, F11, F12 *)
          ch:=CHR( 0F9H-48+ORD( ch2)-ORD( ch2) DIV 50);
          IF ch2=0F9X THEN (* SetColors *) END; (* hack to reset colormap too *)
          ReadChar( ch2);  (* dummy *)
        ELSE
          IF (ch="1")THEN ch:= 0A8X;    (* pos1*)
          ELSIF (ch="2")THEN ch:= 0A0X;  (* insert*)
          ELSIF (ch="3")THEN ch:= 0A1X;  (* del*)
          ELSIF (ch="4")THEN ch:= 0A9X;  (* end*)
          ELSIF (ch="5")THEN ch:= 0A2X;  (* p. up *)
          ELSIF (ch="6")THEN ch:= 0A3X;  (* p. down *)
          END;
        END;
      END;
    END;
  ELSIF ch=0AX THEN ch:= 0DX;
  END;
  IF ch#0X THEN
    Put(ch, isUTF);
    IF trace THEN WriteSH("->", ORD(ch)) END;
  END;
END;
END PollTTY;

(* read n bytes from the X connection *)
PROCEDURE ReadFull(adr, n: LONGINT): BOOLEAN;
VAR res: LONGINT;
BEGIN
  WHILE n > 0 DO
    res := Linux0.Read0(dfd, adr, n);
    IF res <= 0 THEN RETURN FALSE END;
    INC(adr, res); DEC(n, res)
  END;
  RETURN TRUE
END ReadFull;

(* polpo: read the reply to a request into b (32 bytes); events that come first are kept for
   PollX. FALSE: an error came instead *)
PROCEDURE ReadReply(VAR b: ARRAY OF LONGINT): BOOLEAN;
VAR c: LONGINT;
BEGIN
  LOOP
    IF ~ReadFull(SYSTEM.ADR(b[0]), 32) THEN RETURN FALSE END;
    c := Display.ByteOf(b[0], 0);
    IF c = 1 THEN RETURN TRUE ELSIF c = 0 THEN RETURN FALSE END;
    IF npend < LEN(pend) THEN SYSTEM.MOVE(SYSTEM.ADR(b[0]), SYSTEM.ADR(pend[npend]), 32); INC(npend) END
  END
END ReadReply;

PROCEDURE InternAtom(name: ARRAY OF CHAR): LONGINT;
VAR b: ARRAY 16 OF LONGINT; res, n: LONGINT;
BEGIN
  n:=0; WHILE (n < LEN(name)) & (name[n] # 0X) & (n < 48) DO INC(n) END;
  b[0]:=Display.Req(16, 0, 2+(n+3) DIV 4);
  b[1]:= Display.Pair(n, 0);
  SYSTEM.MOVE( SYSTEM.ADR( name[0]), SYSTEM.ADR(b[ 2]), n);
  res:=Linux0.Write0(dfd, SYSTEM.ADR(b),  8+(n+3) DIV 4*4);
  IF ~ReadReply(b) THEN b[2] := 0 END;
  IF trace THEN WriteString(name); WriteSH(" = ", b[2]) END;
  RETURN b[2];
END InternAtom;

PROCEDURE GetProperty( VAR event: Event);
VAR res: LONGINT; b: ARRAY 8 OF LONGINT; data: Chars;
BEGIN
  IF trace THEN
    Kernel.WriteString("GetProperty seq, win, atom, time, state");
    Kernel.WriteHex( event.sequence, 9  );
    Kernel.WriteHex( event.time, 9  );
    Kernel.WriteHex( event.a, 9  );
    Kernel.WriteHex( event.b, 9  );
    Kernel.WriteHex( event.c, 9  ); Kernel.WriteLn;
  END;
  b[0]:=Display.Req(20, 0, 6);    (* GetProperty *)
  b[1]:= Display.wid;
  b[2]:= myProperty;    (* property *)
  b[3]:= 0;  (* any type *)
  b[4]:= 0;  (* offset; *)
  b[5]:= 8192;  (*length;*)
  res:=Linux0.Write0( dfd, SYSTEM.ADR(b), 24);
  clip := NIL;
  IF ReadReply(b) & (b[1]>0) THEN  (* b[1]: data length in words, b[4]: value length *)
    NEW( data, b[1]*4);
    IF ReadFull(SYSTEM.ADR(data^), b[1]*4) & (b[4] > 0) & (b[4] <= b[1]*4) THEN
      NEW( clip, b[4]); SYSTEM.MOVE(SYSTEM.ADR(data^), SYSTEM.ADR(clip^), b[4])
    ELSE WriteString( "selection failed")
    END
  END;
END GetProperty;

PROCEDURE Copy*;
VAR b: ARRAY 4 OF LONGINT; res: LONGINT;
BEGIN
  IF x11 THEN
    b[0]:=Display.Req(22, 0, 4);  (* SetSelectionOwner *)
    b[1]:=Display.wid;
    b[2]:=XAPRIMARY;
    b[3]:=CURRENTTIME;
    res:=Linux0.Write0(dfd, SYSTEM.ADR(b),  16);
  END;
END Copy;

(** polpo: s[0..n-1] becomes the clipboard (Ctrl+C), offered to other programs *)
PROCEDURE SetClipboard*(VAR s: ARRAY OF CHAR; n: LONGINT);
VAR b: ARRAY 4 OF LONGINT; res, i: LONGINT;
BEGIN
  IF n > LEN(s) THEN n := LEN(s) END;
  IF n <= 0 THEN RETURN END;
  NEW(board, n); i := 0; WHILE i < n DO board[i] := s[i]; INC(i) END;
  IF x11 THEN
    b[0]:=Display.Req(22, 0, 4);  (* SetSelectionOwner *)
    b[1]:=Display.wid;
    b[2]:=xaClipboard;
    b[3]:=CURRENTTIME;
    res:=Linux0.Write0(dfd, SYSTEM.ADR(b),  16);
    boardOwned := TRUE
  END
END SetClipboard;

(** polpo: ask for the clipboard of another program (Ctrl+V); it arrives as typed characters.
  FALSE: Oberon has the clipboard itself, or there is no X *)
PROCEDURE RequestClipboard*(): BOOLEAN;
VAR b: ARRAY 6 OF LONGINT; res: LONGINT;
BEGIN
  IF ~x11 OR boardOwned OR (PasteClip = NIL) THEN RETURN FALSE END;
  b[0]:=Display.Req(24, 0, 6);  (* ConvertSelection *)
  b[1]:=Display.wid;
  b[2]:=xaClipboard;
  b[3]:=xaUtf8;
  b[4]:= myProperty;
  b[5]:=CURRENTTIME;
  res:=Linux0.Write0(dfd, SYSTEM.ADR(b),  24);
  RETURN TRUE
END RequestClipboard;

PROCEDURE GetSelectionOwner(): LONGINT;
VAR b: ARRAY 8 OF LONGINT; res: LONGINT;
BEGIN
  b[0]:=Display.Req(23, 0, 2);
  b[1]:=XAPRIMARY;
  res:=Linux0.Write0(dfd, SYSTEM.ADR(b),  8);
  IF ~ReadReply(b) THEN b[2] := 0 END;
  RETURN b[2];
END GetSelectionOwner;

PROCEDURE Paste*;
VAR b: ARRAY 6 OF LONGINT; res: LONGINT;
BEGIN
  IF x11 THEN
    b[0]:=Display.Req(24, 0, 6);  (* ConvertSelection *)
    b[1]:=Display.wid;
    b[2]:=XAPRIMARY;
    b[3]:=XASTRING;
    b[4]:= myProperty;
    b[5]:=CURRENTTIME;
    res:=Linux0.Write0(dfd, SYSTEM.ADR(b),  24);
  END;
END Paste;

PROCEDURE SendSelection(VAR event: Event; data: Chars);
VAR res, prop, n: LONGINT;
    e: ARRAY 11 OF LONGINT;
    p: ARRAY 6 OF LONGINT;
    t: ARRAY 4 OF LONGINT;
BEGIN
  IF data = NIL THEN
    WriteString("SendSelection: no data!");
    RETURN
  END;
  SYSTEM.GET(SYSTEM.ADR(event.ex), prop);  (* the property, a 32-bit field *)
  IF prop = 0 THEN prop := event.d END;  (* obsolete clients: the target as property *)
  e[0]:=  Display.Req(25, 0, 11);  (* SendEvent *)
  e[1]:=  event.b; (*Display.scn.root;*)
  e[2]:=  0;
  e[0+3]:= Display.Bytes(31, 0, 0, 0); (* SelectionNotify *)
  e[1+3]:= event.time;
  e[2+3]:= event.b;  (*requestor *)
  e[3+3]:= event.c;  (* selection *)
  e[4+3]:= event.d;  (* target *)
  IF event.d = xaTargets THEN  (* polpo: the formats offered *)
    e[5+3] := prop;
    t[0] := xaTargets; t[1] := xaUtf8; t[2] := XASTRING;
    p[0]:=Display.Req(18, 0, 6+3);  (* ChangeProperty *)
    p[1]:= event.b; p[2]:= prop; p[3]:= 4 (* ATOM *); p[4]:= Display.Bytes(32, 0, 0, 0); p[5]:= 3;
    res:=Linux0.Write0(dfd, SYSTEM.ADR(p),  6*4);
    res:=Linux0.Write0(dfd, SYSTEM.ADR(t),  3*4);
  ELSIF (event.d = XASTRING) OR (event.d = xaUtf8) THEN
    e[5+3] := prop;
    n := LEN(data^);
    p[0]:=Display.Req(18, 0, 6+(n+3) DIV 4);  (* ChangeProperty *)
    p[1]:= event.b;  (*requestor*)
    p[2]:= prop;  (*property*)
    p[3]:= event.d; (* target*)
    p[4]:= Display.Bytes(8, 0, 0, 0);  (* format (bits) *)
    p[5]:= n;
    res:=Linux0.Write0(dfd, SYSTEM.ADR(p),  6*4);
    res:=Linux0.Write0(dfd, SYSTEM.ADR(data^),  (n+3) DIV 4*4);
  ELSE
    IF trace THEN WriteString("Failed: ") END;
    e[5+3] := None  (*property *)
  END;
  IF trace THEN
    WriteString("SelectionRequest: "); WriteSH( "Time: ",event.time);
    WriteSH( "owner: ",event.a);   WriteSH( "requestor: ",event.b);   WriteSH( "selection: ",event.c);
    WriteSH( "target: ", event.d);  WriteSH( "property: ", event.ex);
  END;
  res:=Linux0.Write0(dfd, SYSTEM.ADR(e),  44);
END SendSelection;

PROCEDURE ReceiveSelection (VAR event: Event);
BEGIN
  IF trace THEN
    WriteString("SelectionNotify: "); WriteSH( "Time: ", event.time);
    WriteSH( "owner: ",event.a);   WriteSH( "requestor: ",event.b);   WriteSH( "selection: ",event.c);
    WriteSH( "target: ", event.d);  WriteSH( "property: ", event.ex);
  END;
  IF ((event.b = XAPRIMARY) OR (event.b = xaClipboard)) & (event.d=myProperty) THEN
    GetProperty(event);
  END
END ReceiveSelection;

PROCEDURE PollX;
VAR
  st: LONGINT; brk, pz: BOOLEAN;
  detail, code, state, sym, grp, h, i, res, w, sw: LONGINT;
  event: Event;
  c: CHAR;
BEGIN
  WHILE (npend > 0) OR Ready(dfd, 0) DO
    IF npend > 0 THEN  (* polpo: events kept by ReadReply first *)
      event := pend[0]; i := 1;
      WHILE i < npend DO pend[i-1] := pend[i]; INC(i) END;
      DEC(npend); res := 32
    ELSE res:=Linux0.Read0(dfd, SYSTEM.ADR(event),  32)
    END;
    IF res # 32 THEN
      WriteString("PollX: short X11 read");
      RETURN
    END;
    IF res=32 THEN
      code:= ORD(event.code) MOD 128;  (* polpo: without the bit of sent events (MOD 32 made ClientMessage 1, MappingNotify a KeyPress) *)
      detail:= ORD( event.detail);
      IF (code >= 2) & (code <= 6) THEN modState := Display.First(event.f) END;
      IF (code >= 4) & (code <= 6) THEN  (* polpo: a window of its own (Display.OpenWindow) or the main one *)
        inWin := (event.b # Display.wid) & Display.ThisWindow(event.b, event.ex, event.ey, winX, winY)
      END;
      IF code=2 THEN    (* KeyPress *)
        state:=Display.First(event.f);
        grp := state DIV 2000H MOD 4; state := state MOD 2000H;
        IF ODD(state DIV 4) THEN DEC(state, 4) END;  (* polpo: Control does not change the symbol *)
        IF ODD(state DIV 80H) THEN state:=2 + state MOD 2;
        ELSIF state MOD 8=2 THEN state:=1;
        ELSIF state MOD 8 =3 THEN state:=2;
        ELSIF ODD(state DIV 10H) & (detail>=4DH) & (detail<=5BH) THEN state:=1;  (* Num-Lock *)
        ELSIF state>=7 THEN state:= state MOD 8;
        END;
        INC(state, grp*2);
        sym:=Display.X11GetSym(detail, state);
        (* polpo: Ctrl+Pause/Break and Ctrl+Alt+C interrupt the running command (trap 13), as Ctrl+C
           in the terminal of loksh does *)
        st := Display.First(event.f);
        brk := ODD(st DIV 4) & ((sym = 0FF13H) OR (sym = 0FF6BH) OR ODD(st DIV 8) & (CAP(CHR(sym MOD 100H)) = "C") & (sym < 100H));
        pz := ODD(st DIV 4) & ODD(st DIV 8) & (CAP(CHR(sym MOD 100H)) = "P") & (sym < 100H);  (* Ctrl+Alt+P: pause *)
        IF trace THEN
          Kernel.WriteString("detail: "); Kernel.WriteHex(detail, 8); Kernel.WriteString(" symbol: "); Kernel.WriteHex( sym, 8);  WriteSH(" state: ", event.f);
        END;
        c:= CHR( sym MOD 100H);
        IF detail=024H THEN c:=0DX;  (* cr (enter) *)
        ELSIF detail= 6FH THEN c:=0C1X;  (* ^ *)
        ELSIF detail= 71H THEN c:=0C4X;  (* <- *)
        ELSIF detail= 74H THEN c:=0C2X;  (* v *)
        ELSIF detail= 72H THEN c:=0C3X;  (* -> *)
        ELSIF (detail=25H) OR (detail=69H) THEN
          INCL( keyState, Control); c:=0X;
          IF mmbe THEN  (* middle mouse button emulation *)
            INCL( keyss, 1);    (* LCtrl middle mouse button emulation *)
          END;
        ELSIF sym=0FE52H THEN c:=5EX;    (* ^ *)
        ELSIF sym=0FE53H THEN c:= 7EX;    (*  ntilde  *)
        ELSIF sym=0FE03H THEN c:= 0X;    (*  Alt Gr  *)
        ELSIF (sym >= 0FE08H) & (sym <= 0FE11H) THEN c:= 0X  (* XKB group keys *)
        ELSIF sym >=0FF00H THEN
          IF sym >= 01000000H THEN
            PutUnicode(sym MOD 01000000H);
            c := 0X  (* already stored to buf, skip single-char path *)
          ELSE
            c:=0X;
            sym:=sym MOD 100H;
            IF sym=063H THEN c:=0A0X;  (* ins *) END;
            IF sym=050H THEN c:=0A8X;  (* home *) END;
            IF sym=055H THEN c:=0A2X;  (* pg-up *) END;
            IF sym=0FFH THEN c:=0A1X;  (* del-key *) END;
            IF sym=057H THEN c:=0A9X;  (* end *) END;
            IF sym=056H THEN c:=0A3X;  (* pg-down *) END;
            IF sym=008H THEN c:=7FX;  (* backspace *) END;
            IF sym=01BH THEN c:=0A5X;  (* Esc *) END;
            IF sym=009H THEN c:= 09X;  (* Tab *) END;
            IF sym DIV 2=0BEH DIV 2 THEN c:=CHR(0A4H+sym MOD 2) END;  (* F1, F2 *)
            IF sym DIV 2=0C0H DIV 2 THEN c:=CHR(0A6H+sym MOD 2) END;  (* F3, F4 *)
            IF (sym>=0C2H) & (sym<=0C9H) THEN c:=CHR(sym-0C2H+0F5H) END;  (* F5..F12 *)
            IF sym=0AFH THEN c:="/" END;
            IF sym=0AAH THEN c:="*" END;
            IF sym=0ADH THEN c:="-" END;
            IF sym=0ABH THEN c:="+" END;
            IF sym=0ACH THEN c:="," END;
            IF sym=09FH THEN c:=0A1X END;  (* del *)
            IF (sym>=0B0H) & (sym<=0B9H) THEN c:=CHR(sym MOD 16 + ORD("0")) END;  (* keypad 0..9 *)
            IF sym=08DH THEN c:=0DX END;  (* enter *)
            IF sym=097H THEN c:=0C1X END;  (* ^ *)
            IF sym=096H THEN c:=0C4X END;  (* <- *)
            IF sym=099H THEN c:=0C2X END;  (* v *)
            IF sym=098H THEN c:=0C3X END;  (* -> *)
          END;

        ELSE
          IF ORD(c) >= 0A0H THEN PutUnicode(ORD(c)); c := 0X END
        END;

        (* polpo: Ctrl+letter gives the control character, Ctrl+C = 03X *)
        IF ODD(Display.First(event.f) DIV 4) & (CAP(c) >= "A") & (CAP(c) <= "Z") THEN c := CHR(ORD(CAP(c)) - 40H) END;
        IF brk THEN Linux0.break := TRUE
        ELSIF pz THEN pauseReq := TRUE
        ELSIF sym=0AFEH THEN Paste;  (* ctrl-v *)
        ELSIF c#0X THEN
          Put(c, FALSE);
        END;
      ELSIF code= 3 THEN  (* KeyRelease *)
        IF (detail=25H) OR (detail=69H) THEN
          EXCL(keyState, Control);
          IF mmbe THEN EXCL( keyss, 1) END; (* LCtrl , RCtrl middle mouse button emulation*)
        END;
      ELSIF code= 4 THEN  (* ButtonPress *)
        IF detail<4 THEN
          IF detail = 1 THEN
            tapKey := 2;
            IF touch & ODD(modState DIV 4) THEN tapKey := 1 ELSIF touch & ODD(modState) THEN tapKey := 0 END;
            INCL(keyss, tapKey)
          ELSE INCL( keyss, 3- detail)
          END;
          IF trace THEN  (* polpo: the button and the modifiers with it (1 Shift, 4 Control, 8 Alt) *)
            Kernel.WriteString("button: "); Kernel.WriteInt(detail, 1); Kernel.WriteString(" state: "); Kernel.WriteHex(modState, 8);
            Kernel.WriteString(" key: "); Kernel.WriteInt(tapKey, 1); Kernel.WriteLn
          END;
          IF detail=2 THEN mmbe:= FALSE END;
        END;
      ELSIF code= 5 THEN
        IF detail<4 THEN  (* ButtonRelease *)
          IF (detail = 1) & (tapKey >= 0) THEN EXCL(keyss, tapKey); tapKey := -1 ELSE EXCL( keyss, 3- detail) END;
        END;
      ELSIF code= 6 THEN  (* MotionNotify, absolute values *)
        mouseX:= event.ex DIV SHORT(Display.Zoom);
        mouseY:= event.ey DIV SHORT(Display.Zoom);
      ELSIF code = 11 THEN  (* KeymapNotify*)
        WriteString("KeymapNotify");
      ELSIF (code = 12) & (event.time # Display.wid) THEN  (* polpo: Expose of a window of its own *)
        Display.ExposeWindow(event.time, Display.First(event.a), Display.Second(event.a), Display.First(event.b), Display.Second(event.b))
      ELSIF code= 12 THEN  (* Expose *)
        w:= Display.First(event.b);
        h:= Display.Second(event.b);
        IF w> Display.Width*Display.Zoom THEN w:= Display.Width*Display.Zoom END;
        IF h> Display.Height*Display.Zoom THEN h:= Display.Height*Display.Zoom END;
        Display.PutImage( Display.First(event.a), Display.Height*Display.Zoom-h-Display.Second(event.a), w , h);
      ELSIF code = 33 THEN  (* polpo: ClientMessage, the close button of a window of its own *)
        Display.ClientMessage(event.time, event.b)
      ELSIF code=15 THEN   (* VisibilityChange *)
      ELSIF code= 28 THEN    (* PropertyNotify *)
      ELSIF code = 29 THEN  (* SelectionClear *)
        IF event.b = xaClipboard THEN boardOwned := FALSE END;
(*        selection:=NIL;  *)
      ELSIF code= 30 THEN  (* SelectionRequest, SendSelection *)
        IF event.c = xaClipboard THEN SendSelection(event, board)
        ELSIF (CopyClip # NIL) & (event.a # event.b) THEN
          CopyClip;
          IF clip # NIL THEN
            SendSelection( event, clip);
            clip:=NIL;
          ELSE
            WriteString("PollX: clip = NIL after CopyClip");
          END
        END;
      ELSIF code= 31 THEN  (* SelectionNotify, ReceiveSelection *)
        IF PasteClip# NIL THEN
          clip:=NIL;
          ReceiveSelection( event);
          IF clip # NIL THEN PasteClip END;
          clip:=NIL;
        END;
      ELSIF code=0 THEN  (* error *)
        IF err<32  THEN
          WriteSH("PollX: Received error no. ", detail);
          WriteSH("PollX: error. ", event.time);
          WriteSH("PollX: opcode. ", event.a);
          INC(err);
        END;
  (*      IF detail=0 THEN Kernel.Shutdown( 1) END; *)
      ELSIF (code = 32) OR (code = 34) THEN  (* ColormapNotify, MappingNotify *)
      ELSE
        WriteSH("Event Error... ", code);
        WriteSH("Event detail... ", detail);
      END;
(*    ELSE
      WriteSH("Res Error... ", res);*)
    END;
(*  ELSE*)
(*    IF Ready(dfd, 0*1000) THEN END;  (* wait... *)*)
  END;
END PollX;

(* ---- Interface ---- *)

  (** Returns the number of keystrokes in the keyboard input buffer. *)
(* polpo: the pause key was read: Oberon.Pause, which may run the desktop until it is read again *)
PROCEDURE CheckPause;
BEGIN
  IF pauseReq & (Pause # NIL) THEN pauseReq := FALSE; Pause END
END CheckPause;

PROCEDURE Available*(): INTEGER;
BEGIN
  IF x11 THEN PollX()
  ELSE PollTTY()
  END;
  IF Linux0.break THEN Linux0.break := FALSE; HALT( 113) END;  (* polpo: an interrupt key was read *)
  CheckPause;
  RETURN SHORT(cb2-cb1);
END Available;

(* GetMouseEvent - Read a mouse event *)

(** Reads the current mouse position x, y and the key state of the mouse buttons
(also called keys). The mouse buttons are numbered from the right to the left as
0, 1, 2 (i.e. 1 is the middle mouse button). For example, when the left and middle
buttons are pressed, keys will be set to {1, 2}. *)

PROCEDURE Mouse*(VAR keys: SET; VAR x, y: INTEGER);
BEGIN
  IF x11 THEN PollX
  ELSE PollMouseFB;
  END;
  IF mouseX>=Display.Width THEN mouseX:=Display.Width-1 END;
  IF mouseX<0 THEN mouseX:=0 END;
  IF mouseY>=Display.Height THEN mouseY:=Display.Height-1 END;
  IF mouseY<0  THEN mouseY:= 0 END;
  IF inWin THEN x := winX; y := winY  (* polpo: below the screen, in a window of its own *)
  ELSE x:= (mouseX ); y:= (Display.Height-1-mouseY)
  END;
  keys:= keyss;
END Mouse;

PROCEDURE^ ReadUTF8*(VAR ch: CHAR; VAR isUTF: BOOLEAN);

(** Read a character from the keyboard buffer. Blocks if no character is available. *)
PROCEDURE Read*( VAR ch: CHAR);
VAR isUTF: BOOLEAN;
BEGIN ReadUTF8(ch, isUTF)
END Read;

PROCEDURE ReadUTF8*(VAR ch: CHAR; VAR isUTF: BOOLEAN);
BEGIN
  WHILE cb2<= cb1 DO
    Idle(0);
    IF x11 THEN PollX()
    ELSE PollTTY()
    END;
    IF Linux0.break THEN Linux0.break := FALSE; HALT( 113) END;
    CheckPause
  END;
  ch:= buf[ cb1 MOD 32];
  isUTF := utf[cb1 MOD 32];
  INC( cb1);
END ReadUTF8;

(** Returns the elapsed number of timer ticks from Oberon startup. *)
PROCEDURE Time*(): LONGINT;
VAR t: LONGINT;
BEGIN
  t := Kernel.GetTimer();
  IF t - lastPoll >= 100 THEN  (* polpo: the interrupt keys reach also loops that only watch the clock *)
    lastPoll := t;
    IF x11 THEN PollX() ELSE PollTTY() END
  END;
  IF Linux0.break THEN Linux0.break := FALSE; HALT( 113) END;
  CheckPause;
  RETURN t (*MOD 80000000H MIPS compiler does not like this...*);
END  Time;

(** Restricts the extent of the mouse coordinates returned by Mouse. *)
PROCEDURE SetMouseLimits*(x, y, w, h: INTEGER);
BEGIN
END SetMouseLimits;

(** Return the state of the shift keys. *)
PROCEDURE KeyState*(VAR keys: SET);
BEGIN
  keys:= {};
  IF ODD(modState) & (tapKey # 0) THEN INCL(keys, SHIFT) END;  (* polpo: not the modifier of a tap *)
  IF ODD(modState DIV 4) & (tapKey # 1) THEN INCL(keys, CTRL) END;
  IF ODD(modState DIV 8) THEN INCL(keys, ALT) END
END KeyState;

(*
PROCEDURE *UnsafeBreak;
VAR note1, note2, note3: ARRAY 32 OF CHAR;
BEGIN
  note1 := "Warning: Interrupting a module";
  note2 := "may invalidate its invariants";
  note3 := "and make it unstable.";
  HALT(24)
END UnsafeBreak;
*)

PROCEDURE SwitchConHandler;
CONST VTRELDISP=5605H;
      VTAUTO=0;
      VTPROCESS=01H;
      VTACKACQ= 02H;
VAR res: LONGINT;
BEGIN
  IF switching THEN RETURN END;
  switching:= TRUE;
  IF onoberon THEN
    WriteString("switching to con");
    nfds:=0;
    Display.SetClip( 0, 0, 0, 0);
    Display.ReleaseScreen;  (* KMS: DRM master *)
    res:=Linux0.IOCtl0( kbdfd, KDSETMODE, 0);   (* text mode =0 *)
    res:=Linux0.IOCtl0( kbdfd, VTRELDISP, VTPROCESS);
    onoberon:=FALSE;
  ELSE
    WriteString("switching back to oberon");
    (* ack switch back, mmap framebuffer, restore framebuffer, grab mouse*)
    res:=Linux0.IOCtl0( kbdfd, KDSETMODE, 1);   (* graphics mode =1 *)
    res:=Linux0.IOCtl0( kbdfd, VTRELDISP, VTACKACQ);
    Display.AcquireScreen;  (* KMS: the buffer on the screen again *)
    Put(0F7X, FALSE);  (* F7, redraw display *)
    Display.ResetClip;
    fds[0]:=kbdfd; fds[1]:=mfd; nfds:=2;
    onoberon:= TRUE;
  END;
  switching:= FALSE;
END SwitchConHandler;

(* Open the first mouse device found by FileDir.Enumerate. *)
PROCEDURE OpenMouse(name: ARRAY OF CHAR; time, date, size: LONGINT; VAR flags: SET);
BEGIN
  IF mfd<=0 THEN
    mfd:=Linux0.Openat0( Linux0.ATFDCWD, SYSTEM.ADR(name), Linux0.ORDonly, 0);
    IF mfd>0 THEN Kernel.WriteString( "Input: using "); Kernel.WriteString( name); Kernel.WriteLn END
  END
END OpenMouse;

(* Framebuffer mouse, after OLR 2017-04-16: OMEVENT if set, else /dev/input/mice (all mice
   and touchpads), else the first /dev/input/by-id/*-event-mouse. *)
PROCEDURE InitMouseFB;
VAR s: ARRAY 64 OF CHAR;
BEGIN
  Kernel.GetConfig("OMEVENT", s);
  IF s="" THEN
    s:="/dev/input/mice";
    mfd:=Linux0.Openat0( Linux0.ATFDCWD, SYSTEM.ADR(s), Linux0.ORDonly, 0);
    iemouse:=FALSE;
    IF mfd<=0 THEN
      mfd:=-1; iemouse:=TRUE;
      s:="/dev/input/by-id/*-event-mouse";
      FileDir.Enumerate(s, {}, OpenMouse)
    END
  ELSE
    mfd:=Linux0.Openat0( Linux0.ATFDCWD, SYSTEM.ADR(s), Linux0.ORDonly, 0);
    iemouse:=s[11]#"m";  (* /dev/input/mouseX|mice *)
  END;
  IF mfd<=0 THEN Kernel.WriteString( "Can't open "); Kernel.WriteString(s); Kernel.WriteLn; Kernel.Shutdown( 1) END;
END InitMouseFB;

PROCEDURE TTYtcSetAttr( VAR io: TermIOs);
CONST TCSETSFLUSH= 540EH;  (* MIPS: 5410H ?? ARM, X86: 5404H*)
VAR err: LONGINT;
BEGIN
  err:= Linux0.IOCtl0( kbdfd, Linux0.TCSETSF, SYSTEM.ADR( io));
  IF err#0 THEN WriteSH("Input.tcsetattr:", err) END;
END TTYtcSetAttr;

PROCEDURE TTYtcGetAttr( VAR io: TermIOs);
CONST TCGETS= 540DH;  (* MIPS: 540DH??; ARM, X86: 5401H *)
VAR err: LONGINT;
BEGIN
  err:= Linux0.IOCtl0( kbdfd, Linux0.TCGETS, SYSTEM.ADR( io));
  IF err#0 THEN WriteSH("Input.tcgetattr:", err) END;
END TTYtcGetAttr;

(* polpo: the console in raw mode: no line buffering and echo, one character at a time; all: also
   no signals, flow control, CR translation and output processing. PowerPC numbers the flags
   differently and keeps c_cc from offset 16 (ccc[k-1] is c_cc[k]) *)
PROCEDURE RawTerm(VAR t: TermIOs; all: BOOLEAN);
VAR icanon, echo, isig, iexten, ixon, icrnl, opost, vmin, vtime: LONGINT;
BEGIN
  echo := 8H; icrnl := 100H; opost := 1H;
  IF Linux0.ARCH = "PPC" THEN icanon := 100H; isig := 80H; iexten := 400H; ixon := 200H; vmin := 4; vtime := 6
  ELSE icanon := 2H; isig := 1H; iexten := 8000H; ixon := 400H; vmin := Linux0.VMIN; vtime := 5
  END;
  IF all THEN
    t.clflags := t.clflags - SYSTEM.VAL(SET, icanon + echo + isig + iexten);
    t.ciflags := t.ciflags - SYSTEM.VAL(SET, ixon + icrnl);
    t.coflags := t.coflags - SYSTEM.VAL(SET, opost)
  ELSE t.clflags := t.clflags - SYSTEM.VAL(SET, icanon + echo)
  END;
  t.ccc[vmin] := 1X; t.ccc[vtime] := 0X
END RawTerm;

PROCEDURE InitKbdFB;
CONST
  VTGETMODE=5601H;
  VTSETMODE=5602H;
  KDGETMODE=4B3BH;
  KDSKBMODE= 4B45H;
TYPE   mode= RECORD mode, waitv: CHAR;
          relsig, acqsig: INTEGER;
          frsig: INTEGER
        END;
VAR kbdtermios: TermIOs; m: mode; res: LONGINT;
BEGIN
  onoberon:=TRUE;
  kbdfd:=Linux0.Openat0( Linux0.ATFDCWD, SYSTEM.ADR("/dev/tty"), Linux0.ORDWR, 0);
  IF kbdfd<0 THEN
    WriteErr("Can't open /dev/tty");
    Kernel.Shutdown(1)
  END;
  res:=Linux0.IOCtl0( kbdfd, KDSETMODE, 1);   (* graphics mode =1 *)
  TTYtcGetAttr( oldtermios);
  kbdtermios:=oldtermios;
  RawTerm(kbdtermios, FALSE);
  TTYtcSetAttr( kbdtermios);
  res:=Linux0.IOCtl0( kbdfd, VTGETMODE, SYSTEM.ADR( m));
  IF res#0 THEN WriteSH("Display.InitKbd: res= ", res) END;
(* console switching *)
  res:=Linux0.IOCtl0( kbdfd, KDSKBMODE, 3);  (* 0 raw , 1 xlate, 2 mediaraw, 3 unicode *)
  IF res#0 THEN WriteString("Display.InitKbdFB failed to set mode") END;
  m.mode:=1X;  (* was 1; VT_AUTO=0, VT_PROCESS=1; VT_ACKACQ=2 *)
  m.acqsig:= Linux0.SIGUSR1;
  m.relsig:= Linux0.SIGUSR2;
  res:= Linux0.IOCtl0( kbdfd, VTSETMODE, SYSTEM.ADR( m));
  res:= Linux0.SetSignal( Linux0.SIGUSR1, SwitchConHandler);
  res:= Linux0.SetSignal( Linux0.SIGUSR2, SwitchConHandler);
END InitKbdFB;

PROCEDURE CloseFB;
VAR res: LONGINT;
BEGIN
  res:=Linux0.IOCtl0( kbdfd, KDSETMODE, 0);    (* text mode *)
  TTYtcSetAttr( oldtermios);
  res:= Linux0.Close0( kbdfd);
  res:= Linux0.Close0( mfd);
END CloseFB;

PROCEDURE Init;
VAR v: ARRAY 32 OF CHAR; S: Texts0.Scanner;
BEGIN
  keywarn:= FALSE; err:= 0; mmbe:= FALSE; switching:= FALSE;
  Oberon0.OpenScanner(S, "System.Touch"); touch := (S.class = Texts0.Name) & (S.s = "Yes"); tapKey := -1;
  Kernel.GetConfig("TERM", v);
  x11:=v#"linux";
  Kernel.Idle:=Idle;
  IF x11 THEN
    myProperty:=-1;
    dfd:=Display.InitX11();
    RequireSelectable(dfd);
    fds[0]:=dfd; nfds:=1;
    myProperty:=InternAtom("OberonProperty");
    xaClipboard:=InternAtom("CLIPBOARD"); xaTargets:=InternAtom("TARGETS"); xaUtf8:=InternAtom("UTF8_STRING");
  ELSE
    dfd:=Display.InitFB();
    InitMouseFB;
    InitKbdFB;
    Kernel.InstallTermHandler( CloseFB);  (* before the checks: the console is in graphics mode *)
    RequireSelectable(kbdfd); RequireSelectable(mfd);
    fds[0]:=kbdfd; fds[1]:=mfd; nfds:=2;
  END;
END Init;

BEGIN
  trace:=Kernel.trace="Input";
  CopyClip:=NIL; PasteClip:=NIL; inWin:=FALSE;
  Init;
END Input.

(** Remarks:

1. Keyboard character codes correspond to the ASCII character set.
Some other important codes are:

  F1, SETUP  0A4X
  F2, NEUTRALISE  0A5X
  F3, SCRL  0A6X  (used in Draw)
  F4, NOSCRL  0A7X  (used in Draw)
  UP ARROW  0C1X
  RIGHT ARROW  0C3X
  DOWN ARROW  0C2X
  LEFT ARROW  0C4X
  INSERT  0A0X

2. On some platforms, SetMouseLimits may not influence the physical movement
of the mouse cursor itself, only the magnitude of the coordinates returned by Mouse.
*)
