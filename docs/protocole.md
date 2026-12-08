# Protocole Bluetooth de l'heure de l'écran ERGO920 / ERGO920 display clock Bluetooth protocol

*[Français](#français) · [English](#english)*

Ce document décrit uniquement ce qui sert à lire et régler l'heure. Il a été établi par observation de l'écran (firmware 1.0.5) et par analyse de l'application Decathlon Mobility, à des fins d'interopérabilité. Rien n'y est copié de l'application.

This document only covers what is needed to read and set the clock. It was worked out by observing the display (firmware 1.0.5) and by analysing the Decathlon Mobility app, for interoperability purposes. Nothing in it is copied from the app.

---

## Français

### Connexion
- L'écran allumé annonce le nom `ERGO920`. Son adresse Bluetooth est **publique** : elle ne change pas. Éteint ou en veille, il est injoignable.
- **Un appairage (bonding) est obligatoire.** Sans lui, l'écran coupe la connexion pendant la découverte des services. Pour mettre l'écran en mode appairage, appuyez sur le **bouton bas du choix d'assistance** : le logo Bluetooth clignote. L'appairage « sans code » (Just Works, connexion sécurisée) fonctionne.
- L'écran garde plusieurs appairages : un PC et une ESP32, au moins.
- Si un téléphone est déjà connecté à l'écran, un autre appareil ne peut probablement pas se connecter (non vérifié).
- Juste après la connexion, l'écran peut lancer lui-même le chiffrement. Attendez que la connexion soit réellement chiffrée avant d'écrire.

### Caractéristiques
| Rôle | UUID |
|---|---|
| Écriture des requêtes (write with response) | `E2840002-B992-E303-E0A9-FF0E24DCCBFF` |
| Réponses (notifications) | `E2840003-B992-E303-E0A9-FF0E24DCCBFF` |

Format d'une requête : `[01 = lecture, 02 = écriture] [04 = écran] [code sur 4 octets] [valeur]`. Les notifications composées uniquement de `FF` sont à ignorer.

### Lire l'heure
- Requête : `01 04 00 00 00 06`
- Réponse (notification) : les 6 mêmes octets, puis **4 octets d'heure**, puis des zéros de remplissage.
  Exemple : `01 04 00 00 00 06 fe 3e 18 6b 00 …`

### Régler l'heure
- Requête : `02 04 00 00 00 01` suivie des **4 octets d'heure**.
- **L'écran ne répond pas.** Pour vérifier le réglage, relisez l'heure environ 2 s plus tard.
- Le réglage est conservé après extinction et mise en veille. L'horloge résiste aussi au retrait de la batterie du vélo : elle a sa propre réserve d'énergie.

### Format de l'heure
Entier 32 bits, **octet de poids faible en premier**. Il compte les **secondes depuis le 1er janvier 1970 de l'heure affichée** (heure locale, heure d'été comprise, sans fuseau). Ce n'est pas un horodatage UTC.

Exemple : 8 décembre 2026, 17:31:42 (heure de Paris) → 1796751102 → `fe 3e 18 6b`.

### À ne jamais envoyer
Le même canal accepte des commandes d'écriture sur les **paramètres du moteur** : assistance, accélération, puissance. Le programme ESP32 et `outils/ble_heure.py` n'autorisent que les deux trames ci-dessus (liste blanche).

---

## English

### Connection
- When switched on, the display advertises the name `ERGO920`. Its Bluetooth address is **public**: it never changes. When off or asleep, it cannot be reached.
- **Bonding is mandatory.** Without it, the display drops the connection during service discovery. To put the display in pairing mode, press the **lower assistance button**: the Bluetooth logo blinks. "Just Works" pairing (no code, secure connection) works.
- The display keeps several bonds: a PC and an ESP32, at least.
- If a phone is already connected to the display, another device probably cannot connect (not verified).
- Right after connecting, the display may start encryption itself. Wait until the link is actually encrypted before writing.

### Characteristics
| Role | UUID |
|---|---|
| Request writes (write with response) | `E2840002-B992-E303-E0A9-FF0E24DCCBFF` |
| Responses (notifications) | `E2840003-B992-E303-E0A9-FF0E24DCCBFF` |

Request format: `[01 = read, 02 = write] [04 = display] [4-byte code] [value]`. Ignore notifications made only of `FF` bytes.

### Reading the time
- Request: `01 04 00 00 00 06`
- Response (notification): the same 6 bytes, then **4 time bytes**, then zero padding.
  Example: `01 04 00 00 00 06 fe 3e 18 6b 00 …`

### Setting the time
- Request: `02 04 00 00 00 01` followed by the **4 time bytes**.
- **The display does not answer.** To check the result, read the time back about 2 s later.
- The setting survives switching off and sleep. The clock also survives removing the bike battery: it has its own energy reserve.

### Time format
32-bit integer, **least significant byte first**. It counts **seconds since 1 January 1970 of the displayed wall-clock time** (local time, daylight saving included, no time zone). It is not a UTC timestamp.

Example: 8 December 2026, 17:31:42 (Paris time) → 1796751102 → `fe 3e 18 6b`.

### Never send
The same channel accepts write commands for **motor parameters**: assistance, acceleration, power. The ESP32 program and `outils/ble_heure.py` only allow the two frames above (allow-list).
