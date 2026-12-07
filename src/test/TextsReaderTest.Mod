MODULE TextsReaderTest;  (** loksh TextsReaderTest.Run: readers, scanners and finders of Texts0 opened inside a text,
  at its end and beyond it *)

IMPORT Texts0, Objects0, Out;

VAR checks, failed: LONGINT;

PROCEDURE Check(what: ARRAY OF CHAR; ok: BOOLEAN);
BEGIN
  INC(checks);
  IF ~ok THEN INC(failed); Out.String("FAIL "); Out.String(what); Out.Ln END
END Check;

(* the text "abc", in two pieces *)
PROCEDURE Make(): Texts0.Text;
VAR T: Texts0.Text; W: Texts0.Writer;
BEGIN
  NEW(T); Texts0.Open(T, ""); Texts0.OpenWriter(W);
  Texts0.WriteString(W, "ab"); Texts0.Append(T, W.buf);
  Texts0.Write(W, "c"); Texts0.Append(T, W.buf);
  RETURN T
END Make;

(* the character a new reader at pos reads first, 0X at the end *)
PROCEDURE At(T: Texts0.Text; pos: LONGINT; VAR eot: BOOLEAN): CHAR;
VAR R: Texts0.Reader; ch: CHAR;
BEGIN
  Texts0.OpenReader(R, T, pos); Texts0.Read(R, ch); eot := R.eot;
  IF eot THEN ch := 0X END;
  RETURN ch
END At;

PROCEDURE Run*;
VAR T: Texts0.Text; R: Texts0.Reader; S: Texts0.Scanner; F: Texts0.Finder; obj: Objects0.Object;
  ch: CHAR; eot: BOOLEAN; n: LONGINT;
BEGIN
  checks := 0; failed := 0;
  T := Make();
  Check("3 characters", T.len = 3);
  Check("a at 0", (At(T, 0, eot) = "a") & ~eot);
  Check("c at 2", (At(T, 2, eot) = "c") & ~eot);
  Check("the end at 3", (At(T, 3, eot) = 0X) & eot);
  Check("the end at 4", (At(T, 4, eot) = 0X) & eot);
  Check("the end at 5 (read b before)", (At(T, 5, eot) = 0X) & eot);
  Check("the end at 1000", (At(T, 1000, eot) = 0X) & eot);
  Texts0.OpenReader(R, T, 7); n := 0; Texts0.Read(R, ch);
  WHILE ~R.eot & (n < 10) DO INC(n); Texts0.Read(R, ch) END;
  Check("nothing to read beyond the end", n = 0);
  Texts0.OpenScanner(S, T, 6); Texts0.Scan(S);
  Check("a scanner beyond the end scans nothing", S.eot & (S.class = Texts0.Inval));
  Texts0.OpenScanner(S, T, 0); Texts0.Scan(S);
  Check("a scanner at 0 scans abc", (S.class = Texts0.Name) & (S.s = "abc"));
  Texts0.OpenFinder(F, T, 9); Texts0.FindObj(F, obj);
  Check("a finder beyond the end finds nothing", obj = NIL);
  Out.String("TextsReaderTest: "); Out.Int(checks, 0); Out.String(" checks, "); Out.Int(failed, 0);
  Out.String(" failed"); Out.Ln
END Run;

END TextsReaderTest.
