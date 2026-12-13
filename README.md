# horloge-F900e

*Français · [English](README.en.md)*

Remise à l'heure automatique de l'écran **ERGO920** du vélo cargo électrique **Btwin F900E**, par une petite carte ESP32 à environ 5 €.

> Projet personnel, **sans aucun lien avec Decathlon**. Le programme n'envoie à l'écran que deux commandes : lire l'heure et régler l'heure. Il ne touche à rien d'autre. Utilisation à vos risques.

## Le problème
L'horloge de l'écran avance, de plusieurs minutes par semaine. D'après le support Decathlon, c'est un problème connu. L'appli Decathlon ne remet pas l'heure. Le menu de l'écran le permet, mais à la main, et l'écart revient.

Mesures faites sur un vélo (écran en firmware 1.0.5) :
- vélo débranché et éteint : l'horloge dérive peu (5 à 20 secondes par jour) ;
- pendant les trajets, et chargeur branché après la fin de la charge : elle avance d'environ 0,5 à 2 % du temps écoulé ;
- en pratique, la dérive varie d'un jour à l'autre, de 0,2 à 6,6 secondes par heure.

La cause n'est pas connue, et ce projet ne la corrige pas : il remet l'écran à l'heure régulièrement.

## La solution
Une ESP32-C3 reste branchée près de l'endroit où le vélo est garé ou rechargé. À chaque allumage de l'écran à portée, elle :
1. se connecte en Bluetooth à **votre** écran (reconnu par son adresse) ;
2. lit son heure et la compare à l'heure exacte, obtenue par Internet (NTP) ;
3. si l'écart atteint 20 s, règle l'écran, puis relit l'heure pour vérifier ;
4. se déconnecte. L'ensemble dure moins de 10 s.

Extrait du journal d'un réglage réel :
```
17:31:25 écran vu (RSSI -80 dBm)
17:31:30 lecture : écran = 1796751957, attendu (NTP) = 1796751090, écart = +867 s
17:31:31 SET_TIME envoyé : 1796751091
17:31:33 relecture : écran = 1796751092, écart = -1 s
17:31:33 réglage vérifié (essai 1)
```

**État** : testé sur un seul vélo (écran en firmware 1.0.5) : lectures automatiques depuis le 5 décembre 2026, premier réglage automatique réussi le 8 décembre 2026. Pas encore testé sur d'autres vélos : vos retours sont bienvenus (onglet *Issues*).

## Matériel
- Une carte **ESP32-C3 SuperMini**, avec USB-C intégré (environ 5 €). D'autres cartes ESP32-C3 conviennent sans doute, en adaptant `platformio.ini`.
- Un câble USB-C et un chargeur USB, pour l'alimenter en permanence.
- Un Wi-Fi en **2,4 GHz** à portée de la carte.
- Un ordinateur avec [PlatformIO](https://platformio.org/install) (en ligne de commande, ou extension pour VS Code), pour installer le programme.

## Installation

### 1. Trouver l'adresse Bluetooth de votre écran
Allumez le vélo, puis utilisez l'un de ces moyens :
- **Android** : appli gratuite *nRF Connect*, onglet *Scanner*. Cherchez la ligne `ERGO920` : l'adresse ressemble à `AA:BB:CC:DD:EE:FF`.
- **PC Linux** : `bluetoothctl`, puis `scan on`.
- **PC Linux ou Windows** : `python outils/ble_heure.py lire` affiche `Trouvé : ERGO920 [adresse]`, même si la lecture échoue faute d'appairage.

iPhone et Mac n'affichent pas cette adresse.

### 2. Renseigner `secrets.h`
```
cd esp32/include
cp secrets.h.example secrets.h
```
Renseignez le nom et le mot de passe du Wi-Fi, puis l'adresse de l'écran. Ce fichier n'est jamais envoyé sur GitHub (`.gitignore`).

Le programme est réglé sur l'heure de Paris (heure d'été comprise). Pour un autre fuseau, modifiez `FUSEAU` au début de `esp32/src/main.cpp`.

### 3. Installer le programme sur la carte
Branchez la carte sur l'ordinateur, puis :
```
cd esp32
pio run -t upload
```
La carte redémarre seule sur le programme. Sous Linux, votre compte doit faire partie du groupe `dialout` pour accéder au port série.

### 4. Appairer la carte avec l'écran (une seule fois)
L'écran exige un appairage. Il le garde ensuite, même après une coupure de courant.
1. Coupez le Bluetooth du téléphone qui se connecte d'habitude au vélo.
2. Allumez l'écran, la carte étant alimentée à proximité.
3. Maintenez **2 s** le bouton **BOOT** de la carte : une fenêtre d'appairage de 60 s s'ouvre.
4. Mettez l'écran en mode appairage : appuyez sur le **bouton bas du choix d'assistance**. Le logo Bluetooth clignote.
5. Le journal doit indiquer `appairage et lecture réussis`.

L'écran garde plusieurs appairages : un PC appairé avant la carte continue de fonctionner (vérifié). Pour le téléphone, ce n'est pas encore vérifié.

### 5. Mettre la carte à sa place
Branchez-la sur un chargeur USB, à quelques mètres de l'endroit où le vélo stationne. Le niveau de signal apparaît dans le journal (`RSSI`). Au-delà d'environ -90 dBm, la connexion devient lente ou incertaine.

## Les sécurités du programme
- **Liste blanche** : seules la lecture de l'heure et le réglage de l'heure peuvent être envoyés. Les autres commandes de l'écran, dont les réglages du moteur, sont refusées par le programme.
- Pas de réglage sans heure de référence fiable (synchronisation NTP de moins de 24 h).
- Pas de réglage en dessous de 20 s d'écart : l'écran n'affiche que les minutes.
- Refus si l'écart dépasse 2 h : c'est plutôt un mauvais fuseau qu'une dérive.
- Refus si l'année n'est pas entre 2026 et 2035.
- Au plus 3 réglages par jour.
- Après chaque réglage, une relecture vérifie le résultat (±2 s). En cas d'échec, un seul nouvel essai, puis plus rien jusqu'au prochain allumage.
- Pas de nouveau réglage tant que l'écran reste allumé : la carte attend qu'il s'éteigne puis se rallume.
- L'heure lue avant chaque réglage est notée dans le journal.

**Mode lecture seule** : mettez `REGLAGE_ACTIF = false` dans `esp32/src/main.cpp`, puis réinstallez le programme. La carte notera l'écart à chaque allumage sans jamais régler l'écran.

## Lire le journal
La carte garde son journal en mémoire flash. Branchez-la sur l'ordinateur, puis :
```
cd esp32
pio device monitor
```
À chaque démarrage, la carte réaffiche tout son journal, puis continue en direct. L'ouverture du port la redémarre en général ; sinon, appuyez sur son bouton **RST**.

## Appli iPhone (prototype)
Une appli iPhone qui lit et règle l'heure de l'écran sans ESP32 est en préparation, voir [ios/README.md](ios/README.md). Elle n'est pas encore testée sur un vélo.

## Outil PC : `outils/ble_heure.py`
Lecture et réglage manuel de l'heure depuis un ordinateur, utiles pour vérifier le travail de la carte.
```
pip install bleak
python outils/ble_heure.py lire
python outils/ble_heure.py regler
```
Le PC doit d'abord être appairé avec l'écran. Sous Linux : écran en mode appairage, puis `bluetoothctl pair <adresse>`. `regler` sauvegarde l'heure lue dans le dossier courant et demande une confirmation avant d'écrire.

## Le protocole
Voir [docs/protocole.md](docs/protocole.md).

## Licence
MIT, voir [LICENSE](LICENSE). Btwin, Decathlon et ERGO920 sont des marques de leurs propriétaires.
