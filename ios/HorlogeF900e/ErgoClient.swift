// Connexion Bluetooth à l'écran ERGO920 : lecture de l'heure, réglage vérifié, journal.
// Prototype au premier plan : une opération à la fois, lancée par un bouton.
import Foundation
import CoreBluetooth

final class ErgoClient: NSObject, ObservableObject {
    enum Operation { case lire, regler }

    @Published private(set) var journal: [String] = []
    @Published private(set) var occupe = false
    @Published private(set) var bluetoothPret = false
    @Published private(set) var dernierEcart: Int64?

    private var central: CBCentralManager!
    private var ecran: CBPeripheral?
    private var carEcriture: CBCharacteristic?
    private var carNotif: CBCharacteristic?
    private var operation: Operation?
    private var abonnementDemande = false
    private var servicesRestants = 0
    private var minuteur: DispatchWorkItem?
    private var attenteReponse: (([UInt8]) -> Void)?

    private let defaults = UserDefaults.standard
    private let cleIdentifiant = "identifiantEcran"  // identifiant iOS de l'écran (pas son adresse)
    private let cleService = "serviceEcran"          // service qui porte les deux caractéristiques

    private lazy var fichierJournal: URL = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("journal.txt")

    override init() {
        super.init()
        chargerJournal()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    var journalTexte: String { journal.joined(separator: "\n") }

    // MARK: - Actions de l'interface

    func lancer(_ op: Operation) {
        guard !occupe else { return }
        guard central.state == .poweredOn else {
            noter("Bluetooth indisponible : \(texteEtat(central.state))")
            return
        }
        occupe = true
        operation = op
        noter(op == .lire ? "— Lecture de l'heure —" : "— Réglage de l'heure —")
        trouverEcran()
    }

    /// Ce que voit l'iPhone : utile pour tester la cohabitation avec l'appli Decathlon.
    func diagnostic() {
        noter("— Diagnostic —")
        noter("Bluetooth : \(texteEtat(central.state))")
        noter("écran mémorisé : \(defaults.string(forKey: cleIdentifiant) ?? "aucun")")
        guard let s = defaults.string(forKey: cleService) else {
            noter("service de l'écran pas encore connu : faites d'abord une lecture réussie")
            return
        }
        noter("service de l'heure : \(s)")
        guard central.state == .poweredOn else { return }
        let connectes = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: s)])
        if connectes.isEmpty {
            noter("aucun écran connecté à l'iPhone en ce moment")
        } else {
            for p in connectes {
                noter("connecté à l'iPhone (par cette appli ou une autre) : \(p.name ?? "?") \(p.identifier.uuidString)")
            }
        }
    }

    func oublierEcran() {
        defaults.removeObject(forKey: cleIdentifiant)
        defaults.removeObject(forKey: cleService)
        noter("écran oublié par l'appli (l'appairage iOS reste dans Réglages > Bluetooth)")
    }

    func effacerJournal() {
        journal = []
        try? FileManager.default.removeItem(at: fichierJournal)
    }

    // MARK: - Déroulé d'une opération

    private func trouverEcran() {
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
        if let s = defaults.string(forKey: cleIdentifiant), let id = UUID(uuidString: s),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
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
        guard operation == .regler else {
            terminer("lecture réussie")
            return
        }

        // SET_TIME au début d'une seconde à venir, comme ble_heure.py
        let maintenant = Date().timeIntervalSince1970
        let cibleDate = Date(timeIntervalSince1970: floor(maintenant) + 2)
        if let refus = Securites.refus(ecart: ecart, cible: cibleDate) {
            terminer(refus)
            return
        }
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
                    let ecart = valeur - Trames.heureEcran()
                    self.dernierEcart = ecart
                    self.noter("relecture : écran = \(Trames.texte(valeur)), écart = \(self.signe(ecart)) s")
                    if abs(ecart) <= Securites.ecartVerifie {
                        self.terminer("réglage vérifié")
                    } else {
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
        annulerMinuteur()
        attenteReponse = nil
        if central.isScanning { central.stopScan() }
        if let p = ecran {
            if let c = carNotif, p.state == .connected, c.isNotifying { p.setNotifyValue(false, for: c) }
            // Si une autre appli utilise aussi l'écran, iOS garde sa liaison ouverte.
            central.cancelPeripheralConnection(p)
        }
        ecran = nil
        carEcriture = nil
        carNotif = nil
        abonnementDemande = false
        servicesRestants = 0
    }

    // MARK: - Outils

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
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothPret = central.state == .poweredOn
        noter("Bluetooth : \(texteEtat(central.state))")
        if central.state != .poweredOn { echec("Bluetooth coupé") }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let nom = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        guard occupe, ecran == nil, nom.hasPrefix(Trames.nomEcran) else { return }
        central.stopScan()
        noter("écran trouvé : \(nom) (RSSI \(RSSI) dBm), mémorisé pour les prochaines fois")
        defaults.set(peripheral.identifier.uuidString, forKey: cleIdentifiant)
        connecter(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard occupe, peripheral == ecran else { return }
        noter("connecté, découverte des services…")
        armerMinuteur(30) { [weak self] in
            self?.echec("préparation de la liaison trop longue (fenêtre d'appairage restée ouverte ?)")
        }
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        echec("connexion refusée : \(error?.localizedDescription ?? "raison inconnue")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard occupe, peripheral == ecran else { return }
        echec("l'écran a coupé la connexion (\(error?.localizedDescription ?? "sans raison")). "
              + "Si l'iPhone n'est pas encore appairé : mettre l'écran en mode appairage (bouton bas d'assistance, "
              + "logo Bluetooth qui clignote) puis relancer.")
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
            noter("caractéristiques trouvées, activation des notifications…")
            peripheral.setNotifyValue(true, for: notif)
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
        if characteristic.isNotifying { liaisonPrete() }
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
