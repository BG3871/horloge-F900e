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

## Sans Mac : GitHub Actions et TestFlight
Un Mac de GitHub compile l'appli à chaque modification du dossier `ios/` (onglet *Actions*, workflow *Appli iPhone*). Le même workflow peut aussi l'envoyer sur TestFlight. Tout se règle depuis un navigateur.

### À faire une seule fois
1. **Identifiant de l'appli** : sur [developer.apple.com](https://developer.apple.com/account/resources/identifiers/list), *Identifiers* > **+** > *App IDs* > *App*. Description `Horloge F900e`, Bundle ID *Explicit*, par exemple `fr.votrenom.horlogef900e`. Aucune option à cocher.
2. **Fiche de l'appli** : sur [App Store Connect](https://appstoreconnect.apple.com/apps), **+** > *Nouvelle app*. Plateforme iOS, nom au choix (il doit être libre sur l'App Store, par exemple `Horloge F900e Bruno`), langue française, l'identifiant de l'étape 1, SKU au choix. L'appli reste privée : elle ne sera pas publiée, seulement distribuée par TestFlight.
3. **Clé API** : App Store Connect > *Utilisateurs et accès* > *Intégrations* > *Clés API App Store Connect* > *Clés d'équipe* > **+**. Nom `GitHub`, accès **Admin** (nécessaire pour que GitHub crée les certificats de signature). Téléchargez le fichier `AuthKey_XXXX.p8` (une seule fois possible). Notez le **Key ID** et l'**Issuer ID** affichés sur la page.
4. **Team ID** : sur [developer.apple.com > Membership](https://developer.apple.com/account#MembershipDetailsCard), 10 caractères.
5. **Dans GitHub** : repo > *Settings* > *Secrets and variables* > *Actions*.
   - Onglet *Secrets*, **New repository secret** pour chacun : `ASC_KEY_ID` (Key ID), `ASC_ISSUER_ID` (Issuer ID), `APPLE_TEAM_ID` (Team ID), `ASC_KEY_P8` (tout le contenu du fichier `.p8`, ouvert dans un éditeur de texte, lignes `BEGIN` et `END` comprises).
   - Onglet *Variables*, **New repository variable** : `BUNDLE_ID`, l'identifiant de l'étape 1.
6. Sur l'iPhone, installez l'appli **TestFlight** depuis l'App Store.

### Envoyer une version sur l'iPhone
1. Onglet *Actions* du repo > *Appli iPhone* > **Run workflow** (le bouton n'apparaît qu'une fois le workflow présent sur la branche `main`).
2. Après 10 à 20 minutes, la version apparaît dans App Store Connect > l'appli > *TestFlight*. Apple la traite encore quelques minutes.
3. La première fois : *TestFlight* > *Testeurs internes* > **+**, créez un groupe et ajoutez-vous. Vous recevez une invitation à ouvrir dans l'appli TestFlight.
4. Si Apple demande des informations sur le chiffrement, l'appli n'en utilise pas (déjà déclaré dans l'appli).

Les versions TestFlight expirent au bout de 90 jours : relancez simplement le workflow.

## Avec un Mac
Il faut Xcode et un compte développeur Apple.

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
