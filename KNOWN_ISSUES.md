# Known issues (0.1)

OpenFive 0.1 is an early preview. This file lists what is missing or limited, so you know before you start a build
that takes most of a day.

## Scope

* **Not every mission works.** Free roam is the most finished part. Many story missions play through, but some stall,
  miss assets or break at specific stages. Strangers and Freaks, odd jobs and random events are partly done. Expect to
  hit missions that can't be finished yet.
* **Story mode only.** There is no GTA Online and there never will be.
* **The default game aims to match GTA V.** Some optional modes (realism fuel, physical reloading, hand pickup) are
  extras, listed as such in the pause menu. Some of them are on by default.

## Picture

* **Some indoor places are too dark.** In places without daylight (metro stations, road tunnels, the police station
  lobby and similar), the lamps light the furniture and details but not the main walls and floors.
* **The prologue's vault wall is missing.** The wall your crew blows open isn't drawn before the blast, so you can see
  into the vault, and there is a gap in the ceiling beside it. A few other walls and doors that break in missions may be
  missing in the same way.

## Shooting and falling

* **How people react to being shot is close to the game, not the same.** They stagger, hold the wound, limp, fall and get
  up depending on the gun and where they are hit, but feet slide in some falls and people knocked down by a car sink a
  little into the ground.
* **A pistol only puts someone down when it kills them.** That's on purpose. In the game a pistol sometimes knocks
  people over and they get up again.
* **Someone who gets up after being shot runs away.** In the game they don't always.
* **Explosions and punches don't throw mission characters.** They hurt or kill them on the spot. Your bullets do move
  mission characters, except in vehicles and during some scripted scenes.
* **The character you switched away from can't be shot** while they are still standing nearby.
* **Many deaths use the game's own animations**, for example a shot to the chest on open ground. At most four people
  fall freely at once.

## Performance

* **The frame rate drops below 72 when it gets busy.** These are averages from test runs on a Quest 3 at the Normal
  preset: about 65 to 70 fps standing in the city, 41 to 59 fps firing a rifle by day, about 55 fps driving in the
  city by day, and 41 to 48 fps driving or shooting at night. The headset smooths this out, but you will notice it in
  shoot-outs and in the city at night. In a 28-minute test session the frame rate at the end was about the same as at
  the start. Longer sessions haven't been measured.
* **Now and then a whole session runs slower.** In 2 of our last 16 test starts the graphics took about a third longer from
  the start (60 fps where the others had 70). The cause isn't known. If it feels slow from the beginning, close the app
  and start it again.
* **Application SpaceWarp is experimental.** It's off by default (Advanced Graphics). With it on, the game renders every
  second picture (36 a second) and the headset fills in the others. Glass, smoke, water and the edges of fast things can
  shimmer, and the first time you switch it on the picture may pause for a moment. Frame Pacing has no effect while it's on.
* **Your own car's windows don't reflect the street while you sit in it.** That saves time every frame. The mirrors, the
  paint and every other car reflect as usual.
* **Sun shadows are off at the Normal preset.** Turning them on costs about 8 frames a second while driving.
* **Short freezes remain.** Now and then a frame takes 0.1 to 0.2 seconds, for example when the first police car arrives
  or when a random event starts nearby. Starting the story still has pauses of 0.4 to 1 second in and just after its
  first scene.

## Platform

* **Windows only.** The wizard, the build tools and the key step all need Windows.
* **Steam only.** Only GTA V Legacy from Steam, at build 1.0.3889.0, is supported. Epic and Rockstar Games Launcher
  copies aren't recognised yet. GTA V Enhanced isn't supported.
* **A new GTA V update stops the build.** The engine is tied to one game build (the script natives, globals and file
  layout). After a Steam update, the wizard stops until a new OpenFive version supports that build.
* **Quest 3 with 256 or 512 GB only.** The installed data is about 96 GB. The 128 GB Quest 3 and the Quest 3S
  are not supported or tested.

## The build

* **0.1 has only been built on one PC.** The whole conversion was run from an empty folder there, and the tools, game
  check and app steps on a bare Windows (Windows Sandbox). If a step fails on your PC, run the wizard again: it
  continues from that step.
* **The engine comes prebuilt.** The wizard downloads our Godot build from this repository's releases and checks its
  SHA-256. The patches and the build script are in `tools/godot_patches`, but the wizard can't build the engine from
  source yet.
* **The Python packages are fixed by version, not by hash.** Every other download is checked against a recorded
  SHA-256 before it is used.
* **Long and large.** Plan for about 550 GB of free disk and 12 to 16 hours on a fast PC. Most steps can resume, but
  the world pack step (3 to 5 hours) restarts its current stage if interrupted.
* **No police scanner audio.** There is no converter for it yet.
* **Some story data comes from static lists.** The story pack's asset lists are worked out from the game's scripts on
  your PC. They can include assets a mission never uses, and they may still miss some that a mission loads at run
  time.

## Saves and install

* **Save transfer needs the debuggable app.** The app is built debuggable so that `TRANSFER_SAVES.bat` can reach its
  private save folder (`adb run-as`).
* **Keep your signing key.** An app signed with a different key can't update yours. The only way back is to uninstall
  it, which deletes the saves unless you transfer them first.
* **No uninstall script yet.** See "Uninstalling" in the README for the manual steps.
* **Wi-Fi install isn't supported.** Use a USB-C cable.
