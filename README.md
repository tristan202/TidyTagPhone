# TidyTag Phone for Total Commander

A file system plugin for [Total Commander](https://www.ghisler.com/) that reaches the files on an
Android phone over Wi-Fi. You don't need a USB cable, developer mode, ADB or extra drivers.

On the phone it uses **TidyTag Companion**, the free Android app that also connects
[TidyTag](https://github.com/tristan202/TidyTag) to the phone. TidyTag Companion is a small server
that serves the phone's shared storage on your local network.

## Requirements

- Total Commander, 64-bit.
- An Android phone with Android 11 or newer, on the same Wi-Fi as the PC.
- TidyTag Companion **2.0.2 or newer**. Get `TidyTag-Companion-<version>.apk` from the
  [TidyTag releases](https://github.com/tristan202/TidyTag/releases). Older versions cannot delete
  files.

## Install

1. On the phone, install TidyTag Companion and open it.
2. Give the app access to the files when it asks.
3. Switch the app on. The dot turns green ("Ready").
4. Download `TidyTagPhone-<version>.zip` from this repository's
   [releases](https://github.com/tristan202/TidyTagPhone/releases).
5. Open the zip in Total Commander and accept the install.

## Use

The plugin appears in Total Commander under **Network Neighborhood** as **TidyTag Phone**.

| What | How |
|---|---|
| Pair a phone | Open **Add phone...** and type the six-digit code from the app. Keep the phone's screen on meanwhile. You land in the phone's storage. |
| Open a phone | Double-click it in the plugin's root. |
| Copy and move | F5 and F6, both ways between the PC and the phone. Copies within the phone are done by the phone itself, so the data never crosses Wi-Fi. |
| Rename | Shift+F6. |
| Create folders | F7. |
| Delete | F8. Deleting is permanent; files do not go to Android's trash. |
| Rename a phone | Shift+F6 on the phone in the plugin's root. The name is only used in Total Commander. |
| Forget a phone | F8 on the phone in the plugin's root. Only the pairing is removed. Nothing on the phone is touched. |

In the app's list of paired PCs, the pairing appears as "Total Commander (<PC name>)". Remove it
there to lock the PC out.

### Good to know

- **Uploads are safe.** An upload is written to a temporary file next to the target first. The
  target is only replaced when the upload is complete. A cancelled or dropped upload leaves the
  old file as it was, and the app removes the temporary file later.
- **File dates are kept** in both directions.
- **Where the settings are:** Pairings and phone names are kept in `tidytagphone.ini`, next to
  Total Commander's `wincmd.ini`.
- **The phone is not found:** Check that the app is switched on and that the phone is on the same
  network as the PC, then try again. If Windows asks whether Total Commander may use the network,
  allow it on private networks.
- **Security:** The connection is plain HTTP on the local network. It is protected by the pairing
  token, but it is not encrypted. Use it on your own Wi-Fi.

## Building

You need [Free Pascal](https://www.freepascal.org/) 3.2.2 for x86_64-win64, for example from a
Lazarus install. Run:

```powershell
.\build.ps1 -Version 1.0.0
```

This builds three files in `bin\`:

- `TidyTagPhone.wfx64`
- the install zip `TidyTagPhone-1.0.0.zip`
- the test program `tcplugintest.exe`

If `fpc.exe` is not in `C:\lazarus\fpc\3.2.2\bin\x86_64-win64\`, pass its path with `-Fpc`.

## Tests

`tests\tcplugintest.lpr` loads the plugin DLL and calls its Total Commander functions. It runs
against `companion-desktop.jar`, the TidyTag Companion server for the desktop, which serves a
scratch folder like a phone. Build the jar in the TidyTag repository with JDK 17:

```powershell
companion\gradlew.bat -p companion :core:desktopJar
```

Then run:

```powershell
bin\tcplugintest.exe C:\Temp\tc <path to companion-desktop.jar> [<path to java.exe>]
```

The test covers:

- pairing and listing
- uploads and downloads: empty files, the 1 MB block border, names with æøå and Ω, file dates,
  overwrite, cancelling and moving
- folders, renaming and copying on the phone, and deleting
- renaming and forgetting phones
- a phone that cannot be reached

The test only touches the scratch folder.

## Files

| File | Contents |
|---|---|
| `src/TidyTagPhone.lpr` | The plugin: Total Commander's Fs* functions |
| `src/wfxplugin.pas` | The parts of Total Commander's plugin interface (`fsplugin.h`) the plugin uses |
| `src/phoneclient.pas` | TidyTag Companion protocol client, copied from TidyTag 1.x |
| `pluginst.inf` | Install information for Total Commander |

The protocol is described in TidyTag's
[docs/phone-protocol.md](https://github.com/tristan202/TidyTag/blob/main/docs/phone-protocol.md).

## License

GPL-3.0, like TidyTag. See [LICENSE](LICENSE).
