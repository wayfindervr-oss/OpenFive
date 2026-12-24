# OpenFive

OpenFive is an unofficial, free engine that plays the **story mode of Grand Theft Auto V** in virtual reality on a
standalone **Meta Quest 3**, using **your own copy of the game**. It works the way OpenMW and OpenRW do. This
repository holds only our code and build scripts. Your PC converts your installed game into data the headset can
read, builds the app, signs it with your own key and installs it on your headset.

There is no download of the game, the converted data or a ready-made app here. There never will be.

> **Version 0.1 is an early preview.** Free roam works. Many missions do, and many don't yet. Read
> [KNOWN_ISSUES.md](KNOWN_ISSUES.md) before you spend a day building it.

---

## How this works, and the legal side

* **Your own copy.** You need a legitimate, installed PC copy of GTA V (see below). Everything the app shows and plays
  comes from your files, converted on your PC.
* **No Rockstar data in this repository.** No game files, models, textures, text, audio, scripts, encryption keys or
  converted data. The converter reads your install read-only and writes its output into a work folder on your PC.
* **Keys stay on your PC.** GTA V's archives are encrypted. To read your own copy, the build reads the decryption keys
  from **your own running game** by matching publicly documented fingerprints. Nothing is written to the game,
  nothing is injected and nothing is uploaded. The keys are kept in your work folder only.
* **Story mode only.** OpenFive never connects to GTA Online, Rockstar's services or BattlEye, and must not be used
  with them.
* **Personal use.** The converted data and the app you build contain material from your copy of the game. Keep them on
  your own PC and headset. Don't share packs, APKs that contain them, or key files.
* **Not affiliated.** OpenFive is not affiliated with or endorsed by Rockstar Games or Take-Two Interactive. Grand
  Theft Auto and related marks are trademarks of Take-Two Interactive Software, Inc.
* The code is MIT-licensed ([LICENSE](LICENSE)). Third-party code and its licences are listed in [NOTICE.md](NOTICE.md)
  and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

## What you need

| | |
|---|---|
| **Game** | **Grand Theft Auto V Legacy** (not GTA V Enhanced), installed from **Steam**, at the supported build **1.0.3889.0**. It must be able to start story mode once. The wizard checks your game files by hash and stops on any other build. Epic and Rockstar Games Launcher copies are not supported yet. |
| **PC** | **Windows 10 or 11, 64-bit.** 32 GB RAM minimum (64 GB recommended), 8 or more CPU threads, a GPU with Vulkan 1.3. |
| **PC disk** | Plan for **about 550 GB free**, as Windows shows it, on one NTFS drive (an SSD helps a lot). About 480 GB stays used after the build: tools, converted data and packs. Your GTA V install is only read and is not counted. By default the wizard picks your largest drive that isn't C:. |
| **Time** | **About 12 to 16 hours** of unattended conversion on a fast 16-thread PC, plus about 1 hour of your own steps. Slower PCs take longer. The build can be stopped and resumed. |
| **Headset** | **Meta Quest 3, 256 GB or 512 GB.** The installed data is about 96 GB, so you need **at least 105 GB free** on the headset. The 128 GB Quest 3 and the Quest 3S are not supported. |
| **Developer mode** | Turn it on in the Meta Horizon phone app: Devices, then Developer mode. This needs a (free) verified Meta developer account. |
| **Cable** | A USB-C data cable (USB 3 recommended). Installing over Wi-Fi isn't supported. |
| **BattlEye off** | For the key step only: Rockstar Games Launcher, then Settings, then Grand Theft Auto V, then turn BattlEye off. Story mode doesn't need it. You can turn it back on afterwards (only GTA Online needs it). |
| **Network** | About 6 to 9 GB of downloads: Python, a JDK, the Android SDK tools, Godot 4.7.2 and the Gradle dependencies. Each download is pinned and checked against its SHA-256 before use. |

---

## Build and install

1. **Get the code.** Download this repository as a zip (or `git clone` it) into a folder with no spaces in its path,
   for example `D:\OpenFive\src`.
2. **Run `BUILD_AND_INSTALL.bat`.** It shows the licence and disclaimer and asks you to confirm that you own the game.
   Then it picks a work folder (it never uses C: unless you choose it) and checks free disk space and memory.
3. **Tools.** The wizard downloads and verifies its tools into the work folder. When asked, read and accept Google's
   Android SDK licence. Nothing goes into Program Files or the registry, and no admin rights are needed.
4. **Your game.** Confirm the detected GTA V folder, or point the wizard to it. The wizard hashes your game files and
   stops if the build isn't supported.
5. **Keys** (once per game build). With BattlEye off, start GTA V and choose **Story Mode**. Don't go online. When the
   title or loading screen shows, press Enter in the wizard. After "keys verified", quit the game.
6. **Conversion** (the long part). Leave the PC on. The wizard stops the PC from sleeping while it runs and runs at
   low priority, so you can keep using the PC. If it stops for any reason, run `BUILD_AND_INSTALL.bat` again and it
   continues where it left off.
7. **Your signing key** (first run only). Choose a password. The wizard creates your personal signing key and tells you
   where its backup is. **Keep that file safe.** Every future update must be signed with it. If you lose it, the only
   way to install a new build is to uninstall the app, which deletes your saves unless you transfer them first.
8. **Install.** Plug in the Quest, put it on and allow USB debugging (tick "Always allow from this computer"). Then
   take it off and leave it plugged in. The wizard installs the app and copies the data, then checks each file. This
   takes about an hour for 100 GB.
9. **Play.** On the headset, go to Library, then Unknown sources, then **OpenFive**. The first start takes a little
   longer while the headset prepares its shaders.

Every step can be run on its own, for example `BUILD_AND_INSTALL.bat -Step install`. Run
`release\wizard.ps1 -?` or see the header of `release\wizard.ps1` for all options.

---

## Updating

Run **`UPDATE.bat`**. It fetches the latest version and keeps your work folder: tools, keys, your signing key and the
converted data. Then it rebuilds only what changed:

* **Code-only changes:** only the app is rebuilt (minutes).
* **A changed converter:** only the affected data packs are rebuilt and copied.
* **A GTA V update from Steam:** everything has to be rebuilt. If the new game build isn't supported yet, the update
  stops and leaves the app on your headset as it is.

`UPDATE.bat` needs Git for Windows. Without it, download the new release zip and run `BUILD_AND_INSTALL.bat` with the
same work folder.

## Saves

Your saves live inside the app on the headset. **`TRANSFER_SAVES.bat`** copies them between the headset and your PC:

```
TRANSFER_SAVES.bat -Status                 the save slots on the headset and your last backup
TRANSFER_SAVES.bat -ToPc                   back up the saves and settings to <work folder>\saves_backup
TRANSFER_SAVES.bat -ToHeadset [backup.tar] restore a backup (the newest by default); close the app first
```

Before anything is written to the headset, what is there is backed up first. The last 20 backups are kept.
OpenFive uses its own save format. It doesn't read or write Rockstar's PC save games.

## Uninstalling

1. Back up your saves first: `TRANSFER_SAVES.bat -ToPc`.
2. With the headset plugged in, run:
   `<work folder>\tools\android-sdk\platform-tools\adb.exe uninstall com.questcity.game`.
   This removes the app, its saves and its data folder from the headset, which frees about 96 GB.
3. On the PC, you can delete the work folder's `project`, `apkproject` and `cache` folders to free space. **Keep the
   `keys` folder** if you might reinstall later. Your GTA V install is never touched.

---

## For developers

* `converter/`: the Python converter (RPF7 archives, the map, models, textures, audio, scripts). Format sources and
  licences are in `converter/THIRD_PARTY.md`.
* `scripts/`: the Godot 4.7.2 engine code (typed GDScript), and `scenes/` and `project.godot`.
* `release/`: the wizard, the conversion pipeline (`release/pipeline.py` with its steps in `release/packs.json`), the
  game check, the tool pins and the install scripts.
* `tools/`: the APK build and check, and the Godot engine patches (`tools/godot_patches/`).
* The tests: `python -m pytest converter/tests release/tests`. Tests that need real game data skip when no install is
  configured (`GTA5_DIR`). The Godot tests are in `scripts/**/tests/`.
