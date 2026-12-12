# Appli iPhone (prototype)

Prototype d'une appli iPhone qui fait le travail de l'ESP32 : lire l'heure de l'écran ERGO920 et la régler sur l'heure de l'iPhone. L'heure de l'iPhone sert de référence, il n'y a donc besoin ni de Wi-Fi ni de NTP.

**État** : version 0.1, au premier plan seulement (boutons *Lire l'heure* et *Régler*). Pas encore testée sur un vélo. Son but est de vérifier d'abord deux points :
1. l'iPhone arrive-t-il à s'appairer avec l'écran ?
2. l'appli fonctionne-t-elle quand l'appli Decathlon est elle aussi reliée à l'écran ?

Le mode automatique en arrière-plan viendra ensuite, si ces deux tests réussissent.

## Sécurités
Les mêmes que l'ESP32 (voir `HorlogeF900e/Trames.swift`) :
- liste blanche : seules la lecture de l'heure et le réglage de l'heure peuvent partir vers l'écran ;
- pas de réglage en dessous de 20 s d'écart, ni au-dessus de 2 h ;
- année entre 2026 et 2035 ;
- au plus 3 réglages par jour ;
- relecture 2 s après chaque réglage (±2 s) ;
- confirmation demandée avant chaque réglage.

## Installer l'appli sur l'iPhone
Il faut un Mac avec Xcode, et un compte développeur Apple.

### Avec XcodeGen (le plus simple)
```
brew install xcodegen
cd ios
xcodegen
open HorlogeF900e.xcodeproj
```
Dans Xcode : cible *HorlogeF900e* > *Signing & Capabilities*, choisissez votre équipe et changez le *Bundle Identifier* (par exemple `fr.votrenom.horlogef900e`). Branchez l'iPhone, choisissez-le en haut, puis *Run* (⌘R). La première fois, l'iPhone demande d'activer le mode développeur (*Réglages > Confidentialité et sécurité*).

### Sans XcodeGen
Dans Xcode : *File > New > Project > iOS App*, nom `HorlogeF900e`, interface SwiftUI, langage Swift. Remplacez les fichiers `.swift` créés par ceux du dossier `HorlogeF900e/`. Dans l'onglet *Info* de la cible, ajoutez la clé *Privacy - Bluetooth Always Usage Description* avec un texte. Gardez le mode de langage Swift 5.

### TestFlight
*Product > Archive*, puis *Distribute App > TestFlight*. L'appli s'installe ensuite par l'appli TestFlight, sans câble.

## Test 1 : appairage
1. Vélo allumé, appli Decathlon fermée, Bluetooth de l'iPhone activé.
2. Dans l'appli, appuyez sur **Lire l'heure**. Elle cherche `ERGO920` et le mémorise.
3. Si iOS affiche une demande d'appairage, acceptez-la. Si l'écran coupe la connexion, mettez-le en mode appairage (bouton bas du choix d'assistance, le logo Bluetooth clignote), puis relancez *Lire l'heure*.
4. Réussite : le journal affiche `lecture : écran = …, écart = … s` puis `lecture réussie`.

Si l'iPhone est déjà appairé avec l'écran pour l'appli Decathlon, l'appairage est sans doute déjà fait : iOS le partage entre les applis.

## Test 2 : cohabitation avec l'appli Decathlon
1. Ouvrez l'appli Decathlon et laissez-la se connecter au vélo.
2. Revenez dans cette appli, menu **…** > **Diagnostic de la liaison** : il indique si l'écran est déjà relié à l'iPhone.
3. Appuyez sur **Lire l'heure**. Le journal doit indiquer `écran déjà relié à l'iPhone : liaison partagée`, puis la lecture.
4. Vérifiez ensuite que l'appli Decathlon fonctionne toujours.

## Test 3 : réglage
Quand l'écart dépasse 20 s, appuyez sur **Régler** et confirmez. Le journal doit finir par `réglage vérifié`.

## Envoyer les résultats
Menu **…** > **Partager le journal**. Le journal est aussi gardé dans l'appli d'un lancement à l'autre.
