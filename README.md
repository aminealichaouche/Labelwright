<p align="center">
  <img src="docs/icon.png" alt="Labelwright app icon" width="160">
</p>

<h1 align="center">Labelwright</h1>

A simple, private label maker for the **Supvan / Katasymbol T50M Pro** thermal
label printer. It runs on iPhone, iPad and Mac, and replaces the official app
with no account, no cloud and no tracking.

Labelwright is an independent project and is not affiliated with Supvan or
Katasymbol.

<p align="center">
  <img src="docs/screenshots/date.png" alt="A food label reading Tomato soup with today's date below it" width="250">
  <img src="docs/screenshots/qr.png" alt="A label reading Scan me next to a QR code" width="250">
  <img src="docs/screenshots/layout.png" alt="A white-on-black label reading Fragile" width="250">
</p>
<p align="center"><sub>Taken in the iPhone simulator, which has no Bluetooth. With a printer connected, the top corner says “Ready” and the button says “Print”.</sub></p>

## Supported printers

| Printer | Works? |
| --- | --- |
| **Supvan / Katasymbol T50M Pro** | Yes, tested over Bluetooth |
| T50M, T50M Plus, T50s, T50s Pro, E10–E16 | Should work (same printer family), not tested |
| T80M, T80M Pro | Might work, not tested |

Use genuine label rolls. The printer reads the roll's chip to get the label
size, and Labelwright won't print on a roll the printer doesn't recognise.

## Features

- **Text** that sizes itself to fit the label, in any font on your device
- **Today's date** at the bottom, handy for food
- **QR codes** and **pictures**
- **Borders, white on black, margins and darkness**
- **Exact preview** of every dot that will print
- **Recent labels**, to reprint with one tap (iPhone and iPad)

## Requirements

- iPhone or iPad with iOS 17 or later, or a Mac with macOS 13 Ventura or later
- One of the printers above
- Xcode to build (free from the App Store)

## Build and install

### iPhone or iPad

1. Open `iOS/Labelwright.xcodeproj` in Xcode.
2. Under **Signing & Capabilities**, pick your team and change the bundle
   identifier to your own, such as `com.yourname.labelwright`.
3. Plug in your device, select it at the top, and press **⌘R**.

### Mac

```sh
./build-app.sh
open build/Labelwright.app
```

## Print your first label

1. Turn the printer on, and close the official app. The printer talks to one
   device at a time.
2. Connect to the printer. It's named after the serial number printed underneath
   it.
   - **iPhone or iPad:** tap **Connect printer** and choose yours. There's no
     need to pair it in Settings.
   - **Mac:** pair it once in System Settings → Bluetooth, then pick it in
     Labelwright and click **Connect**.
3. Type your label and press **Print**.

If nothing comes out, open the lid, seat the roll firmly with the end through
the slot, and close the lid until it clicks.

## Privacy

Labelwright contains no networking, analytics or third-party tracking code, and
your labels stay on your device. On the Mac, the system also blocks the app from
the internet. You can check both yourself with `scripts/verify-offline.sh` and
`scripts/check-ios.sh`.

## How it works

See [docs/how-it-works.md](docs/how-it-works.md) for the code layout, printer
protocol and tests. The protocol is based on the research in
[supvan-cups](https://github.com/heeen/supvan-cups).

## License

MIT. See [LICENSE](LICENSE). The bundled LZMA code is public domain.
