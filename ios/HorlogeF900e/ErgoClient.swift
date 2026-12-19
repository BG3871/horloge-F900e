// Connexion Bluetooth à l'écran ERGO920 : lecture de l'heure, réglage vérifié, journal.
// Deux façons de travailler :
// - au premier plan, par les boutons Lire / Régler ;
// - en mode automatique : une connexion « en attente » vers l'écran reste ouverte auprès d'iOS.
//   Dès que l'écran s'allume à portée, iOS connecte l'iPhone et réveille l'appli (même en
//   arrière-plan, ou relancée par iOS) ; l'appli lit l'heure et la règle si besoin, puis garde la
//   liaison jusqu'à l'extinction de l'écran, pour ne pas recommencer tant qu'il reste allumé.
import Foundation
import CoreBluetooth
import UIKit
import UserNotifications

final class ErgoClient: NSObject, ObservableObject {
    enum Operation { case lire, regler, auto }

    @Published private(set) var journal: [String] = []
    @Published private(set) var occupe = false
    @Published private(set) var bluetoothPret = false
    @Published private(set) var dernierEcart: Int64?
    @Published private(set) var etatAuto = ""
    @Published var modeAuto: Bool {
        didSet {
            guard modeAuto != oldValue, !ErgoClient.demo else { return }
            defaults.set(modeAuto, forKey: cleModeAuto)
            modeAutoChange()
        }
    }

    private var central: CBCentralManager!
    private var ecran: CBPeripheral?
    private var carEcriture: CBCharacteristic?
    private var carNotif: CBCharacteristic?
    private var operation: Operation?
    private var preparationLancee = false
    private var abonnementDemande = false
    private var servicesRestants = 0
    private var essaisReglage = 0
    private var minuteur: DispatchWorkItem?
    private var attenteReponse: (([UInt8]) -> Void)?
    private var tacheArrierePlan: UIBackgroundTaskIdentifier = .invalid

    private let defaults = UserDefaults.standard
    private let cleIdentifiant = "identifiantEcran"  // identifiant iOS de l'écran (pas son adresse)
    private let cleService = "serviceEcran"          // service qui porte les deux caractéristiques
    private let cleModeAuto = "modeAuto"
    private let identifiantRestauration = "fr.horlogef900e.central"

    private lazy var fichierJournal: URL = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("journal.txt")

    /// Mode démonstration (argument de lancement « -demo ») : journal d'exemple, sans Bluetooth.
    /// Sert uniquement aux captures d'écran de l'App Store, faites sur un simulateur sans Bluetooth.
    static let demo = ProcessInfo.processInfo.arguments.contains("-demo")

    override init() {
        if ErgoClient.demo {
            modeAuto = true
            super.init()
            remplirDemo()
            return
        }
        modeAuto = UserDefaults.standard.bool(forKey: "modeAuto")
        super.init()
        chargerJournal()
        // La clé de restauration permet à iOS de relancer l'appli pour un événement Bluetooth.
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: identifiantRestauration])
    }

    private func remplirDemo() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let debut = Date().addingTimeInterval(-3 * 3600)
        let lignes: [(TimeInterval, String)] = [
            (0, "mode automatique activé"),
            (1, "Bluetooth : actif"),
            (2 * 3600, "— Écran allumé : vérification automatique —"),
            (2 * 3600 + 1, "liaison prête (notifications actives)"),
            (2 * 3600 + 1, "lecture : écart = +47 s"),
            (2 * 3600 + 3, "SET_TIME envoyé"),
            (2 * 3600 + 5, "relecture : écart = +0 s"),
            (2 * 3600 + 5, "réglage vérifié"),
            (2 * 3600 + 1800, "écran éteint ou hors de portée : en attente du prochain allumage"),
        ]
        journal = lignes.map { "\(f.string(from: debut.addingTimeInterval($0.0))) \($0.1)" }
        dernierEcart = 0
        bluetoothPret = true
        etatAuto = "En attente de l'allumage de l'écran"
    }

    var journalTexte: String { journal.joined(separator: "\n") }
    var ecranConnu: Bool { defaults.string(forKey: cleIdentifiant) != nil }

    // MARK: - Actions de l'interface

    func lancer(_ op: Operation) {
        guard !occupe, !ErgoClient.demo else { return }
        guard central.state == .poweredOn else {
            noter("Bluetooth indisponible : \(texteEtat(central.state))")
            return
        }
        commencer(op)
        noter(op == .lire ? "— Lecture de l'heure —" : "— Réglage de l'heure —")
        trouverEcran()
    }

    /// Ce que voit l'iPhone : utile pour tester la cohabitation avec l'appli Decathlon.
    func diagnostic() {
        guard !ErgoClient.demo else { return }
        noter("— Diagnostic —")
        noter("Bluetooth : \(texteEtat(central.state))")
        noter("écran mémorisé : \(defaults.string(forKey: cleIdentifiant) ?? "aucun")")
        noter("mode automatique : \(modeAuto ? "activé" : "désactivé")")
        guard central.state == .poweredOn else { return }
        // L'écran annonce aussi les services standard batterie (180F) et infos de l'appareil (180A)
        var services = [CBUUID(string: "180F"), CBUUID(string: "180A")]
        if let s = defaults.string(forKey: cleService) { services.append(CBUUID(string: s)) }
        let connectes = central.retrieveConnectedPeripherals(withServices: services)
        if connectes.isEmpty {
            noter("aucun écran relié à l'iPhone en ce moment")
        } else {
            for p in connectes {
                let parNous = p == ecran && p.state == .connected
                noter("relié à l'iPhone : \(p.name ?? "?") \(p.identifier.uuidString)"
                      + (parNous ? " (liaison de cette appli)" : " (par cette appli ou une autre)"))
            }
        }
    }

    func oublierEcran() {
        guard !ErgoClient.demo else { return }
        modeAuto = false
        defaults.removeObject(forKey: cleIdentifiant)
        defaults.removeObject(forKey: cleService)
        noter("écran oublié par l'appli (l'appairage iOS reste dans Réglages > Bluetooth)")
        majEtatAuto()
    }

    func effacerJournal() {
        journal = []
        try? FileManager.default.removeItem(at: fichierJournal)
    }

    // MARK: - Mode automatique

    private func modeAutoChange() {
        if modeAuto {
            noter("mode automatique activé")
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            armerAttente()
        } else {
            noter("mode automatique désactivé")
            if !occupe, let p = ecran ?? peripheriqueConnu() {
                central.cancelPeripheralConnection(p)  // annule aussi la connexion en attente
                ecran = nil
            }
            majEtatAuto()
        }
    }

    private func peripheriqueConnu() -> CBPeripheral? {
        guard let s = defaults.string(forKey: cleIdentifiant), let id = UUID(uuidString: s) else { return nil }
        return central.retrievePeripherals(withIdentifiers: [id]).first
    }

    /// Demande à iOS de connecter l'écran dès qu'il apparaît. Sans délai : la demande reste valable
    /// tant qu'elle n'est pas annulée, y compris appli suspendue ou relancée par iOS.
    private func armerAttente() {
        defer { majEtatAuto() }
        guard modeAuto, !occupe, central.state == .poweredOn else { return }
        guard let p = ecran ?? peripheriqueConnu() else {
            noter("mode automatique : faites d'abord une lecture réussie pour mémoriser l'écran")
            return
        }
        ecran = p
        p.delegate = self
        if p.state == .connected { return }  // déjà relié : on attendra la déconnexion
        central.connect(p, options: nil)
    }

    private func majEtatAuto() {
        guard modeAuto else { etatAuto = ""; return }
        if central.state != .poweredOn { etatAuto = "Bluetooth indisponible"; return }
        if !ecranConnu { etatAuto = "Écran pas encore mémorisé : faites une lecture"; return }
        if occupe { etatAuto = "Écran connecté, vérification en cours…"; return }
        if ecran?.state == .connected { etatAuto = "Écran allumé, déjà vérifié"; return }
        etatAuto = "En attente de l'allumage de l'écran"
    }

    // MARK: - Déroulé d'une opération

    private func commencer(_ op: Operation) {
        occupe = true
        operation = op
        essaisReglage = 0
        preparationLancee = false
        if tacheArrierePlan == .invalid {
            // Quelques secondes de plus si l'appli passe en arrière-plan pendant l'opération
            tacheArrierePlan = UIApplication.shared.beginBackgroundTask(withName: "horloge") { [weak self] in
                self?.echec("temps d'arrière-plan épuisé")
            }
        }
        majEtatAuto()
    }

    private func trouverEcran() {
        // 0. Liaison de cette appli déjà ouverte (mode automatique) : on la réutilise.
        if let p = ecran, p.state == .connected {
            noter("écran déjà relié à cette appli")
            preparerLiaison(p)
            return
        }
        // 1. Écran déjà relié à l'iPhone, par exemple par l'appli Decathlon : on partage la liaison.
        if let s = defaults.string(forKey: cleService) {
            let connectes = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: s)])
            if let p = connectes.first {
                noter("écran déjà relié à l'iPhone (\(p.name ?? "?")) : liaison partagée")
                connecter(p)
                return
            }
        }
        // 2. Écran déjà connu : connexion directe, sans recherche.
        if let p = peripheriqueConnu() {
            noter("écran connu, connexion directe…")
            connecter(p)
            return
        }
        // 3. Première fois : recherche par le nom annoncé.
        noter("recherche d'un écran \(Trames.nomEcran) (20 s)…")
        central.scanForPeripherals(withServices: nil, options: nil)
        armerMinuteur(20) { [weak self] in
            self?.echec("aucun écran \(Trames.nomEcran) trouvé en 20 s (vélo allumé ? écran déjà relié à un autre téléphone ?)")
        }
    }

    private func connecter(_ p: CBPeripheral) {
        ecran = p
        p.delegate = self
        armerMinuteur(15) { [weak self] in
            self?.echec("connexion impossible en 15 s (vélo éteint ou trop loin ?)")
        }
        central.connect(p, options: nil)
    }

    /// Liaison établie : découverte des services, puis des deux caractéristiques de l'heure.
    private func preparerLiaison(_ p: CBPeripheral) {
        guard !preparationLancee else { return }
        preparationLancee = true
        carEcriture = nil
        carNotif = nil
        abonnementDemande = false
        armerMinuteur(30) { [weak self] in
            self?.echec("préparation de la liaison trop longue (fenêtre d'appairage restée ouverte ?)")
        }
        p.discoverServices(nil)
    }

    private func liaisonPrete() {
        annulerMinuteur()
        noter("liaison prête (notifications actives)")
        lireHeure { [weak self] valeur in self?.apresLecture(valeur) }
    }

    private func lireHeure(_ suite: @escaping (Int64) -> Void) {
        envoyer(Trames.lire) { [weak self] reponse in
            guard let self else { return }
            guard let valeur = Trames.decoderHeure(reponse) else {
                self.echec("réponse inattendue : \(Trames.hex(reponse))")
                return
            }
            suite(valeur)
        }
    }

    private func apresLecture(_ valeur: Int64) {
        let attendu = Trames.heureEcran()
        let ecart = valeur - attendu
        dernierEcart = ecart
        noter("lecture : écran = \(Trames.texte(valeur)), iPhone = \(Trames.texte(attendu)), écart = \(signe(ecart)) s")
        guard operation == .regler || operation == .auto else {
            terminer("lecture réussie")
            return
        }
        reglerPuisVerifier(ecart: ecart)
    }

    /// SET_TIME au début d'une seconde à venir, comme ble_heure.py, puis relecture 2 s après.
    /// En cas d'échec de la relecture : un seul nouvel essai, comme l'ESP32.
    private func reglerPuisVerifier(ecart: Int64) {
        let maintenant = Date().timeIntervalSince1970
        let cibleDate = Date(timeIntervalSince1970: floor(maintenant) + 2)
        if let refus = Securites.refus(ecart: ecart, cible: cibleDate) {
            terminer(refus)
            return
        }
        essaisReglage += 1
        let delai = cibleDate.timeIntervalSince1970 - maintenant
        DispatchQueue.main.asyncAfter(deadline: .now() + delai) { [weak self] in
            guard let self, self.occupe else { return }
            let cible = Trames.heureEcran(cibleDate)
            let trame = Trames.regler(cible)
            self.noter("SET_TIME envoyé : \(Trames.texte(cible)) (\(Trames.hex(trame)))")
            Securites.compterReglage()
            // L'écran ne répond pas à SET_TIME : seule la relecture fait foi.
            self.envoyer(trame, reponse: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.occupe else { return }
                self.lireHeure { [weak self] valeur in
                    guard let self else { return }
                    let nouvelEcart = valeur - Trames.heureEcran()
                    self.dernierEcart = nouvelEcart
                    self.noter("relecture : écran = \(Trames.texte(valeur)), écart = \(self.signe(nouvelEcart)) s")
                    if abs(nouvelEcart) <= Securites.ecartVerifie {
                        if self.operation == .auto {
                            self.notifier("Écran remis à l'heure", "Il avait \(self.signe(ecart)) s d'écart.")
                        }
                        self.terminer("réglage vérifié")
                    } else if self.essaisReglage < 2 {
                        self.noter("relecture hors tolérance, nouvel essai")
                        self.reglerPuisVerifier(ecart: nouvelEcart)
                    } else {
                        if self.operation == .auto {
                            self.notifier("Réglage de l'écran non vérifié", "Ouvrez l'appli pour voir le journal.")
                        }
                        self.echec("l'heure relue ne correspond pas (écart > \(Securites.ecartVerifie) s)")
                    }
                }
            }
        }
    }

    /// Seul point d'envoi vers l'écran : la liste blanche est vérifiée ici.
    private func envoyer(_ trame: [UInt8], reponse: (([UInt8]) -> Void)?) {
        guard Trames.autorisee(trame) else {
            echec("trame refusée par la liste blanche : \(Trames.hex(trame))")
            return
        }
        guard let p = ecran, let c = carEcriture else {
            echec("pas de liaison avec l'écran")
            return
        }
        attenteReponse = reponse
        if reponse != nil {
            armerMinuteur(3) { [weak self] in self?.echec("pas de réponse de l'écran en 3 s") }
        }
        p.writeValue(Data(trame), for: c, type: .withResponse)
    }

    private func terminer(_ message: String) {
        guard occupe else { return }
        noter(message)
        fin()
    }

    private func echec(_ message: String) {
        guard occupe else { return }
        noter("ÉCHEC : \(message)")
        fin()
    }

    private func fin() {
        occupe = false  // avant la déconnexion, pour qu'elle ne soit pas notée comme un échec
        operation = nil
        preparationLancee = false
        annulerMinuteur()
        attenteReponse = nil
        if central.isScanning { central.stopScan() }
        if let p = ecran {
            if modeAuto && p.state == .connected {
                // On garde la liaison tant que l'écran reste allumé : pas de nouvelle vérification
                // avant qu'il s'éteigne puis se rallume (sa déconnexion réarme l'attente).
            } else {
                if let c = carNotif, p.state == .connected, c.isNotifying { p.setNotifyValue(false, for: c) }
                // Si une autre appli utilise aussi l'écran, iOS garde sa liaison ouverte.
                central.cancelPeripheralConnection(p)
                if !modeAuto { ecran = nil }
            }
        }
        abonnementDemande = false
        servicesRestants = 0
        if modeAuto, ecran?.state != .connected { armerAttente() }
        majEtatAuto()
        if tacheArrierePlan != .invalid {
            UIApplication.shared.endBackgroundTask(tacheArrierePlan)
            tacheArrierePlan = .invalid
        }
    }

    // MARK: - Outils

    private func notifier(_ titre: String, _ texte: String) {
        let contenu = UNMutableNotificationContent()
        contenu.title = titre
        contenu.body = texte
        let requete = UNNotificationRequest(identifier: UUID().uuidString, content: contenu, trigger: nil)
        UNUserNotificationCenter.current().add(requete)
    }

    private func armerMinuteur(_ secondes: TimeInterval, _ action: @escaping () -> Void) {
        minuteur?.cancel()
        let tache = DispatchWorkItem(block: action)
        minuteur = tache
        DispatchQueue.main.asyncAfter(deadline: .now() + secondes, execute: tache)
    }

    private func annulerMinuteur() {
        minuteur?.cancel()
        minuteur = nil
    }

    private func signe(_ n: Int64) -> String { n >= 0 ? "+\(n)" : "\(n)" }

    private func texteEtat(_ etat: CBManagerState) -> String {
        switch etat {
        case .poweredOn: return "actif"
        case .poweredOff: return "désactivé"
        case .unauthorized: return "non autorisé pour cette appli (Réglages > Horloge F900e)"
        case .unsupported: return "non pris en charge"
        case .resetting: return "redémarrage"
        default: return "inconnu"
        }
    }

    fileprivate func noter(_ message: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let ligne = "\(f.string(from: Date())) \(message)"
        journal.append(ligne)
        if journal.count > 1000 { journal.removeFirst(journal.count - 1000) }
        if let donnees = (ligne + "\n").data(using: .utf8) {
            if let h = try? FileHandle(forWritingTo: fichierJournal) {
                h.seekToEndOfFile()
                h.write(donnees)
                try? h.close()
            } else {
                try? donnees.write(to: fichierJournal)
            }
        }
    }

    private func chargerJournal() {
        guard let texte = try? String(contentsOf: fichierJournal, encoding: .utf8) else { return }
        journal = Array(texte.split(separator: "\n").suffix(1000).map(String.init))
    }
}

// MARK: - CBCentralManagerDelegate

extension ErgoClient: CBCentralManagerDelegate {
    /// Appelé quand iOS relance l'appli pour un événement Bluetooth (connexion en attente aboutie…).
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let peripheriques = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        let connu = defaults.string(forKey: cleIdentifiant)
        if let p = peripheriques.first(where: { $0.identifier.uuidString == connu }) ?? peripheriques.first {
            ecran = p
            p.delegate = self
            noter("appli relancée par iOS pour l'écran (\(p.state == .connected ? "connecté" : "en attente"))")
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothPret = central.state == .poweredOn
        noter("Bluetooth : \(texteEtat(central.state))")
        if central.state != .poweredOn {
            echec("Bluetooth coupé")
            majEtatAuto()
            return
        }
        if modeAuto, !occupe, let p = ecran, p.state == .connected {
            // Relancée par iOS alors que l'écran est déjà relié : on fait la vérification.
            demarrerAuto(p)
        } else {
            armerAttente()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let nom = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        guard occupe, ecran?.state != .connected, nom.hasPrefix(Trames.nomEcran) else { return }
        central.stopScan()
        noter("écran trouvé : \(nom) (RSSI \(RSSI) dBm), mémorisé pour les prochaines fois")
        defaults.set(peripheral.identifier.uuidString, forKey: cleIdentifiant)
        connecter(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if occupe {
            guard peripheral == ecran else { return }
            noter("connecté, découverte des services…")
            preparerLiaison(peripheral)
        } else if modeAuto {
            demarrerAuto(peripheral)
        }
    }

    private func demarrerAuto(_ p: CBPeripheral) {
        guard !occupe else { return }
        ecran = p
        p.delegate = self
        commencer(.auto)
        noter("— Écran allumé : vérification automatique —")
        preparerLiaison(p)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if occupe {
            echec("connexion refusée : \(error?.localizedDescription ?? "raison inconnue")")
        } else if modeAuto {
            noter("connexion automatique refusée : \(error?.localizedDescription ?? "raison inconnue")")
            armerAttente()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral == ecran else { return }
        if occupe {
            echec("l'écran a coupé la connexion (\(error?.localizedDescription ?? "sans raison")). "
                  + "Si l'iPhone n'est pas encore appairé : mettre l'écran en mode appairage (bouton bas d'assistance, "
                  + "logo Bluetooth qui clignote) puis relancer.")
        } else if modeAuto {
            noter("écran éteint ou hors de portée : en attente du prochain allumage")
            armerAttente()
        }
    }
}

// MARK: - CBPeripheralDelegate

extension ErgoClient: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard occupe else { return }
        if let error { echec("découverte des services : \(error.localizedDescription)"); return }
        let services = peripheral.services ?? []
        noter("services : \(services.map { $0.uuid.uuidString }.joined(separator: ", "))")
        servicesRestants = services.count
        if services.isEmpty { echec("aucun service trouvé"); return }
        for s in services {
            peripheral.discoverCharacteristics([Trames.ecriture, Trames.notification], for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard occupe else { return }
        servicesRestants -= 1
        for c in service.characteristics ?? [] {
            if c.uuid == Trames.ecriture {
                carEcriture = c
                defaults.set(service.uuid.uuidString, forKey: cleService)
            }
            if c.uuid == Trames.notification { carNotif = c }
        }
        if let notif = carNotif, carEcriture != nil, !abonnementDemande {
            abonnementDemande = true
            if notif.isNotifying {
                liaisonPrete()  // liaison gardée depuis la dernière fois : notifications déjà actives
            } else {
                noter("caractéristiques trouvées, activation des notifications…")
                peripheral.setNotifyValue(true, for: notif)
            }
        } else if servicesRestants <= 0, !abonnementDemande {
            echec("caractéristiques de l'heure introuvables")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard occupe, characteristic.uuid == Trames.notification else { return }
        if let error {
            echec("notifications refusées : \(error.localizedDescription) (appairage refusé ?)")
            return
        }
        // Seulement pendant la préparation (pas de réponse attendue) : évite une double lecture.
        if characteristic.isNotifying, abonnementDemande, attenteReponse == nil { liaisonPrete() }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { echec("écriture refusée par l'écran : \(error.localizedDescription)") }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Trames.notification, let data = characteristic.value else { return }
        let octets = [UInt8](data)
        if Trames.estRemplissage(octets) { return }
        guard let suite = attenteReponse else { return }
        attenteReponse = nil
        annulerMinuteur()
        suite(octets)
    }
}
