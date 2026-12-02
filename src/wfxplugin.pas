unit WfxPlugin;

{ The parts of Total Commander's file system plugin interface (fsplugin.h) this plugin uses. }

{$mode objfpc}{$H+}

interface

uses
  Windows;

const
  FS_FILE_OK = 0;
  FS_FILE_EXISTS = 1;
  FS_FILE_NOTFOUND = 2;
  FS_FILE_READERROR = 3;
  FS_FILE_WRITEERROR = 4;
  FS_FILE_USERABORT = 5;
  FS_FILE_NOTSUPPORTED = 6;

  FS_EXEC_OK = 0;
  FS_EXEC_ERROR = 1;
  FS_EXEC_YOURSELF = -1;
  FS_EXEC_SYMLINK = -2;

  FS_COPYFLAGS_OVERWRITE = 1;
  FS_COPYFLAGS_RESUME = 2;
  FS_COPYFLAGS_MOVE = 4;

  RT_Other = 0;
  RT_MsgOK = 8;

  MSGTYPE_CONNECT = 1;
  MSGTYPE_DETAILS = 3;
  MSGTYPE_IMPORTANTERROR = 6;

type
  TProgressProc = function(PluginNr: Integer; SourceName, TargetName: PAnsiChar; PercentDone: Integer): Integer; stdcall;
  TLogProc = procedure(PluginNr, MsgType: Integer; LogString: PAnsiChar); stdcall;
  TRequestProc = function(PluginNr, RequestType: Integer; CustomTitle, CustomText, ReturnedText: PAnsiChar;
    MaxLen: Integer): BOOL; stdcall;
  TProgressProcW = function(PluginNr: Integer; SourceName, TargetName: PWideChar; PercentDone: Integer): Integer; stdcall;
  TLogProcW = procedure(PluginNr, MsgType: Integer; LogString: PWideChar); stdcall;
  TRequestProcW = function(PluginNr, RequestType: Integer; CustomTitle, CustomText, ReturnedText: PWideChar;
    MaxLen: Integer): BOOL; stdcall;

  TFsDefaultParamStruct = record
    Size: Integer;
    PluginInterfaceVersionLow, PluginInterfaceVersionHi: DWORD;
    DefaultIniName: array[0..MAX_PATH - 1] of AnsiChar;
  end;
  PFsDefaultParamStruct = ^TFsDefaultParamStruct;

  TRemoteInfo = record
    SizeLow, SizeHigh: DWORD;
    LastWriteTime: TFileTime;
    Attr: Integer;
  end;
  PRemoteInfo = ^TRemoteInfo;

implementation

end.
