import SwiftUI

struct ContentView: View {
    @StateObject private var client = ErgoClient()
    @State private var confirmerReglage = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                TimelineView(.periodic(from: .now, by: 1)) { contexte in
                    Text(contexte.date, format: .dateTime.hour().minute().second())
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                if let ecart = client.dernierEcart {
                    Text("Dernier écart mesuré : \(ecart >= 0 ? "+" : "")\(ecart) s")
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    Button("Lire l'heure") { client.lancer(.lire) }
                        .buttonStyle(.borderedProminent)
                    Button("Régler") { confirmerReglage = true }
                        .buttonStyle(.bordered)
                }
                .disabled(client.occupe || !client.bluetoothPret)

                if client.occupe { ProgressView() }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Réglage automatique", isOn: $client.modeAuto)
                    if client.modeAuto {
                        Text(client.etatAuto)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("À chaque allumage du vélo, l'appli vérifie l'heure et la règle si besoin, même fermée.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

                journal
            }
            .padding()
            .navigationTitle("Horloge F900e")
            .toolbar {
                Menu {
                    Button("Diagnostic de la liaison") { client.diagnostic() }
                    ShareLink("Partager le journal", item: client.journalTexte)
                    Button("Oublier l'écran") { client.oublierEcran() }
                    Button("Effacer le journal", role: .destructive) { client.effacerJournal() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
            .confirmationDialog("Régler l'écran sur l'heure de l'iPhone ?", isPresented: $confirmerReglage,
                                titleVisibility: .visible) {
                Button("Régler") { client.lancer(.regler) }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("L'heure est d'abord lue. Le réglage n'a lieu que si l'écart dépasse 20 s, puis il est vérifié par une relecture.")
            }
        }
    }

    private var journal: some View {
        ScrollViewReader { defilement in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(client.journal.enumerated()), id: \.offset) { indice, ligne in
                        Text(ligne)
                            .font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(indice)
                    }
                }
                .padding(8)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            .onChange(of: client.journal.count) { _, n in
                if n > 0 { defilement.scrollTo(n - 1, anchor: .bottom) }
            }
        }
    }
}
