# horloge-F900e

*[Français](README.md) · English*

Automatic clock setting for the **ERGO920** display of the **Btwin F900E** electric cargo bike, using a small ESP32 board (about €5).

> Personal project, **not affiliated with Decathlon in any way**. The program only sends two commands to the display: read the time and set the time. It touches nothing else. Use at your own risk.

## The problem
The display clock runs fast, by several minutes per week. According to Decathlon support, this is a known issue. The Decathlon app does not set the time. The display menu can, but only by hand, and the drift comes back.

Measurements on one bike (display firmware 1.0.5):
- bike unplugged and off: the clock drifts little (5 to 20 seconds per day);
- while riding, and with the charger left plugged in after charging ends: it gains about 0.5 to 2% of the elapsed time;
- in practice, the drift varies from day to day, from 0.2 to 6.6 seconds per hour.

The cause is unknown, and this project does not fix it: it puts the display back on time regularly.

## The solution
An ESP32-C3 stays plugged in near where the bike is parked or charged. Each time the display is switched on within range, it:
1. connects over Bluetooth to **your** display (identified by its address);
2. reads its time and compares it with the exact time from the Internet (NTP);
3. if the difference reaches 20 s, sets the display, then reads it back to check;
4. disconnects. The whole thing takes less than 10 s.

Log excerpt from a real adjustment (log messages are in French):
```
17:31:25 écran vu (RSSI -80 dBm)
17:31:30 lecture : écran = 1796751957, attendu (NTP) = 1796751090, écart = +867 s
17:31:31 SET_TIME envoyé : 1796751091
17:31:33 relecture : écran = 1796751092, écart = -1 s
17:31:33 réglage vérifié (essai 1)
```
(*écran vu* = display seen, *lecture* = read, *écart* = difference, *relecture* = read-back, *réglage vérifié* = setting verified.)

**Status**: tested on a single bike (display firmware 1.0.5): automatic reads since 5 December 2026, first successful automatic setting on 8 December 2026. Not yet tested on other bikes: feedback is welcome (*Issues* tab).

## Hardware
- An **ESP32-C3 SuperMini** board, with built-in USB-C (about €5). Other ESP32-C3 boards probably work, with changes to `platformio.ini`.
- A USB-C cable and a USB charger, to power it permanently.
- **2.4 GHz** Wi-Fi within range of the board.
- A computer with [PlatformIO](https://platformio.org/install) (command line, or the VS Code extension), to install the program.

## Installation

### 1. Find your display's Bluetooth address
Switch the bike on, then use one of these:
- **Android**: free *nRF Connect* app, *Scanner* tab. Look for the `ERGO920` line: the address looks like `AA:BB:CC:DD:EE:FF`.
- **Linux PC**: `bluetoothctl`, then `scan on`.
- **Linux or Windows PC**: `python outils/ble_heure.py lire` prints `Trouvé : ERGO920 [address]`, even if the read fails because the PC is not paired.

iPhones and Macs do not show this address.

### 2. Fill in `secrets.h`
```
cd esp32/include
cp secrets.h.example secrets.h
```
Enter the Wi-Fi name and password, then the display address. This file is never pushed to GitHub (`.gitignore`).

The program uses Paris time (daylight saving included). For another time zone, change `FUSEAU` at the top of `esp32/src/main.cpp`.

### 3. Install the program on the board
Plug the board into the computer, then:
```
cd esp32
pio run -t upload
```
The board restarts into the program by itself. On Linux, your account must belong to the `dialout` group to access the serial port.

### 4. Pair the board with the display (once)
The display requires pairing. It then keeps the bond, even after a power cut.
1. Turn off Bluetooth on the phone that usually connects to the bike.
2. Switch the display on, with the board powered nearby.
3. Hold the board's **BOOT** button for **2 s**: a 60 s pairing window opens.
4. Put the display in pairing mode: press the **lower assistance button**. The Bluetooth logo blinks.
5. The log should show `appairage et lecture réussis` (pairing and read successful).

The display keeps several bonds: a PC paired before the board keeps working (verified). For the phone, this has not been verified yet.

### 5. Put the board in place
Plug it into a USB charger, a few metres from where the bike is parked. The signal level appears in the log (`RSSI`). Beyond about -90 dBm, the connection becomes slow or unreliable.

## Safety rules in the program
- **Allow-list**: only reading and setting the time can be sent. All other display commands, including motor settings, are rejected by the program.
- No setting without a reliable reference time (NTP sync less than 24 h old).
- No setting below a 20 s difference: the display only shows minutes.
- Refused if the difference exceeds 2 h: more likely a wrong time zone than drift.
- Refused if the year is not between 2026 and 2035.
- At most 3 settings per day.
- After each setting, a read-back checks the result (±2 s). On failure, one single retry, then nothing until the next switch-on.
- No new setting while the display stays on: the board waits for it to switch off and on again.
- The time read before each setting is written to the log.

**Read-only mode**: set `REGLAGE_ACTIF = false` in `esp32/src/main.cpp`, then reinstall the program. The board will log the difference at each switch-on without ever setting the display.

## Reading the log
The board keeps its log in flash memory. Plug it into the computer, then:
```
cd esp32
pio device monitor
```
At each start, the board prints its whole log again, then continues live. Opening the port usually restarts it; otherwise, press its **RST** button.

## PC tool: `outils/ble_heure.py`
Reads and manually sets the time from a computer, useful to check the board's work.
```
pip install bleak
python outils/ble_heure.py lire      # read
python outils/ble_heure.py regler    # set
```
The PC must first be paired with the display. On Linux: display in pairing mode, then `bluetoothctl pair <address>`. `regler` saves the time it read to the current folder and asks for confirmation before writing.

## The protocol
See [docs/protocole.md](docs/protocole.md).

## Licence
MIT, see [LICENSE](LICENSE). Btwin, Decathlon and ERGO920 are trademarks of their respective owners.
