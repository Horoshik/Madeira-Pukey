# Pukey Madeira

Single-game iOS launcher for the Windows version of **PUKEY GODDESS SHOT TRICK**, based on Madeira. The app imports the player's ZIP and runs the original x64 Win64-Shipping executable through FEX and Wine. The game files stay intact.

Version 0.2.7 addresses a startup failure on a constrained iPhone 12 address map. The game requested 48 GiB of contiguous virtual address space before presenting a frame. For the matched Win64 build, Wine uses 48 slots of 32 MiB in the private mapped Binned3 allocator. It checks the PE layout, SHA-256 of the allocator region and all 12 constants before changing any of them. This affects the in-memory image only. The original executable and ZIP stay unchanged. Look for **[pukey-va]** in the log. In Documents/madeira.cfg, **pukey-binned3-mb = 0** restores the game's original slot size, and **16** selects a smaller fallback. The default game profile caps the FEX arena at 2048 MiB.

The default D3D11 profile at 800 × 450 requests a 128 MB texture pool and disables the separate RHI thread. The session menu includes the graphics frame count, live log, log sharing, and settings for the next app launch. **Без звуку** also disables audio. **Стандартний** restores the 0.2.5 graphics options at 960 × 540. Completely close and reopen the app after changing modes. The frame counter measures graphics presents and cannot tell whether a frame contains a visible menu.

The app passes the project name from the bootstrap's launch metadata directly to the game. This skips the bootstrap's ARM64 Visual C++ installer prompt. The session ends with the game process. Existing profiles retain their ID and controls. Update the same installation to keep the imported game.

## LiveContainer

Use a [LiveContainer nightly](https://github.com/LiveContainer/LiveContainer/releases/tag/nightly) with **Helper Process Support**. Import the IPA into the same guest and keep its data container. Long-press **Pukey Madeira → Settings**, enable **Helper Process Support**, leave **Launch with JIT** off and restart the guest. Allow local network access for LiveContainer. With a pairing file already imported and LocalDevVPN active, use **Налаштування JIT → Check setup → Enable JIT → Done**. The host needs a development signature and a working LiveProcess extension.

For external JIT, select **StikDebug** as LiveContainer's **JIT Enabler**, turn on **Launch with JIT** for this guest and select [madeira-jit.js](app/Madeira/madeira-jit.js) as the **JIT Launch Script**. Launch from LiveContainer. An attached debugger running this script takes priority. Guest extension support and game compatibility still need device testing. [LiveContainer JIT guide](https://livecontainer.github.io/docs/guides/jit-support)

If setup times out at port 49152, check the port advertised by this iPhone's
RemotePairing service. Under **Налаштування JIT → Порт сполучення**, enter that
number, run **Check setup**, then **Enable JIT**. **Авто** restores discovery.

## Standalone installation

1. Download the **Pukey-Madeira-ipa** artifact from a successful build of the **pukey-ios** branch. Extract the IPA from the artifact ZIP. [Builds](https://github.com/Horoshik/Madeira-Pukey/actions/workflows/build.yml?query=branch%3Apukey-ios)
2. Install the IPA in SideStore with a development signature. Keep the app extensions when prompted. The app appears as **Pukey Madeira**. [SideStore setup](https://docs.sidestore.io/docs/installation/install.html)
3. In Files, copy the game ZIP or its extracted folder to **On My iPhone → Pukey Madeira** and return to the launcher. Import starts automatically. Alternatively tap **Вибрати ZIP з грою**, then choose **ZIP-архів** for a file or **Розпакована папка** for a directory. The root EXE, Engine folder and project folder should be together.
4. On iOS 27, choose **Built-in StikJIT** in **Налаштування JIT**, enable Wi-Fi and select **Pair in Madeira**. Allow local network access. In iOS Settings, open **Privacy & Security → Developer Mode → Pair with Madeira**, then enter the displayed code. Alternatively, import this iPhone's pairing file. Connect **LocalDevVPN**, run **Check setup**, tap **Enable JIT**, then close setup. On subsequent cold starts the launcher requests JIT and starts the game. The built-in helper requires a standalone installation. [JIT setup and StikDebug alternative](docs/JIT.md)
5. Rotate to landscape. Tap for left mouse, swipe for relative movement, and use the on-screen RMB, Esc, Enter and WASD keys. Open the session menu for sensitivity, opacity, layout editing and visibility.

The initial iPhone 12 profile requests a 960 × 540 window, 75% render scale, a 200 MB texture streaming pool, 30 FPS, a 384 MB JIT pool and a 1024 MB file-backed swap tier. The game's packaged Windows configuration selects D3D11 with SM5 shaders. Frame rate, peak memory and playability on a 4 GB iPhone require measurement on the device. The native graphics backend sets an iOS 18 deployment floor.

## Build

Check out **pukey-ios** with its pinned submodules on macOS and run **./tools/build-ipa.sh** with Xcode and the iOS SDK installed. GitHub Actions uses the **xcode-27** runner. The packager checks the custom bundle ID, both extensions, Wine runtime files and the source-tree manifest. [Build requirements](BUILDING.md)

Madeira and its components retain their original licenses and notices. [Upstream project and credits](README.upstream.md) · [License](LICENSE) · [Third-party notices](THIRD-PARTY-NOTICES.md)
