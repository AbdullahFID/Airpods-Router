# AirPodsRouter

Modern macOS menu bar utility that **auto-routes audio** when Bluetooth headphones (e.g., **AirPods**) connect:

* **Output:** your headphones
* **Input:** **MacBook built-in microphone** (to avoid the quality drop/glitches that happen when the AirPods mic steals the input)
* **Auto-stabilizes** input for a few seconds after connect to prevent HFP flip-backs
* **Live quality indicator:** tells you at a glance whether your output is **High Quality (AAC)** or has dropped into **Call Mode (HFP)** — with a one-tap **Fix**
* **Best-effort battery:** shows L/R/Case % when macOS exposes it
* **Optional manual override:** quickly pick another input from the app popover
* **Auto-hide menu icon** when no Bluetooth audio output is connected
* **Native Liquid Glass** UI

> Requires **macOS 26 Tahoe or later**, Apple Silicon or Intel. Verified on **macOS 27**.

---

## Why this exists (the problem)

When AirPods (or many BT headsets) connect to macOS, the system may:

* switch **both** output and input to the headset,
* negotiate a telephony profile (HFP), and
* **downgrade output quality** or cause app glitches.

If you actually want **high-quality output** but **Mac’s built-in mic** for input, you end up clicking around in **System Settings → Sound** every time.

BASICALLY as airpods sanity said it:
>You ever wondered, why the audio quality of your beloved AirPods can get as bad as talking to people over some wire that was built during the Apollo missions took place in the 60s? Ask no further, you came to the right place!



---

## What it does (the solution)

AirPodsRouter watches for Bluetooth audio outputs. When one connects:

1. Sets **Default Output** → the headphones
2. Sets **System Output (alerts)** → the headphones
3. Sets **Default Input** → **built-in microphone**
4. **Reasserts** the input briefly (~4 s) to defeat late HFP flips
5. **Watches the output's sample rate** (via CoreAudio) so it can flag the moment macOS flips A2DP↔HFP and show a quality badge
6. Hides the menu icon when no BT audio device is present

You can still change the input manually from the app popover; manual choice is respected.

---

## AirPods controls & private APIs (the honest version)

People often ask for **noise-control (ANC/Transparency) toggling** and **rich battery** inside the app. On macOS that turns out to be a dead end for a normal app:

* The system frameworks that expose this (`AudioAccessoryServices`, `BluetoothManager`) are real and have exactly the right methods (`setListeningMode:`, `batteryInfo`, …), **but** they're gated behind **restricted, Apple-only entitlements** (`com.apple.AudioAccessoryServices`, `com.apple.bluetooth.internal/system`). A third-party / personal-team build that declares them is **refused launch by the system**.
* The "raw AAP-over-L2CAP" trick used on **Linux/Windows/Android** doesn't apply on macOS, because macOS's own `bluetoothd` already owns that authenticated channel.
* Re-checked on **macOS 27**: nothing changed. An unentitled process still gets `powered=0` / empty device lists from both frameworks, and Control Center still carries the same three restricted entitlements.

So instead of shipping something that can't work, AirPodsRouter focuses on what's genuinely useful **with public APIs**: rock-solid routing, the **A2DP-vs-HFP quality indicator**, and **best-effort battery** via `system_profiler` (shown only when macOS exposes it — some models, e.g. AirPods Max over classic Bluetooth, report nothing).

---

## Install (from Releases DMG)

1. Download the latest **`AirPodsRouter.dmg`** from the GitHub **Releases** page.
2. Open the DMG → **drag `AirPodsRouter.app` into Applications**.
3. First launch (because this build isn’t notarized):

   * **Recommended:** Control-click `AirPodsRouter.app` → **Open** → **Open**
     (This whitelists the app; future launches are normal.)
   * Or: double-click the app → macOS will block →
     **System Settings → Privacy & Security → “Open Anyway”** → Open.
   * Terminal (advanced):

     ```bash
     xattr -d com.apple.quarantine "/Applications/AirPodsRouter.app"
     ```
4. When asked, allow **Microphone** access (we don’t record audio; the permission is required to control/route input devices).
5. Connect your AirPods. You should see:

   * Output → **AirPods**
   * Input → **MacBook Microphone**
   * Status in the menu bar popover (shows “Stabilizing…” for a few seconds).

> Tip: In the app menu, enable **Launch at Login** if you want it always available.

### Updating from 1.0

Just replace the app in `/Applications`. Your Auto-Route setting and Launch at Login carry over automatically. 1.0 shipped without a proper bundle identifier, so **System Settings → General → Login Items** may briefly list two `AirPodsRouter` entries; you can switch the older one off (both open the same app, so it's harmless either way).

---

## Uninstall

1. Quit the app from its menu.
2. Delete `/Applications/AirPodsRouter.app`.
3. Optional cleanup of caches/builds (if you built locally):

   ```bash
   rm -rf ~/Library/Developer/Xcode/DerivedData/AirPodsRouter-*
   ```

---

## Usage notes

* The menu icon **auto-hides** when no Bluetooth audio output is present; it reappears when headphones connect.
* Manual input selection in the popover **overrides** the auto-routing until you pick the built-in mic again.
* Works with **any Bluetooth headphones** (Classic or LE), not just AirPods.
* Wired headphones, USB headsets and AirPlay speakers are left alone — only devices macOS reports as Bluetooth are routed.

---

## Troubleshooting

### I see multiple copies in Spotlight

You might have build artifacts or a DMG-staged copy. List all bundles:

```bash
mdfind "kMDItemKind == 'Application' && kMDItemFSName == 'AirPodsRouter.app'"
```

You only need the one in `/Applications`.

### Confirm how many instances are running

```bash
pgrep -lf AirPodsRouter
```

(Should print a single line with the app path.) Kill extras if needed:

```bash
pkill -f AirPodsRouter
```

### Force the desired input again

Open the app popover → choose **MacBook Microphone** (or your preferred input).
The stabilizer will hold it during connect flaps.

### Logs (helpful for debugging)

Open **Console.app**, filter by “AudioRouter”, or run:

```bash
/usr/bin/log stream --style compact --predicate 'subsystem == "KhanStudios.AirPodsRouter"'
```

(Use the full `/usr/bin/log` path — in zsh, plain `log` is a shell builtin.) You'll see every routing change plus lines like `Output quality high → degraded (24000 Hz, …)` whenever macOS flips into call mode.

---

## Privacy

* The app never sends audio or device data anywhere.
* Microphone permission is used only to **control** input routing at the OS level.

---

## Build from source (optional)

Needs Xcode 26 or later. A plain clone builds as-is — no extra files to add.

```bash
# Release build
xcodebuild -scheme AirPodsRouter -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath build clean build

# Create a DMG (optional)
mkdir -p dist/AirPodsRouter
cp -R build/Build/Products/Release/AirPodsRouter.app dist/AirPodsRouter/
ln -s /Applications dist/AirPodsRouter/Applications
hdiutil create -volname "AirPods Router" \
  -srcfolder dist/AirPodsRouter -ov -format UDZO dist/AirPodsRouter.dmg
```

> Personal-team builds are fine for your own Mac and friends who will use **Open Anyway** once.
> For friction-free installs for everyone, sign + notarize with a **Developer ID** account.

---

## License

Idgaf u can abuse my code lmao

---

## Acknowledgements

* Core Audio HAL (public frameworks)
* Native **Liquid Glass** (SwiftUI, macOS 26 Tahoe)
* Inspiration: the old “AirPodsSanity” idea—updated for modern macOS.

P.S Im too broke for an apple dev account if someone wants to idk help make this a proper dmg lmk

If you cannot figure it out ask chatgpt how to allow the app to run without apple developer account signature its pretty easy but yea