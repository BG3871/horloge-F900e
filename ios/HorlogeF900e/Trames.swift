// Trames Bluetooth de l'heure de l'écran ERGO920 et sécurités du réglage.
// Mêmes valeurs que esp32/src/main.cpp et outils/ble_heure.py (voir docs/protocole.md).
import Foundation
import CoreBluetooth

enum Trames {
    static let nomEcran = "ERGO920"
    static let ecriture = CBUUID(string: "E2840002-B992-E303-E0A9-FF0E24DCCBFF")
    static let notification = CBUUID(string: "E2840003-B992-E303-E0A9-FF0E24DCCBFF")

    static let lire: [UInt8] = [0x01, 0x04, 0x00, 0x00, 0x00, 0x06]          // lecture de l'heure
    static let enteteRegler: [UInt8] = [0x02, 0x04, 0x00, 0x00, 0x00, 0x01]  // SET_TIME, suivi de 4 octets

    /// Liste blanche : seules la lecture de l'heure et SET_TIME (+ 4 octets) peuvent partir vers l'écran.
    static func autorisee(_ trame: [UInt8]) -> Bool {
        trame == lire || (trame.count == 10 && Array(trame.prefix(6)) == enteteRegler)
    }

    static func regler(_ valeur: Int64) -> [UInt8] {
        let v = UInt32(truncatingIfNeeded: valeur)
        return enteteRegler + (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) }
    }

    /// Notifications composées uniquement de FF : à ignorer.
    static func estRemplissage(_ donnees: [UInt8]) -> Bool {
        !donnees.isEmpty && donnees.allSatisfy { $0 == 0xFF }
    }

    /// Valeur d'heure d'une réponse à la lecture, ou nil si la réponse ne correspond pas.
    static func decoderHeure(_ reponse: [UInt8]) -> Int64? {
        guard reponse.count >= 10, Array(reponse.prefix(6)) == lire else { return nil }
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(reponse[6 + i]) << (8 * UInt32(i)) }  // octet de poids faible en premier
        return Int64(Int32(bitPattern: v))
    }

    /// Format de l'écran : secondes depuis 1970 de l'heure murale locale (heure d'été comprise), sans fuseau.
    static func heureEcran(_ date: Date = Date()) -> Int64 {
        Int64(floor(date.timeIntervalSince1970)) + Int64(TimeZone.current.secondsFromGMT(for: date))
    }

    /// Valeur de l'écran en texte lisible (l'heure murale est traitée comme de l'UTC pour l'affichage).
    static func texte(_ valeur: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(valeur)))
    }

    static func hex(_ octets: [UInt8]) -> String {
        octets.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}

/// Mêmes garde-fous que l'ESP32.
enum Securites {
    static let seuil: Int64 = 20            // en dessous, on n'écrit rien (l'écran n'affiche que les minutes)
    static let ecartMax: Int64 = 7200       // au-delà : mauvais fuseau probable, pas une dérive
    static let ecartVerifie: Int64 = 2      // tolérance de la relecture
    static let annees = 2026...2035
    static let reglagesMaxJour = 3

    private static let cleJour = "reglagesJour"
    private static let cleNombre = "reglagesNombre"

    private static var jour: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    static var reglagesAujourdhui: Int {
        let d = UserDefaults.standard
        return d.string(forKey: cleJour) == jour ? d.integer(forKey: cleNombre) : 0
    }

    static func compterReglage() {
        let n = reglagesAujourdhui + 1
        UserDefaults.standard.set(jour, forKey: cleJour)
        UserDefaults.standard.set(n, forKey: cleNombre)
    }

    /// Raison de ne pas régler, ou nil si le réglage est permis.
    static func refus(ecart: Int64, cible: Date) -> String? {
        if abs(ecart) < seuil { return "écart inférieur à \(seuil) s : rien à régler" }
        if abs(ecart) > ecartMax { return "réglage refusé : écart de plus de 2 h (mauvais fuseau ?)" }
        let annee = Calendar.current.component(.year, from: cible)
        if !annees.contains(annee) { return "réglage refusé : année \(annee) hors de 2026–2035" }
        if reglagesAujourdhui >= reglagesMaxJour { return "réglage refusé : déjà \(reglagesMaxJour) réglages aujourd'hui" }
        return nil
    }
}
