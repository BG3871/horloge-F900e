// Remise à l'heure automatique de l'écran ERGO920 : Wi-Fi + NTP, écoute Bluetooth passive de l'écran, lecture de l'heure à chaque
// allumage et réglage (SET_TIME) si l'écart dépasse le seuil, appairage à la demande (appui long
// sur BOOT), journal conservé en mémoire flash. Voir README.md.
#include <Arduino.h>
#include <WiFi.h>
#include <esp_sntp.h>
#include <time.h>
#include <stdarg.h>
#include <LittleFS.h>
#include <NimBLEDevice.h>
#include "secrets.h"

static const char *FUSEAU = "CET-1CEST,M3.5.0,M10.5.0/3";  // Paris, heure d'été comprise
// ADRESSE_ECRAN (adresse Bluetooth de VOTRE écran) est définie dans secrets.h.
static const uint32_t DELAI_DISPARITION_MS = 10000;
static volatile time_t derniere_synchro = 0;

// Rempli par la tâche Bluetooth, lu par loop()
static volatile uint32_t derniere_annonce_ms = 0;
static volatile int rssi_ecran = 0;
static volatile bool autre_ergo_vu = false;
static char autre_ergo_adresse[18];

// Appairage
static const int BOUTON_BOOT = 9;  // GPIO9 sur l'ESP32-C3, actif à l'état bas
static const uint32_t APPUI_LONG_MS = 2000;
static const uint32_t FENETRE_APPAIRAGE_MS = 60000;
static const uint32_t ENTRE_ESSAIS_MS = 5000;
static const char *ECRITURE = "e2840002-b992-e303-e0a9-ff0e24dccbff";
static const char *NOTIF = "e2840003-b992-e303-e0a9-ff0e24dccbff";
static const uint8_t LIRE[6] = {0x01, 0x04, 0x00, 0x00, 0x00, 0x06};  // GET_DISPLAY_TIME_RAW
static const uint8_t REGLER[6] = {0x02, 0x04, 0x00, 0x00, 0x00, 0x01};  // SET_TIME, suivi de 4 octets

// Réglage. false : lecture seule (l'heure est lue et notée, jamais écrite).
static const bool REGLAGE_ACTIF = true;
static const int64_t SEUIL_S = 20;             // en dessous, on n'écrit rien
static const int64_t ECART_MAX_S = 7200;       // au-delà : erreur probable, pas une dérive
static const time_t NTP_MAX_AGE_S = 86400;     // heure de référence trop vieille : lecture seule
static const int64_t ECART_VERIFIE_S = 2;      // relecture acceptée
static const int REGLAGES_MAX_JOUR = 3;        // en mémoire vive : remis à 0 au redémarrage

// Réponse de l'écran, remplie par la tâche Bluetooth
static uint8_t reponse[20];
static volatile size_t taille_reponse = 0;

// Diagnostic des connexions (échecs « connexion non chiffrée » du 2026-12-05 17:32)
static uint32_t ecran_vu_ms = 0;  // instant de la première annonce de cet allumage
static volatile bool deconnexion_vue = false, auth_vue = false, auth_chiffre = false, auth_enregistre = false;
static volatile int raison_deconnexion = 0;

// Journal en flash : relu au démarrage, donc à chaque branchement du PC (qui redémarre la carte)
static const char *JOURNAL = "/journal.txt";
static const char *JOURNAL_ANCIEN = "/journal.old";
static const size_t JOURNAL_MAX = 200000;

// Format de l'écran : secondes depuis 1970 de l'heure murale locale, sans fuseau
// (docs/protocole.md). Même calcul que maintenant_compteur() de outils/ble_heure.py.
static int64_t heure_ecran(time_t t) {
  struct tm l;
  localtime_r(&t, &l);
  // Jours depuis le 1970-01-01 (algorithme days_from_civil de H. Hinnant)
  int y = l.tm_year + 1900 - (l.tm_mon < 2);
  int m = l.tm_mon + 1;
  int era = (y >= 0 ? y : y - 399) / 400;
  int yoe = y - era * 400;
  int doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + l.tm_mday - 1;
  int doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  int64_t jours = (int64_t)era * 146097 + doe - 719468;
  return jours * 86400 + l.tm_hour * 3600 + l.tm_min * 60 + l.tm_sec;
}

static void synchro_faite(struct timeval *tv) {
  derniere_synchro = tv->tv_sec;  // noté dans le journal par loop() (pas d'écriture flash ici)
}

// Heure locale pour préfixer le journal ; temps depuis le démarrage tant que NTP n'a pas répondu
static const char *horodatage() {
  static char texte[32];
  if (derniere_synchro == 0) {
    snprintf(texte, sizeof texte, "[démarrage +%lu s]", (unsigned long)(millis() / 1000));
    return texte;
  }
  time_t t = time(nullptr);
  struct tm l;
  localtime_r(&t, &l);
  strftime(texte, sizeof texte, "%Y-%m-%d %H:%M:%S %Z", &l);
  return texte;
}

// Un événement : sur le port USB et à la fin du journal en flash. Appelé depuis loop() seulement.
static void journal(const char *format, ...) {
  char message[320];
  va_list args;
  va_start(args, format);
  vsnprintf(message, sizeof message, format, args);
  va_end(args);
  char ligne[360];
  snprintf(ligne, sizeof ligne, "%s %s", horodatage(), message);
  Serial.println(ligne);

  File f = LittleFS.open(JOURNAL, FILE_APPEND);
  if (!f) {
    Serial.println("!! journal en flash inaccessible");
    return;
  }
  f.println(ligne);
  size_t taille = f.size();
  f.close();
  if (taille > JOURNAL_MAX) {
    LittleFS.remove(JOURNAL_ANCIEN);
    LittleFS.rename(JOURNAL, JOURNAL_ANCIEN);
  }
}

static void afficher_fichier(const char *chemin) {
  File f = LittleFS.open(chemin, FILE_READ);
  if (!f) return;
  Serial.printf("===== %s (%u octets) =====\n", chemin, (unsigned)f.size());
  uint8_t tampon[256];
  while (size_t n = f.read(tampon, sizeof tampon)) Serial.write(tampon, n);
  f.close();
}

class Ecoute : public NimBLEScanCallbacks {
  void onResult(const NimBLEAdvertisedDevice *appareil) override {
    std::string adresse = appareil->getAddress().toString();
    if (strcasecmp(adresse.c_str(), ADRESSE_ECRAN) == 0) {  // majuscules ou minuscules
      rssi_ecran = appareil->getRSSI();
      derniere_annonce_ms = millis();
    } else if (!autre_ergo_vu && appareil->getName() == "ERGO920") {
      // Diagnostic : l'écran changerait-il d'adresse ? (le nom n'est visible que s'il est dans l'annonce)
      strncpy(autre_ergo_adresse, adresse.c_str(), sizeof autre_ergo_adresse - 1);
      autre_ergo_vu = true;
    }
  }
};
static Ecoute ecoute;

// Appelé par la tâche Bluetooth : ne fait que noter, loop() écrit le journal.
class SuiviClient : public NimBLEClientCallbacks {
  void onDisconnect(NimBLEClient *, int raison) override {
    raison_deconnexion = raison;
    deconnexion_vue = true;
  }
  void onAuthenticationComplete(NimBLEConnInfo &info) override {
    auth_chiffre = info.isEncrypted();
    auth_enregistre = info.isBonded();
    auth_vue = true;
  }
};
static SuiviClient suivi;

static void notification(NimBLERemoteCharacteristic *, uint8_t *donnees, size_t taille, bool) {
  bool que_des_ff = true;  // trames FF…FF ignorées, comme l'appli et ble_heure.py
  for (size_t i = 0; i < taille; i++) que_des_ff &= donnees[i] == 0xFF;
  if (que_des_ff || taille_reponse != 0) return;
  size_t n = taille < sizeof reponse ? taille : sizeof reponse;
  memcpy(reponse, donnees, n);
  taille_reponse = n;
}

// Liste blanche : seules la lecture de l'heure et SET_TIME (+ 4 octets) peuvent partir vers l'écran.
static bool envoyer(NimBLERemoteCharacteristic *ecriture, const uint8_t *trame, size_t taille) {
  bool lecture = taille == sizeof LIRE && memcmp(trame, LIRE, sizeof LIRE) == 0;
  bool reglage = taille == sizeof REGLER + 4 && memcmp(trame, REGLER, sizeof REGLER) == 0;
  if (!lecture && !reglage) {
    journal("trame refusée par la liste blanche");
    return false;
  }
  taille_reponse = 0;
  return ecriture->writeValue(trame, taille, true);
}

// Envoie la lecture et attend la réponse. Faux (et noté dans le journal) en cas d'échec.
static bool lire_valeur(NimBLERemoteCharacteristic *ecriture, int32_t *valeur) {
  if (!envoyer(ecriture, LIRE, sizeof LIRE)) {
    journal("échec : écriture de la lecture refusée par l'écran");
    return false;
  }
  uint32_t debut = millis();
  while (taille_reponse == 0 && millis() - debut < 3000) delay(10);  // délai de ble_heure.py
  if (taille_reponse < 10 || memcmp(reponse, LIRE, 6) != 0) {
    journal("échec : pas de réponse valable en 3 s (%u octets)", (unsigned)taille_reponse);
    return false;
  }
  *valeur = (int32_t)(reponse[6] | reponse[7] << 8 | reponse[8] << 16 | (uint32_t)reponse[9] << 24);
  return true;
}

// SET_TIME au début de la seconde suivante, comme ble_heure.py, puis relecture 2 s après.
// Vrai si l'heure relue est à ±2 s de NTP.
static bool regler_et_verifier(NimBLERemoteCharacteristic *ecriture) {
  struct timeval tv;
  gettimeofday(&tv, nullptr);
  time_t cible_t = tv.tv_sec + 1;
  struct tm l;
  localtime_r(&cible_t, &l);
  if (l.tm_year + 1900 < 2026 || l.tm_year + 1900 > 2035) {
    journal("réglage refusé : année %d hors de 2026–2035", l.tm_year + 1900);
    return false;
  }
  int32_t cible = (int32_t)heure_ecran(cible_t);
  uint8_t trame[sizeof REGLER + 4];
  memcpy(trame, REGLER, sizeof REGLER);
  for (int i = 0; i < 4; i++) trame[sizeof REGLER + i] = (uint32_t)cible >> (8 * i);
  delay((1000000 - tv.tv_usec) / 1000);
  // L'écran ne répond pas à SET_TIME (docs/protocole.md) : seule la relecture fait foi.
  if (!envoyer(ecriture, trame, sizeof trame)) {
    journal("échec : SET_TIME refusé par l'écran");
    return false;
  }
  journal("SET_TIME envoyé : %ld", (long)cible);
  delay(2000);
  int32_t valeur;
  if (!lire_valeur(ecriture, &valeur)) return false;
  int64_t ecart = valeur - heure_ecran(time(nullptr));
  journal("relecture : écran = %ld, écart = %+lld s", (long)valeur, (long long)ecart);
  return llabs(ecart) <= ECART_VERIFIE_S;
}

// Lit l'heure sur une connexion déjà chiffrée, note l'écart avec NTP et règle l'écran si besoin.
// Vrai si la lecture a réussi (qu'un réglage ait eu lieu ou non).
static bool lire_heure(NimBLEClient *client) {
  static int jour_compte = -1, reglages_du_jour = 0;
  NimBLERemoteCharacteristic *ecriture = nullptr, *notif = nullptr;
  for (NimBLERemoteService *service : client->getServices(true)) {
    if (!ecriture) ecriture = service->getCharacteristic(ECRITURE);
    if (!notif) notif = service->getCharacteristic(NOTIF);
  }
  if (!ecriture || !notif) {
    journal("échec : caractéristiques de l'écran introuvables");
    return false;
  }
  if (!notif->subscribe(true, notification)) {
    journal("échec : abonnement aux notifications refusé");
    return false;
  }
  int32_t valeur;
  if (!lire_valeur(ecriture, &valeur)) return false;
  if (derniere_synchro == 0) {
    journal("lecture : écran = %ld, pas de NTP, écart inconnu", (long)valeur);
    return true;
  }
  time_t t = time(nullptr);
  int64_t attendu = heure_ecran(t);
  int64_t ecart = valeur - attendu;
  journal("lecture : écran = %ld, attendu (NTP) = %lld, écart = %+lld s", (long)valeur,
          (long long)attendu, (long long)ecart);

  if (!REGLAGE_ACTIF || llabs(ecart) < SEUIL_S) return true;
  if (t - derniere_synchro > NTP_MAX_AGE_S) {
    journal("réglage refusé : dernière synchro NTP il y a %ld s", (long)(t - derniere_synchro));
    return true;
  }
  if (llabs(ecart) > ECART_MAX_S) {
    journal("réglage refusé : écart de plus de 2 h, à examiner (fuseau ? réglage manuel ?)");
    return true;
  }
  struct tm l;
  localtime_r(&t, &l);
  int jour = (l.tm_year + 1900) * 1000 + l.tm_yday;
  if (jour != jour_compte) {
    jour_compte = jour;
    reglages_du_jour = 0;
  }
  for (int essai = 1; essai <= 2; essai++) {  // un essai + un seul nouvel essai
    if (reglages_du_jour >= REGLAGES_MAX_JOUR) {
      journal("réglage refusé : déjà %d réglages aujourd'hui", reglages_du_jour);
      return true;
    }
    reglages_du_jour++;
    if (regler_et_verifier(ecriture)) {
      journal("réglage vérifié (essai %d)", essai);
      return true;
    }
  }
  journal("échec du réglage après 2 essais, abandon jusqu'au prochain allumage");
  return true;
}

// Une tentative : connexion, chiffrement (appairage s'il n'existe pas encore), lecture,
// déconnexion. Vrai si la lecture a réussi.
static bool connecter_et_lire() {
  NimBLEScan *scan = NimBLEDevice::getScan();
  scan->stop();
  Serial.printf("%s connexion à l'écran…\n", horodatage());
  NimBLEClient *client = NimBLEDevice::createClient();
  client->setClientCallbacks(&suivi, false);
  client->setConnectTimeout(5000);
  deconnexion_vue = false;
  raison_deconnexion = 0;
  auth_vue = false;
  bool connecte = false, reussi = false;
  if (!client->connect(NimBLEAddress(ADRESSE_ECRAN, BLE_ADDR_PUBLIC))) {
    journal("échec : connexion impossible");
  } else {
    connecte = true;
    bool securise = client->secureConnection();
    // secureConnection() peut répondre avant la fin du chiffrement quand l'écran l'a déjà lancé
    // lui-même (diagnostic du 2026-12-05 17:56) : on attend qu'il soit réellement en place.
    uint32_t debut_attente = millis();
    while (securise && client->isConnected() && !client->getConnInfo().isEncrypted() &&
           millis() - debut_attente < 3000)
      delay(10);
    // Relevé avant notre propre déconnexion, qui déclenche aussi onDisconnect
    journal("diag : %lu ms après la 1re annonce | sécurisation %s | attente chiffrement %lu ms | "
            "encore connecté %s | chiffré %s | auth reçue %s (chiffré %s, enregistré %s) | erreur %d | "
            "coupure par l'écran %s (raison 0x%X)",
            (unsigned long)(millis() - ecran_vu_ms), securise ? "oui" : "non",
            (unsigned long)(millis() - debut_attente),
            client->isConnected() ? "oui" : "non", client->getConnInfo().isEncrypted() ? "oui" : "non",
            auth_vue ? "oui" : "non", auth_chiffre ? "oui" : "non", auth_enregistre ? "oui" : "non",
            client->getLastError(), deconnexion_vue ? "oui" : "non", raison_deconnexion);
    if (!securise) {
      journal("échec : chiffrement refusé (appairage perdu ? écran pas en mode appairage ?)");
    } else if (!client->getConnInfo().isEncrypted()) {
      journal("échec : connexion non chiffrée");
    } else {
      reussi = lire_heure(client);
    }
  }
  if (client->isConnected()) client->disconnect();
  NimBLEDevice::deleteClient(client);
  Serial.printf("%s déconnecté | appairages enregistrés : %d\n", horodatage(), NimBLEDevice::getNumBonds());
  // Pendant la connexion, l'écran n'annonce plus : sans ceci, une connexion longue
  // le ferait croire éteint, puis rallumé, et déclencherait une nouvelle lecture.
  if (connecte) derniere_annonce_ms = millis();
  scan->start(0, false, true);
  return reussi;
}

void setup() {
  Serial.begin(115200);
  while (!Serial && millis() < 3000) {}  // laisse au PC le temps d'ouvrir le port
  if (!LittleFS.begin(true)) Serial.println("!! système de fichiers flash inutilisable");
  afficher_fichier(JOURNAL_ANCIEN);
  afficher_fichier(JOURNAL);
  Serial.println("===== fin du journal =====");

  WiFi.mode(WIFI_STA);
  WiFi.begin(WIFI_NOM, WIFI_MOT_DE_PASSE);
  sntp_set_time_sync_notification_cb(synchro_faite);
  configTzTime(FUSEAU, "pool.ntp.org");

  pinMode(BOUTON_BOOT, INPUT_PULLUP);
  NimBLEDevice::init("");
  NimBLEDevice::setSecurityAuth(true, false, true);  // enregistré, sans code, connexion sécurisée
  NimBLEDevice::setSecurityIOCap(BLE_HS_IO_NO_INPUT_OUTPUT);
  journal("démarrage — %s | appairages enregistrés : %d",
          REGLAGE_ACTIF ? "réglage actif" : "lecture seule", NimBLEDevice::getNumBonds());
  NimBLEScan *scan = NimBLEDevice::getScan();
  scan->setScanCallbacks(&ecoute, true);  // true : chaque annonce, pas seulement la première
  scan->setActiveScan(false);             // passive : n'émet rien
  scan->setMaxResults(0);                 // ne garde rien en mémoire
  scan->start(0, false, true);            // sans fin
}

void loop() {
  static bool ecran_present = false;
  static bool autre_ergo_signale = false;
  static bool ntp_note = false;
  static uint32_t dernier_etat = 0;
  // Lecture automatique : 2 essais au plus par allumage (un essai + un nouvel essai)
  static int essais_restants = 0;
  static uint32_t dernier_essai = 0;

  if (derniere_synchro != 0 && !ntp_note) {
    ntp_note = true;
    journal("NTP : première synchronisation");
  }

  uint32_t annonce = derniere_annonce_ms;
  bool present = annonce != 0 && millis() - annonce < DELAI_DISPARITION_MS;
  if (present && !ecran_present) {
    journal("écran vu (RSSI %d dBm)", rssi_ecran);
    ecran_vu_ms = millis();
    essais_restants = 2;
    dernier_essai = 0;
  } else if (!present && ecran_present) {
    journal("écran disparu (dernière annonce il y a %lu s)", (unsigned long)((millis() - annonce) / 1000));
    essais_restants = 0;
  }
  ecran_present = present;

  // Appui long sur BOOT : fenêtre d'appairage de 60 s
  static uint32_t debut_appui = 0, fin_fenetre = 0;
  static bool fenetre_ouverte = false;
  if (digitalRead(BOUTON_BOOT) == LOW) {
    if (debut_appui == 0) debut_appui = millis();
    if (!fenetre_ouverte && millis() - debut_appui >= APPUI_LONG_MS) {
      fenetre_ouverte = true;
      fin_fenetre = millis() + FENETRE_APPAIRAGE_MS;
      dernier_essai = 0;
      journal("mode appairage ouvert pour 60 s");
    }
  } else {
    debut_appui = 0;
  }
  if (fenetre_ouverte && (int32_t)(millis() - fin_fenetre) >= 0) {
    fenetre_ouverte = false;
    journal("mode appairage fermé (60 s écoulées)");
  }

  bool essai_du = dernier_essai == 0 || millis() - dernier_essai >= ENTRE_ESSAIS_MS;
  if (present && essai_du && (fenetre_ouverte || essais_restants > 0)) {
    if (essais_restants > 0) essais_restants--;
    if (connecter_et_lire()) {
      essais_restants = 0;  // plus rien jusqu'au prochain allumage
      if (fenetre_ouverte) {
        fenetre_ouverte = false;
        journal("appairage et lecture réussis, mode appairage fermé");
      }
    } else if (essais_restants == 0 && !fenetre_ouverte) {
      journal("abandon jusqu'au prochain allumage");
    }
    dernier_essai = millis();
  }

  if (autre_ergo_vu && !autre_ergo_signale) {
    journal("ERGO920 vu à une autre adresse : %s", autre_ergo_adresse);
    autre_ergo_signale = true;
  }

  if (dernier_etat == 0 || millis() - dernier_etat >= 10000) {
    dernier_etat = millis();
    const char *wifi = WiFi.status() == WL_CONNECTED ? "connecté" : "non connecté";
    if (derniere_synchro == 0) {
      Serial.printf("Wi-Fi %s | en attente de NTP\n", wifi);
    } else {
      time_t t = time(nullptr);
      Serial.printf("%s | heure écran attendue = %lld | synchro NTP il y a %ld s | Wi-Fi %s",
                    horodatage(), heure_ecran(t), (long)(t - derniere_synchro), wifi);
      if (ecran_present) Serial.printf(" | écran présent, RSSI %d dBm\n", rssi_ecran);
      else Serial.println(" | écran absent");
    }
  }
  delay(100);
}
