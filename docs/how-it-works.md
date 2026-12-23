# How it works

The Mac and iPhone apps share the same renderer and printer code, so a label prints the same from either one.

```
Sources/
  CLzma/             LZMA SDK (public domain) and a small wrapper that writes
                     the exact stream format the printer firmware expects
  LabelKit/          printer protocol, no UI
    Protocol.swift     command and data framing (Bluetooth and USB)
    Status.swift       printer status and label-roll parsing
    Raster.swift       1-bit bitmaps to printhead columns
    PrintBuffer.swift  4096-byte print buffers with checksums
    Compression.swift  LZMA blocks, packing rules, print speed
    Transport.swift    Bluetooth and USB link protocols
    Printer.swift      the print job sequence
    Models.swift       supported printers and label sizes
  LabelwrightCore/   shared by both apps
    LabelDesign.swift    everything that describes a label
    LabelRenderer.swift  draws the label (CoreText, CoreImage)
    BLE.swift            Bluetooth LE link used by the iPhone app
  Labelwright/       the Mac app (classic Bluetooth and USB)
iOS/                 the iPhone and iPad app
Tests/               unit tests
scripts/
  reference.py       independent Python model of the protocol; generates the
                     test vectors the Swift tests are checked against
  verify-offline.sh  privacy check for the Mac app
  check-ios.sh       privacy check for the iPhone app
  archive-ios.sh     builds a signed archive for TestFlight
```

## Connections

| Link | Used by | Status |
|---|---|---|
| Classic Bluetooth (RFCOMM) | Mac | Prints on a T50M Pro |
| Bluetooth LE | iPhone, iPad | Connects to a T50M Pro and reads its status and roll |
| USB (HID) | Mac | Implemented, not tested |

iPhones can't use the classic Bluetooth link, so the iPhone app talks to the printer's `E0FF` Bluetooth LE service instead. It searches only while the printer screen is open, and connects only when you tap a printer.

## Printer notes

- Print data is mirrored left to right before sending, because the head's dots run the opposite way to the image.
- On the T50M Pro, status bit `0x10` ("ribbon read error" in other documentation) means the label roll isn't seated properly. The printer accepts the job but prints nothing, so Labelwright stops and asks you to reseat the roll.
- Genuine rolls carry an RFID tag. With other rolls the printer reports "label not recognised" and Labelwright stops. A stand-in tag record can be sent, but doing that on a genuine roll is irreversible, so it is left out on purpose.
- Firmware-update commands (`0xC0` to `0xEF`) are never sent.

## Privacy

- **Mac:** the app is sandboxed with only Bluetooth, USB and "read a file you choose" permissions. It has no network permission, so macOS refuses every connection. `build-app.sh` checks this on every build.
- **iPhone and iPad:** iOS has no setting that blocks an app from the internet, so the guarantee is the code. `scripts/check-ios.sh` builds the app and checks its source and compiled binary for networking and analytics.
- **No downloaded packages:** only Apple frameworks and the LZMA SDK included in `Sources/CLzma`.

## Tests

```bash
swift test
```

## Credits

The protocol was reverse-engineered by the MIT-licensed [supvan-cups](https://github.com/heeen/supvan-cups) project (commit `908430b`). Labelwright is an independent Swift implementation based on its documentation and source.
