library TidyTagPhone;

{ Total Commander file system plugin: an Android phone over Wi-Fi through TidyTag Companion
  (protocol: https://github.com/tristan202/TidyTag/blob/main/docs/phone-protocol.md). The root
  lists the paired phones plus "Add phone..."; below a phone is its shared storage. }

{$mode objfpc}{$H+}

uses
  Windows, Classes, SysUtils, IniFiles, PhoneClient, WfxPlugin;

const
  RootName = 'TidyTag Phone';
  AddPhone = 'Add phone...';
  NoDateHigh = $FFFFFFFF; // TC: no date for this entry
  NoDateLow = $FFFFFFFE;
  UnixEpochMs = 11644473600000; // 1601-01-01 to 1970-01-01
  BlockSize = 1048576;

type
  TFindEntry = record
    Name: UnicodeString;
    Dir: Boolean;
    Size, MTime: Int64; // MTime < 0: no date
  end;

  TFind = class
    Entries: array of TFindEntry;
    Index: Integer;
  end;

var
  Lock: TRTLCriticalSection;
  Phones: TStringList; // name -> TPhone, connections kept for the session
  PluginNr: Integer;
  ProgressW: TProgressProcW;
  LogW: TLogProcW;
  RequestW: TRequestProcW;
  ToldUnreachable: Boolean = False;

{ ---- helpers ---- }

procedure LogLine(MsgType: Integer; const S: string);
begin
  if Assigned(LogW) then LogW(PluginNr, MsgType, PWideChar(UTF8Decode(S)));
end;

procedure Tell(const S: string);
begin
  if Assigned(RequestW) then RequestW(PluginNr, RT_MsgOK, RootName, PWideChar(UTF8Decode(S)), nil, 0);
end;

function Ask(const Text: string; out Answer: string): Boolean;
var
  Buf: array[0..259] of WideChar;
begin
  Buf[0] := #0;
  Result := Assigned(RequestW) and RequestW(PluginNr, RT_Other, RootName, PWideChar(UTF8Decode(Text)), @Buf[0], Length(Buf));
  Answer := Trim(UTF8Encode(UnicodeString(PWideChar(@Buf[0]))));
end;

function IsPaired(const Name: string): Boolean;
var
  N: string;
begin
  for N in PairedPhoneNames do
    if SameText(N, Name) then Exit(True);
  Result := False;
end;

{ Names the user gave phones in TC: [Aliases] <phone's own name>=<shown name>, in the plugin's ini.
  shortcut: keyed by the phone's own name, so renaming the phone in Android drops the alias; key by id if that bites }
function ShownName(const Real: string): string;
var
  Ini: TIniFile;
begin
  Ini := TIniFile.Create(PhoneSettingsFile);
  try
    Result := Ini.ReadString('Aliases', Real, Real);
  finally
    Ini.Free;
  end;
end;

function RealName(const Shown: string): string;
var
  N: string;
begin
  for N in PairedPhoneNames do
    if SameText(ShownName(N), Shown) then Exit(N);
  Result := Shown;
end;

{ Renames a phone in the root; only the plugin's own ini changes. }
function RenamePhone(const OldShown, NewShown: string): Integer;
var
  Real, N: string;
  Ini: TIniFile;
begin
  Real := RealName(OldShown);
  if (OldShown = AddPhone) or not IsPaired(Real) then Exit(FS_FILE_NOTFOUND);
  if (NewShown = '') or SameText(NewShown, AddPhone) then Exit(FS_FILE_EXISTS);
  for N in PairedPhoneNames do
    if not SameText(N, Real) and SameText(ShownName(N), NewShown) then Exit(FS_FILE_EXISTS);
  Ini := TIniFile.Create(PhoneSettingsFile);
  try
    if NewShown = Real then Ini.DeleteKey('Aliases', Real)
    else Ini.WriteString('Aliases', Real, NewShown);
  finally
    Ini.Free;
  end;
  Result := FS_FILE_OK;
end;

{ '\Pixel\Music\a.mp3' -> 'Pixel', 'Music/a.mp3'. False for the root. The phone name that comes
  back is the phone's own name, also when TC shows it under an alias. }
function SplitPath(const TcPath: UnicodeString; out PhoneName, Rel: string): Boolean;
var
  S: string;
  I: Integer;
begin
  S := UTF8Encode(TcPath);
  while (S <> '') and (S[1] = '\') do Delete(S, 1, 1);
  while (S <> '') and (S[Length(S)] = '\') do Delete(S, Length(S), 1);
  I := Pos('\', S);
  if I = 0 then
  begin
    PhoneName := S;
    Rel := '';
  end
  else
  begin
    PhoneName := Copy(S, 1, I - 1);
    Rel := StringReplace(Copy(S, I + 1, MaxInt), '\', '/', [rfReplaceAll]);
  end;
  Result := PhoneName <> '';
  if Result and (PhoneName <> AddPhone) then PhoneName := RealName(PhoneName);
end;

procedure DropPhone(const Name: string);
var
  I: Integer;
begin
  I := Phones.IndexOf(Name);
  if I >= 0 then Phones.Delete(I);
end;

procedure Unreachable(const Name, Why: string);
begin
  DropPhone(Name); // found again by broadcast next time
  LogLine(MSGTYPE_IMPORTANTERROR, Name + ': ' + Why);
  if not ToldUnreachable then
  begin
    ToldUnreachable := True;
    Tell('Cannot reach "' + Name + '". Start TidyTag Companion on the phone and check that it is on the same Wi-Fi as this PC.');
  end;
  SetLastError(ERROR_NOT_READY);
end;

{ The phone's connection, or nil (already told) when it is not paired or not reachable. }
function PhoneFor(const Name: string): TPhone;
var
  I: Integer;
begin
  I := Phones.IndexOf(Name);
  if I >= 0 then Exit(TPhone(Phones.Objects[I]));
  Result := PhoneByName(Name);
  if Result = nil then Unreachable(Name, 'not reachable')
  else Phones.AddObject(Name, Result);
end;

function MsToFileTime(Ms: Int64): TFileTime;
var
  V: Int64;
begin
  V := (Ms + UnixEpochMs) * 10000;
  Result.dwLowDateTime := DWORD(V);
  Result.dwHighDateTime := DWORD(V shr 32);
end;

procedure Fill(const E: TFindEntry; out D: TWin32FindDataW);
begin
  FillChar(D, SizeOf(D), 0);
  if E.Dir then D.dwFileAttributes := FILE_ATTRIBUTE_DIRECTORY
  else D.dwFileAttributes := FILE_ATTRIBUTE_NORMAL;
  D.nFileSizeLow := DWORD(E.Size);
  D.nFileSizeHigh := DWORD(E.Size shr 32);
  if E.MTime < 0 then
  begin
    D.ftLastWriteTime.dwHighDateTime := NoDateHigh;
    D.ftLastWriteTime.dwLowDateTime := NoDateLow;
  end
  else D.ftLastWriteTime := MsToFileTime(E.MTime);
  StrPLCopy(D.cFileName, E.Name, High(D.cFileName));
end;

procedure AddEntry(F: TFind; const Name: string; Dir: Boolean; Size, MTime: Int64);
var
  N: Integer;
begin
  N := Length(F.Entries);
  SetLength(F.Entries, N + 1);
  F.Entries[N].Name := UTF8Decode(Name);
  F.Entries[N].Dir := Dir;
  F.Entries[N].Size := Size;
  F.Entries[N].MTime := MTime;
end;

{ Root: phones are listed as files (not folders) that open as links, so a Delete in the root
  only forgets the phone; as a folder TC would delete everything on it first. }
function ListRoot: TFind;
var
  N: string;
begin
  Result := TFind.Create;
  AddEntry(Result, AddPhone, False, 0, -1);
  for N in PairedPhoneNames do AddEntry(Result, ShownName(N), False, 0, -1);
end;

function ListPhone(const Name, Rel: string): TFind;
var
  P: TPhone;
  L: TPhoneEntries;
  E: TPhoneEntry;
begin
  Result := nil;
  P := PhoneFor(Name);
  if P = nil then Exit;
  try
    L := P.List(Rel);
  except
    on X: EPhoneError do
    begin
      Unreachable(Name, X.Message);
      Exit;
    end;
  end;
  Result := TFind.Create;
  for E in L do AddEntry(Result, E.Name, E.IsDir, E.Size, E.MTime);
end;

function DoAddPhone(RemoteName: PWideChar): Integer; // RemoteName: TC's MAX_PATH buffer
var
  Found: TPhoneInfos;
  Pick: TPhoneInfo;
  Text, Answer, Token: string;
  I, N: Integer;
begin
  Result := FS_EXEC_ERROR;
  Found := DiscoverPhones;
  if Length(Found) = 0 then
  begin
    Tell('No phone found. Start TidyTag Companion on the phone and check that it is on the same Wi-Fi as this PC.');
    Exit;
  end;
  Pick := Found[0];
  if Length(Found) > 1 then
  begin
    Text := 'Several phones answered. Type the number of the one to add:';
    for I := 0 to High(Found) do
      Text := Text + LineEnding + IntToStr(I + 1) + ': ' + Found[I].Name + ' (' + Found[I].Host + ')';
    if not Ask(Text, Answer) then Exit(FS_EXEC_OK);
    N := StrToIntDef(Answer, 0);
    if (N < 1) or (N > Length(Found)) then Exit;
    Pick := Found[N - 1];
  end;
  if not Ask('Type the pairing code shown in TidyTag Companion on "' + Pick.Name + '":', Answer) then
    Exit(FS_EXEC_OK);
  try
    if not PairPhone(Pick, Answer, Token) then
    begin
      Tell('Wrong code, or pairing is closed. Open TidyTag Companion on the phone and try again.');
      Exit;
    end;
  except
    on X: EPhoneError do
    begin
      Tell(X.Message);
      Exit;
    end;
  end;
  SavePairedPhone(Pick, Token);
  DropPhone(Pick.Name);
  StrPLCopy(RemoteName, UTF8Decode('\' + ShownName(Pick.Name) + '\'), MAX_PATH - 1);
  Result := FS_EXEC_SYMLINK;
end;

{ ---- exports ---- }

function FsInitW(Nr: Integer; Progress: TProgressProcW; Log: TLogProcW; Request: TRequestProcW): Integer; stdcall;
var
  S: string;
begin
  PluginNr := Nr;
  ProgressW := Progress;
  LogW := Log;
  RequestW := Request;
  PairAppName := 'Total Commander'; // the phone lists this pairing as "Total Commander (<PC>)"
  S := SysUtils.GetEnvironmentVariable('TIDYTAGPHONE_INI'); // the tests' own ini
  if S <> '' then PhoneSettingsFile := S;
  if PhoneSettingsFile = '' then // never TidyTag's own settings
    PhoneSettingsFile := ExtractFilePath(GetModuleName(HInstance)) + 'tidytagphone.ini';
  S := SysUtils.GetEnvironmentVariable('TIDYTAGPHONE_DISCOVERY_PORT');
  if S <> '' then PhoneDiscoveryPort := StrToIntDef(S, PhoneDiscoveryPort);
  Result := 0;
end;

function FsInit(Nr: Integer; Progress: TProgressProc; Log: TLogProc; Request: TRequestProc): Integer; stdcall;
begin
  // TC 64-bit always uses the W functions; this only satisfies the required export
  Result := FsInitW(Nr, nil, nil, nil);
end;

procedure FsSetDefaultParams(Dps: PFsDefaultParamStruct); stdcall;
var
  S: RawByteString;
begin
  // shortcut: DefaultIniName is ANSI; a wincmd.ini path with non-ANSI letters would break, upgrade if seen
  if Dps = nil then Exit;
  S := StrPas(Dps^.DefaultIniName);
  SetCodePage(S, GetACP, False); // the bytes are in Windows' ANSI code page, not this DLL's UTF-8
  PhoneSettingsFile := ExtractFilePath(UTF8Encode(UnicodeString(S))) + 'tidytagphone.ini';
end;

procedure FsGetDefRootName(DefRootName: PAnsiChar; MaxLen: Integer); stdcall;
begin
  StrPLCopy(DefRootName, RootName, MaxLen - 1);
end;

function FsFindFirstW(Path: PWideChar; var FindData: TWin32FindDataW): THandle; stdcall;
var
  Name, Rel: string;
  F: TFind;
begin
  Result := INVALID_HANDLE_VALUE;
  EnterCriticalSection(Lock);
  try
    try
      if SplitPath(Path, Name, Rel) then F := ListPhone(Name, Rel) else F := ListRoot;
      if F = nil then Exit;
      if Length(F.Entries) = 0 then
      begin
        F.Free;
        SetLastError(ERROR_NO_MORE_FILES);
        Exit;
      end;
      Fill(F.Entries[0], FindData);
      F.Index := 1;
      Result := THandle(PtrUInt(F));
    except
      on X: Exception do
      begin
        LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
        SetLastError(ERROR_NOT_READY);
      end;
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

function FsFindNextW(Hdl: THandle; var FindData: TWin32FindDataW): BOOL; stdcall;
var
  F: TFind;
begin
  F := TFind(PtrUInt(Hdl));
  Result := (F <> nil) and (F.Index < Length(F.Entries));
  if not Result then Exit;
  Fill(F.Entries[F.Index], FindData);
  Inc(F.Index);
end;

function FsFindClose(Hdl: THandle): Integer; stdcall;
begin
  TFind(PtrUInt(Hdl)).Free;
  Result := 0;
end;

procedure ToAnsi(const W: TWin32FindDataW; out A: TWin32FindDataA);
begin
  FillChar(A, SizeOf(A), 0);
  A.dwFileAttributes := W.dwFileAttributes;
  A.ftLastWriteTime := W.ftLastWriteTime;
  A.nFileSizeHigh := W.nFileSizeHigh;
  A.nFileSizeLow := W.nFileSizeLow;
  StrPLCopy(A.cFileName, AnsiString(UnicodeString(W.cFileName)), High(A.cFileName));
end;

function FsFindFirst(Path: PAnsiChar; var FindData: TWin32FindDataA): THandle; stdcall;
var
  W: TWin32FindDataW;
begin
  Result := FsFindFirstW(PWideChar(UnicodeString(AnsiString(Path))), W);
  if Result <> INVALID_HANDLE_VALUE then ToAnsi(W, FindData);
end;

function FsFindNext(Hdl: THandle; var FindData: TWin32FindDataA): BOOL; stdcall;
var
  W: TWin32FindDataW;
begin
  Result := FsFindNextW(Hdl, W);
  if Result then ToAnsi(W, FindData);
end;

function FsExecuteFileW(MainWin: HWND; RemoteName, Verb: PWideChar): Integer; stdcall;
var
  Name, Rel: string;
  Buf: PWideChar;
begin
  Result := FS_EXEC_YOURSELF; // files on the phone: TC downloads and opens them itself
  EnterCriticalSection(Lock);
  try
    try
      if not SplitPath(RemoteName, Name, Rel) or (Rel <> '') then Exit;
      if not SameText(UnicodeString(Verb), 'open') then Exit(FS_EXEC_OK);
      Buf := RemoteName; // TC's buffer holds MAX_PATH characters
      if Name = AddPhone then Exit(DoAddPhone(Buf));
      StrPLCopy(Buf, UTF8Decode('\' + ShownName(Name) + '\'), MAX_PATH - 1);
      Result := FS_EXEC_SYMLINK;
    except
      on X: Exception do
      begin
        LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
        Result := FS_EXEC_ERROR;
      end;
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

function FsDeleteFileW(RemoteName: PWideChar): BOOL; stdcall;
var
  Name, Rel: string;
  P: TPhone;
begin
  Result := False;
  EnterCriticalSection(Lock);
  try
    try
      if not SplitPath(RemoteName, Name, Rel) then Exit;
      if Rel = '' then
      begin
        // a phone in the root: forget the pairing, the phone itself is not touched
        if (Name = AddPhone) or not IsPaired(Name) then Exit;
        DropPhone(Name);
        RenamePhone(ShownName(Name), Name); // drop its alias too
        ForgetPhone(Name);
        Exit(True);
      end;
      P := PhoneFor(Name);
      if P = nil then Exit;
      P.Delete(Rel);
      Result := True;
    except
      on X: Exception do
        if Pos('/v1/delete', X.Message) > 0 then // an app from before the endpoint answers 404 on its path
          Tell('Update TidyTag Companion on the phone: this version cannot delete files.')
        else LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

{ A file on a phone: P and Rel, or False for the root and for phones that cannot be reached. }
function PhoneFile(Path: PWideChar; out P: TPhone; out Rel: string): Boolean;
var
  Name: string;
begin
  P := nil;
  Result := SplitPath(Path, Name, Rel) and (Rel <> '');
  if Result then P := PhoneFor(Name);
  Result := Result and (P <> nil);
end;

function ProgressAbort(Src, Dst: PWideChar; Done, Total: Int64): Boolean;
var
  Pct: Integer;
begin
  if Total > 0 then Pct := Done * 100 div Total else Pct := 100;
  Result := Assigned(ProgressW) and (ProgressW(PluginNr, Src, Dst, Pct) <> 0);
end;

function FileTimeToMs(const T: TFileTime): Int64;
begin
  Result := (Int64(T.dwHighDateTime) shl 32 or T.dwLowDateTime) div 10000 - UnixEpochMs;
end;

function FsGetFileW(RemoteName, LocalName: PWideChar; CopyFlags: Integer; RemoteInfo: PRemoteInfo): Integer; stdcall;
var
  P: TPhone;
  Rel: string;
  E: TPhoneEntry;
  F: TFileStream;
  B: TBytes;
  Done: Int64;
  T: TFileTime;
  Local: UnicodeString;
  Ok: Boolean;
begin
  EnterCriticalSection(Lock);
  try
    Result := FS_FILE_READERROR;
    Local := LocalName;
    if CopyFlags and FS_COPYFLAGS_RESUME <> 0 then Exit(FS_FILE_NOTSUPPORTED);
    if (CopyFlags and FS_COPYFLAGS_OVERWRITE = 0) and FileExists(UTF8Encode(Local)) then Exit(FS_FILE_EXISTS);
    try
      if not PhoneFile(RemoteName, P, Rel) then Exit;
      if not P.Stat(Rel, E) then Exit(FS_FILE_NOTFOUND);
      if E.IsDir then Exit(FS_FILE_NOTSUPPORTED);
      Ok := False;
      F := TFileStream.Create(UTF8Encode(Local), fmCreate);
      try
        Done := 0;
        if ProgressAbort(RemoteName, LocalName, 0, E.Size) then Exit(FS_FILE_USERABORT);
        while Done < E.Size do
        begin
          B := P.Read(Rel, Done, BlockSize);
          if Length(B) = 0 then Exit; // the file got shorter on the phone
          F.WriteBuffer(B[0], Length(B));
          Inc(Done, Length(B));
          if ProgressAbort(RemoteName, LocalName, Done, E.Size) then Exit(FS_FILE_USERABORT);
        end;
        T := MsToFileTime(E.MTime);
        SetFileTime(F.Handle, nil, nil, @T);
        Ok := True;
      finally
        F.Free;
        if not Ok then SysUtils.DeleteFile(UTF8Encode(Local)); // never leave a half file
      end;
      if CopyFlags and FS_COPYFLAGS_MOVE <> 0 then P.Delete(Rel);
      Result := FS_FILE_OK;
    except
      on X: EPhoneError do
      begin
        LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
        Result := FS_FILE_READERROR;
      end;
      on X: Exception do
      begin
        LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
        Result := FS_FILE_WRITEERROR;
      end;
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

{ Upload into <name>.tidytag-tmp, then replace the target: a cancelled or dropped upload leaves
  the target as it was, and the app removes the temporary file at the next listing. }
function FsPutFileW(LocalName, RemoteName: PWideChar; CopyFlags: Integer): Integer; stdcall;
var
  P: TPhone;
  Rel, Tmp: string;
  E: TPhoneEntry;
  F: TFileStream;
  B: TBytes;
  Done, Size: Int64;
  N: Integer;
  T: TFileTime;
  Local: UnicodeString;
begin
  EnterCriticalSection(Lock);
  try
    Result := FS_FILE_WRITEERROR;
    Local := LocalName;
    if CopyFlags and FS_COPYFLAGS_RESUME <> 0 then Exit(FS_FILE_NOTSUPPORTED);
    try
      if not PhoneFile(RemoteName, P, Rel) then Exit;
      if P.Stat(Rel, E) then
      begin
        if E.IsDir then Exit;
        if CopyFlags and FS_COPYFLAGS_OVERWRITE = 0 then Exit(FS_FILE_EXISTS);
      end;
      try
        F := TFileStream.Create(UTF8Encode(Local), fmOpenRead or fmShareDenyWrite);
      except
        Exit(FS_FILE_READERROR);
      end;
      try
        Size := F.Size;
        Tmp := Rel + '.tidytag-tmp';
        P.CreateFile(Tmp);
        SetLength(B, BlockSize);
        Done := 0;
        if ProgressAbort(LocalName, RemoteName, 0, Size) then Exit(FS_FILE_USERABORT);
        while Done < Size do
        begin
          N := F.Read(B[0], BlockSize);
          if N <= 0 then Exit(FS_FILE_READERROR);
          P.Write(Tmp, Done, Copy(B, 0, N));
          Inc(Done, N);
          if ProgressAbort(LocalName, RemoteName, Done, Size) then Exit(FS_FILE_USERABORT);
        end;
        if GetFileTime(F.Handle, nil, nil, @T) then P.SetMTime(Tmp, FileTimeToMs(T));
      finally
        F.Free;
      end;
      P.Rename(Tmp, Rel, True);
      if CopyFlags and FS_COPYFLAGS_MOVE <> 0 then SysUtils.DeleteFile(UTF8Encode(Local));
      Result := FS_FILE_OK;
    except
      on X: Exception do
      begin
        LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
        Result := FS_FILE_WRITEERROR;
      end;
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

function FsMkDirW(Path: PWideChar): BOOL; stdcall;
var
  P: TPhone;
  Rel: string;
begin
  Result := False;
  EnterCriticalSection(Lock);
  try
    try
      if not PhoneFile(Path, P, Rel) then Exit;
      P.MakeDir(Rel);
      Result := True;
    except
      on X: Exception do LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

function FsRemoveDirW(RemoteName: PWideChar): BOOL; stdcall;
var
  P: TPhone;
  Rel: string;
begin
  Result := False;
  EnterCriticalSection(Lock);
  try
    try
      if not PhoneFile(RemoteName, P, Rel) then Exit;
      P.RemoveDir(Rel); // the phone refuses a folder that is not empty
      Result := True;
    except
      on X: Exception do LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

{ Rename/move within one phone, or copy on the phone itself (the bytes never cross Wi-Fi). }
function FsRenMovFileW(OldName, NewName: PWideChar; Move, OverWrite: BOOL; RemoteInfo: PRemoteInfo): Integer; stdcall;
var
  P, Q: TPhone;
  A, B, Tmp: string;
  E, X: TPhoneEntry;
  OldPhone, NewPhone: string;
begin
  EnterCriticalSection(Lock);
  try
    Result := FS_FILE_WRITEERROR;
    try
      if SplitPath(OldName, OldPhone, A) and SplitPath(NewName, NewPhone, B) and (A = '') and (B = '') then
      begin
        // a phone in the root: Shift+F6 gives it another name in TC
        if not Move then Exit(FS_FILE_NOTSUPPORTED);
        Exit(RenamePhone(ShownName(OldPhone), Trim(Copy(UTF8Encode(UnicodeString(NewName)), 2, MaxInt))));
      end;
      if not PhoneFile(OldName, P, A) or not PhoneFile(NewName, Q, B) then Exit(FS_FILE_NOTSUPPORTED);
      if P <> Q then Exit(FS_FILE_NOTSUPPORTED); // between two phones: TC copies through the PC
      if not P.Stat(A, E) then Exit(FS_FILE_NOTFOUND);
      // a case-only rename is the same file, not an existing target
      if not OverWrite and not SameText(A, B) and P.Stat(B, X) then Exit(FS_FILE_EXISTS);
      ProgressAbort(OldName, NewName, 0, 1);
      if Move then P.Rename(A, B, OverWrite)
      else
      begin
        Tmp := B + '.tidytag-tmp';
        P.CreateFile(Tmp);
        P.CopyRange(A, 0, E.Size, Tmp, 0);
        P.SetMTime(Tmp, E.MTime);
        P.Rename(Tmp, B, True);
      end;
      ProgressAbort(OldName, NewName, 1, 1);
      Result := FS_FILE_OK;
    except
      on X: Exception do LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

function FsSetTimeW(RemoteName: PWideChar; CreationTime, LastAccessTime, LastWriteTime: PFileTime): BOOL; stdcall;
var
  P: TPhone;
  Rel: string;
begin
  Result := False;
  EnterCriticalSection(Lock);
  try
    try
      if not PhoneFile(RemoteName, P, Rel) then Exit;
      if LastWriteTime <> nil then P.SetMTime(Rel, FileTimeToMs(LastWriteTime^));
      Result := True;
    except
      on X: Exception do LogLine(MSGTYPE_IMPORTANTERROR, X.Message);
    end;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

exports
  FsInit, FsInitW, FsSetDefaultParams, FsGetDefRootName,
  FsFindFirst, FsFindNext, FsFindFirstW, FsFindNextW, FsFindClose,
  FsExecuteFileW, FsDeleteFileW, FsGetFileW, FsPutFileW, FsMkDirW, FsRemoveDirW,
  FsRenMovFileW, FsSetTimeW;

begin
  // string is UTF-8 in this DLL, as in TidyTag (LazUTF8); phoneclient and the ini expect that
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  InitCriticalSection(Lock);
  Phones := TStringList.Create;
  Phones.OwnsObjects := True;
  Phones.CaseSensitive := False;
end.
