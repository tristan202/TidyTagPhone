program tcplugintest;

{ Checks bin\TidyTagPhone.wfx64 (the Total Commander plugin) against the companion's desktop
  jar serving a scratch folder. Loads the DLL and calls its Fs* exports like TC does.
  Usage: tcplugintest <work folder> <companion-desktop.jar> [<java.exe>] }

{$mode objfpc}{$H+}
{$codepage utf8}

uses
  Windows, Classes, SysUtils, Process, PhoneClient;

const
  Port = 47230;
  DiscoveryPort = 47231;
  FS_FILE_OK = 0;
  FS_FILE_EXISTS = 1;
  FS_FILE_NOTFOUND = 2;
  FS_FILE_USERABORT = 5;
  FS_EXEC_OK = 0;
  FS_EXEC_SYMLINK = -2;
  FS_COPYFLAGS_OVERWRITE = 1;
  FS_COPYFLAGS_MOVE = 4;
  RT_Other = 0;

type
  TProgressProcW = function(PluginNr: Integer; SourceName, TargetName: PWideChar; PercentDone: Integer): Integer; stdcall;
  TLogProcW = procedure(PluginNr, MsgType: Integer; LogString: PWideChar); stdcall;
  TRequestProcW = function(PluginNr, RequestType: Integer; CustomTitle, CustomText, ReturnedText: PWideChar;
    MaxLen: Integer): BOOL; stdcall;
  TFsInitW = function(PluginNr: Integer; Progress: TProgressProcW; Log: TLogProcW; Request: TRequestProcW): Integer; stdcall;
  TFsFindFirstW = function(Path: PWideChar; var FindData: TWin32FindDataW): THandle; stdcall;
  TFsFindNextW = function(Hdl: THandle; var FindData: TWin32FindDataW): BOOL; stdcall;
  TFsFindClose = function(Hdl: THandle): Integer; stdcall;
  TFsExecuteFileW = function(MainWin: HWND; RemoteName, Verb: PWideChar): Integer; stdcall;
  TFsDeleteFileW = function(RemoteName: PWideChar): BOOL; stdcall;
  TFsGetFileW = function(RemoteName, LocalName: PWideChar; CopyFlags: Integer; RemoteInfo: Pointer): Integer; stdcall;
  TFsPutFileW = function(LocalName, RemoteName: PWideChar; CopyFlags: Integer): Integer; stdcall;
  TFsMkDirW = function(Path: PWideChar): BOOL; stdcall;
  TFsRemoveDirW = function(RemoteName: PWideChar): BOOL; stdcall;
  TFsRenMovFileW = function(OldName, NewName: PWideChar; Move, OverWrite: BOOL; RemoteInfo: Pointer): Integer; stdcall;
  TFsSetTimeW = function(RemoteName: PWideChar; CreationTime, LastAccessTime, LastWriteTime: PFileTime): BOOL; stdcall;

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  Work, Jar, Java: string;
  Server: TProcess = nil;
  Lib: HMODULE;
  FsInitW: TFsInitW;
  FsFindFirstW: TFsFindFirstW;
  FsFindNextW: TFsFindNextW;
  FsFindClose: TFsFindClose;
  FsExecuteFileW: TFsExecuteFileW;
  FsDeleteFileW: TFsDeleteFileW;
  FsGetFileW: TFsGetFileW;
  FsPutFileW: TFsPutFileW;
  FsMkDirW: TFsMkDirW;
  FsRemoveDirW: TFsRemoveDirW;
  FsRenMovFileW: TFsRenMovFileW;
  FsSetTimeW: TFsSetTimeW;
  Messages: Integer = 0;
  AbortAfter: Integer = 0; // the progress callback cancels on this call (0 = never)
  ProgressCalls: Integer = 0;

procedure Check(Ok: Boolean; const What: string);
begin
  Inc(Checks);
  if Ok then WriteLn('   ok   ', What)
  else
  begin
    Inc(Failures);
    WriteLn('   FEJL ', What);
  end;
end;

function Progress(PluginNr: Integer; SourceName, TargetName: PWideChar; PercentDone: Integer): Integer; stdcall;
begin
  Inc(ProgressCalls);
  if (AbortAfter > 0) and (ProgressCalls >= AbortAfter) then Result := 1 else Result := 0;
end;

procedure Log(PluginNr, MsgType: Integer; LogString: PWideChar); stdcall;
begin
  WriteLn('   log  ', UTF8Encode(UnicodeString(LogString)));
end;

function Request(PluginNr, RequestType: Integer; CustomTitle, CustomText, ReturnedText: PWideChar;
  MaxLen: Integer): BOOL; stdcall;
var
  S: UnicodeString;
begin
  Result := True;
  if RequestType = RT_Other then
  begin
    S := '123456';
    StrPLCopy(ReturnedText, S, MaxLen - 1);
  end
  else Inc(Messages);
end;

procedure StartServer;
begin
  Server := TProcess.Create(nil);
  Server.Executable := Java;
  Server.Parameters.AddStrings(['-jar', Jar, '--root', Work + 'root', '--port', IntToStr(Port),
    '--token', 'x', '--code', '123456', '--name', 'Testphone', '--id', 'tc-test',
    '--discovery', IntToStr(DiscoveryPort)]);
  Server.Options := [poNoConsole];
  Server.Execute;
  Sleep(2500);
end;

procedure StopServer;
begin
  if Server = nil then Exit;
  Server.Terminate(0);
  Server.WaitOnExit;
  FreeAndNil(Server);
end;

function Listing(const Path: UnicodeString): TStringList;
var
  H: THandle;
  D: TWin32FindDataW;
  S: string;
begin
  Result := TStringList.Create;
  H := FsFindFirstW(PWideChar(Path), D);
  if H = INVALID_HANDLE_VALUE then Exit;
  repeat
    S := UTF8Encode(UnicodeString(D.cFileName));
    if D.dwFileAttributes and FILE_ATTRIBUTE_DIRECTORY <> 0 then S := S + '/';
    Result.Values[S] := IntToStr(Int64(D.nFileSizeHigh) shl 32 or D.nFileSizeLow);
  until not FsFindNextW(H, D);
  FsFindClose(H);
end;

function Has(const Path: UnicodeString; const Name: string): Boolean;
var
  L: TStringList;
begin
  L := Listing(Path);
  try
    Result := L.IndexOfName(Name) >= 0;
  finally
    L.Free;
  end;
end;

procedure WriteBytes(const Name: string; Size: Integer; Seed: Integer = 0);
var
  F: TFileStream;
  B: TBytes;
  I: Integer;
begin
  ForceDirectories(ExtractFilePath(Name));
  SetLength(B, Size);
  for I := 0 to Size - 1 do B[I] := Byte((I + Seed) mod 251);
  F := TFileStream.Create(Name, fmCreate);
  try
    if Size > 0 then F.WriteBuffer(B[0], Size);
  finally
    F.Free;
  end;
end;

function Bytes(const Name: string): TBytes;
var
  F: TFileStream;
begin
  F := TFileStream.Create(Name, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

function SameBytes(const A, B: string): Boolean;
var
  X, Y: TBytes;
begin
  if not (FileExists(A) and FileExists(B)) then Exit(False);
  X := Bytes(A);
  Y := Bytes(B);
  Result := (Length(X) = Length(Y)) and ((Length(X) = 0) or CompareMem(@X[0], @Y[0], Length(X)));
end;

{ The phone lists pairings by this name, so it says which program paired }
procedure TestPairName;
begin
  WriteLn('== pair name');
  Check(PairName('LAPTOP') = 'TidyTag (LAPTOP)', 'TidyTag pairs as TidyTag (PC)');
  Check(PairName('') = 'TidyTag', 'no computer name');
  PairAppName := 'Total Commander';
  Check(PairName('LAPTOP') = 'Total Commander (LAPTOP)', 'the plugin pairs as Total Commander (PC)');
  PairAppName := 'TidyTag';
end;

procedure TestRootAndPairing;
var
  Name: array[0..MAX_PATH - 1] of WideChar;
  R: Integer;
  L: TStringList;
begin
  WriteLn('== root and pairing');
  Check(Has('\', 'Add phone...') and not Has('\', 'Testphone'), 'empty root shows only Add phone...');
  StrPLCopy(Name, UnicodeString('\Add phone...'), MAX_PATH - 1);
  R := FsExecuteFileW(0, Name, 'open');
  Check((R = FS_EXEC_SYMLINK) and (UnicodeString(Name) = '\Testphone\'), 'pairing opens the new phone');
  Check(Has('\', 'Testphone'), 'paired phone in the root');
  StrPLCopy(Name, UnicodeString('\Testphone'), MAX_PATH - 1);
  R := FsExecuteFileW(0, Name, 'open');
  Check((R = FS_EXEC_SYMLINK) and (UnicodeString(Name) = '\Testphone\'), 'opening a phone enters it');
  L := Listing('\Testphone\');
  try
    Check((L.Values['Music/'] <> '') and (L.Values['top.bin'] = '1234'), 'phone root lists folders and sizes');
  finally
    L.Free;
  end;
  Check(Has('\Testphone\Music', 'a.mp3'), 'subfolder without trailing backslash');
end;

const
  Odd = 'Æble & pære #1+2 Ω.txt'; // Ω is outside the ANSI code page

function U(const S: string): UnicodeString;
begin
  Result := UTF8Decode(S);
end;

{ Last-write time in UTC from Windows for a local file. }
function LocalTime(const Name: string): Int64;
var
  A: TWin32FileAttributeData;
begin
  Result := -1;
  if GetFileAttributesExW(PWideChar(U(Name)), GetFileExInfoStandard, @A) then
    Result := Int64(A.ftLastWriteTime.dwHighDateTime) shl 32 or A.ftLastWriteTime.dwLowDateTime;
end;

{ Last-write time of Name as the plugin lists it in Dir. }
function ListedTime(const Dir, Name: string): Int64;
var
  H: THandle;
  D: TWin32FindDataW;
begin
  Result := -1;
  H := FsFindFirstW(PWideChar(U(Dir)), D);
  if H = INVALID_HANDLE_VALUE then Exit;
  repeat
    if UnicodeString(D.cFileName) = U(Name) then
      Result := Int64(D.ftLastWriteTime.dwHighDateTime) shl 32 or D.ftLastWriteTime.dwLowDateTime;
  until not FsFindNextW(H, D);
  FsFindClose(H);
end;

function Near(A, B: Int64): Boolean; // within 2 s
begin
  Result := (A > 0) and (B > 0) and (Abs(A - B) <= 20000000);
end;

const
  Jan2020 = Int64(132223104000000000); // 2020-01-01 00:00 UTC as a FILETIME

function FT(V: Int64): TFileTime;
begin
  Result.dwLowDateTime := DWORD(V);
  Result.dwHighDateTime := DWORD(V shr 32);
end;

procedure SetLocalTime2020(const Name: string);
var
  H: THandle;
  T: TFileTime;
begin
  T := FT(Jan2020);
  H := CreateFileW(PWideChar(U(Name)), FILE_WRITE_ATTRIBUTES, 0, nil, OPEN_EXISTING, 0, 0);
  SetFileTime(H, nil, nil, @T);
  CloseHandle(H);
end;

function Put(const Local, Remote: string; Flags: Integer): Integer;
begin
  ProgressCalls := 0;
  Result := FsPutFileW(PWideChar(U(Local)), PWideChar(U(Remote)), Flags);
end;

function Get(const Remote, Local: string; Flags: Integer): Integer;
begin
  ProgressCalls := 0;
  Result := FsGetFileW(PWideChar(U(Remote)), PWideChar(U(Local)), Flags, nil);
end;

const
  TSizes: array[0..1] of Integer = (0, 1048577); // empty, and one byte past a block

procedure TestTransfer;
var
  Loc, Down, Up, N: string;
  Size: Integer;
  T: Int64;
begin
  WriteLn('== transfer');
  Loc := Work + 'local\';
  Down := Work + 'down\';
  Up := Work + 'root\Up\';
  ForceDirectories(Loc);
  ForceDirectories(Down);
  ForceDirectories(Up);
  for Size in TSizes do
  begin
    N := 's' + IntToStr(Size) + '.bin';
    WriteBytes(Loc + 's.bin', Size, 3);
    Check(Put(Loc + 's.bin', '\Testphone\Up\' + N, 0) = FS_FILE_OK, Format('upload %d bytes', [Size]));
    Check(SameBytes(Loc + 's.bin', Up + N), Format('uploaded %d bytes identical', [Size]));
    Check(Get('\Testphone\Up\' + N, Down + 's.bin', FS_COPYFLAGS_OVERWRITE) = FS_FILE_OK, Format('download %d bytes', [Size]));
    Check(SameBytes(Down + 's.bin', Up + N), Format('downloaded %d bytes identical', [Size]));
  end;

  WriteBytes(Loc + Odd, 3000, 1);
  SetLocalTime2020(Loc + Odd);
  Check(Put(Loc + Odd, '\Testphone\Up\' + Odd, 0) = FS_FILE_OK, 'upload a name with æøå & # +');
  Check(SameBytes(Loc + Odd, Up + Odd), 'odd name uploaded identical');
  Check(Near(LocalTime(Up + Odd), Jan2020), 'upload keeps the date');
  T := ListedTime('\Testphone\Up', Odd);
  Check(Near(T, Jan2020), 'listing shows the phone file date');
  Check(Get('\Testphone\Up\' + Odd, Down + Odd, 0) = FS_FILE_OK, 'download the odd name');
  Check(SameBytes(Down + Odd, Up + Odd) and Near(LocalTime(Down + Odd), Jan2020), 'downloaded identical with the date');
  Check(Get('\Testphone\Up\' + Odd, Down + Odd, 0) = FS_FILE_EXISTS, 'download over a local file asks first');
  Check(Get('\Testphone\Up\missing.txt', Down + 'missing.txt', 0) = FS_FILE_NOTFOUND, 'download of a missing file');

  WriteBytes(Loc + 'new.txt', 500, 7);
  Check(Put(Loc + 'new.txt', '\Testphone\Up\' + Odd, 0) = FS_FILE_EXISTS, 'upload over a file asks first');
  Check(SameBytes(Loc + Odd, Up + Odd), 'and leaves it untouched');

  WriteBytes(Loc + 'big.bin', 3 * 1048576, 9);
  AbortAfter := 2;
  Check(Put(Loc + 'big.bin', '\Testphone\Up\' + Odd, FS_COPYFLAGS_OVERWRITE) = FS_FILE_USERABORT, 'cancelled upload');
  AbortAfter := 0;
  Check(SameBytes(Loc + Odd, Up + Odd), 'cancelled upload leaves the target untouched');
  Check(Put(Loc + 'new.txt', '\Testphone\Up\' + Odd, FS_COPYFLAGS_OVERWRITE) = FS_FILE_OK, 'upload with overwrite');
  Check(SameBytes(Loc + 'new.txt', Up + Odd), 'overwrite replaces the target');

  WriteBytes(Up + 'big.bin', 3 * 1048576, 5);
  AbortAfter := 2;
  Check(Get('\Testphone\Up\big.bin', Down + 'big.bin', 0) = FS_FILE_USERABORT, 'cancelled download');
  AbortAfter := 0;
  Check(not FileExists(Down + 'big.bin'), 'cancelled download leaves no local file');

  Check(Put(Loc + 'new.txt', '\Testphone\Up\moved.txt', FS_COPYFLAGS_MOVE) = FS_FILE_OK, 'upload as move');
  Check(not FileExists(Loc + 'new.txt') and FileExists(Up + 'moved.txt'), 'move upload deletes the local file');
  Check(Get('\Testphone\Up\moved.txt', Down + 'moved.txt', FS_COPYFLAGS_MOVE) = FS_FILE_OK, 'download as move');
  Check(FileExists(Down + 'moved.txt') and not FileExists(Up + 'moved.txt'), 'move download deletes the phone file');
end;

procedure TestFolders;
var
  T: TFileTime;
begin
  WriteLn('== folders, rename, delete, time');
  Check(FsMkDirW('\Testphone\new\sub') and DirectoryExists(Work + 'root\new\sub'), 'mkdir with parents');
  WriteBytes(Work + 'root\new\a.txt', 10, 0);
  WriteBytes(Work + 'root\new\b.txt', 20, 0);
  Check(FsRenMovFileW('\Testphone\new\a.txt', '\Testphone\new\b.txt', True, False, nil) = FS_FILE_EXISTS,
    'rename onto an existing file asks first');
  Check(FsRenMovFileW('\Testphone\new\a.txt', '\Testphone\new\sub\c.txt', True, False, nil) = FS_FILE_OK,
    'move within the phone');
  Check(not FileExists(Work + 'root\new\a.txt') and FileExists(Work + 'root\new\sub\c.txt'), 'moved');
  Check(FsRenMovFileW('\Testphone\new\b.txt', '\Testphone\new\sub\d.txt', False, False, nil) = FS_FILE_OK,
    'copy within the phone');
  Check(SameBytes(Work + 'root\new\b.txt', Work + 'root\new\sub\d.txt'), 'copied identical');
  T := FT(Jan2020);
  Check(FsSetTimeW('\Testphone\new\b.txt', nil, nil, @T) and Near(LocalTime(Work + 'root\new\b.txt'), Jan2020), 'set time');
  Check(FsDeleteFileW('\Testphone\new\b.txt') and not FileExists(Work + 'root\new\b.txt'), 'delete a file');
  Check(not FsRemoveDirW('\Testphone\new\sub') and DirectoryExists(Work + 'root\new\sub'), 'rmdir refuses a full folder');
  Check(FsDeleteFileW('\Testphone\new\sub\c.txt') and FsDeleteFileW('\Testphone\new\sub\d.txt'), 'delete the rest');
  Check(FsRemoveDirW('\Testphone\new\sub') and not DirectoryExists(Work + 'root\new\sub'), 'rmdir an empty folder');
end;

procedure TestRenamePhone;
begin
  WriteLn('== rename a phone');
  Check(FsRenMovFileW('\Testphone', PWideChar(U('\Min Pixel æ')), True, False, nil) = FS_FILE_OK, 'rename in the root');
  Check(Has('\', 'Min Pixel æ') and not Has('\', 'Testphone'), 'root shows the new name only');
  Check(Has(U('\Min Pixel æ\'), 'top.bin'), 'the renamed phone opens');
  Check(FsRenMovFileW(PWideChar(U('\Min Pixel æ')), '\Add phone...', True, False, nil) = FS_FILE_EXISTS,
    'cannot take the name of Add phone...');
  Check(FsRenMovFileW(PWideChar(U('\Min Pixel æ')), '\Testphone', True, False, nil) = FS_FILE_OK, 'rename back');
  Check(Has('\', 'Testphone') and not Has('\', 'Min Pixel æ'), 'root shows the phone''s own name again');
end;

procedure TestForget;
begin
  WriteLn('== forget');
  Check(FsDeleteFileW('\Testphone'), 'delete in the root forgets the phone');
  Check(not Has('\', 'Testphone') and FileExists(Work + 'root\top.bin'), 'phone gone from root, files untouched');
end;

procedure TestUnreachable;
var
  T: QWord;
  H: THandle;
  D: TWin32FindDataW;
begin
  WriteLn('== unreachable');
  StopServer;
  T := GetTickCount64;
  H := FsFindFirstW('\Testphone\', D);
  Check(H = INVALID_HANDLE_VALUE, 'listing a stopped phone fails');
  Check(GetTickCount64 - T < 10000, 'and fails within 10 s');
  Check(Messages >= 1, 'the user is told to start the app');
end;

procedure Load(const Dll: string);
  function P(const N: string): Pointer;
  begin
    Result := GetProcAddress(Lib, PChar(N));
    if Result = nil then
    begin
      WriteLn('missing export ', N);
      Halt(1);
    end;
  end;
begin
  Lib := LoadLibrary(PChar(Dll));
  if Lib = 0 then
  begin
    WriteLn('cannot load ', Dll);
    Halt(1);
  end;
  Pointer(FsInitW) := P('FsInitW');
  Pointer(FsFindFirstW) := P('FsFindFirstW');
  Pointer(FsFindNextW) := P('FsFindNextW');
  Pointer(FsFindClose) := P('FsFindClose');
  Pointer(FsExecuteFileW) := P('FsExecuteFileW');
  Pointer(FsDeleteFileW) := P('FsDeleteFileW');
  Pointer(FsGetFileW) := P('FsGetFileW');
  Pointer(FsPutFileW) := P('FsPutFileW');
  Pointer(FsMkDirW) := P('FsMkDirW');
  Pointer(FsRemoveDirW) := P('FsRemoveDirW');
  Pointer(FsRenMovFileW) := P('FsRenMovFileW');
  Pointer(FsSetTimeW) := P('FsSetTimeW');
  P('FsInit');
  P('FsFindFirst');
  P('FsFindNext');
  P('FsGetDefRootName');
  P('FsSetDefaultParams');
end;

begin
  if ParamCount < 2 then
  begin
    WriteLn('tcplugintest <work folder> <companion-desktop.jar> [<java.exe>]');
    Halt(2);
  end;
  SetMultiByteConversionCodePage(CP_UTF8); // string is UTF-8 here, as in TidyTag (LazUTF8)
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  Work := IncludeTrailingPathDelimiter(ParamStr(1));
  Jar := ParamStr(2);
  if ParamCount >= 3 then Java := ParamStr(3) else Java := 'java';
  DeleteFile(Work + 'tidytagphone.ini');
  ForceDirectories(Work + 'root\Music');
  WriteBytes(Work + 'root\top.bin', 1234);
  WriteBytes(Work + 'root\Music\a.mp3', 5000);
  SetEnvironmentVariable('TIDYTAGPHONE_INI', PChar(Work + 'tidytagphone.ini')); // never TC's real ini
  SetEnvironmentVariable('TIDYTAGPHONE_DISCOVERY_PORT', PChar(IntToStr(DiscoveryPort)));
  Load(ExtractFilePath(ParamStr(0)) + 'TidyTagPhone.wfx64');
  FsInitW(1, @Progress, @Log, @Request);
  StartServer;
  try
    TestPairName;
    TestRootAndPairing; // the code changes after a pairing: pair once
    TestTransfer;
    TestFolders;
    TestRenamePhone;
    TestUnreachable;
    TestForget;
  finally
    StopServer;
  end;
  WriteLn(Format('%d tjek, %d fejl', [Checks, Failures]));
  if Failures > 0 then Halt(1);
  WriteLn('ALLE TESTS OK');
end.
