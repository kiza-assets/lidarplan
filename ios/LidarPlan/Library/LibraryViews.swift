import SwiftUI
import UIKit

// MARK: - Liste des enregistrements

struct ScanListView: View {
    @EnvironmentObject private var store: ScanStore
    @State private var showNewScan = false
    @State private var activeScan: IdentifiedSettings?

    var body: some View {
        NavigationStack {
            Group {
                if store.scans.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(store.scans) { meta in
                            NavigationLink(value: meta.id) { ScanRow(meta: meta) }
                        }
                        .onDelete { idx in idx.map { store.scans[$0] }.forEach(store.delete) }
                    }
                }
            }
            .navigationTitle("LidarPlan")
            .navigationDestination(for: UUID.self) { id in
                if let meta = store.scans.first(where: { $0.id == id }) {
                    ScanDetailView(meta: meta)
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showNewScan = true } label: { Label("Nouveau scan", systemImage: "plus") }
                        .disabled(!DeviceInfo.supportsLiDAR)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !DeviceInfo.supportsLiDAR {
                    Text("Cet appareil n'a pas de LiDAR : consultation et export seulement.")
                        .font(.footnote).padding(10).frame(maxWidth: .infinity)
                        .background(Color.orange.opacity(0.2))
                }
            }
            .refreshable { store.reload() }
        }
        .sheet(isPresented: $showNewScan) {
            NewScanView { settings in
                guard activeScan == nil else { return }
                showNewScan = false
                // Laisse la feuille se fermer avant d'ouvrir la caméra plein écran.
                Diag.shared.log("Démarrer touché : ouverture de l'écran de scan dans 0,35 s")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { activeScan = IdentifiedSettings(settings: settings) }
            }
        }
        .fullScreenCover(item: $activeScan) { item in
            ScanView(settings: item.settings).environmentObject(store)
        }
        .alert("Erreur", isPresented: Binding(get: { store.lastError != nil }, set: { if !$0 { store.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.lastError ?? "") }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.3x3.square").font(.system(size: 56)).foregroundStyle(.secondary)
            Text("Aucun enregistrement").font(.title3.bold())
            Text("Touche + pour scanner une pièce ou un terrain.\nBalaie lentement le sol et les murs : la carte se dessine en direct.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
            Button { showNewScan = true } label: { Label("Nouveau scan", systemImage: "plus") }
                .buttonStyle(.borderedProminent)
                .disabled(!DeviceInfo.supportsLiDAR)
        }
    }
}

private struct IdentifiedSettings: Identifiable {
    let id = UUID()
    let settings: ScanSettings
}

struct ScanRow: View {
    @EnvironmentObject private var store: ScanStore
    let meta: ScanMeta

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let img = store.previewImage(for: meta) {
                    Image(uiImage: img).resizable().interpolation(.none).scaledToFit()
                } else {
                    Image(systemName: "square.grid.3x3").foregroundStyle(.secondary)
                }
            }
            .frame(width: 56, height: 56)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(meta.name).font(.headline).lineLimit(1)
                Text(meta.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                Text("\(fr(meta.floorArea, 1)) m² · maille \(Int((meta.grid.cellSize * 100).rounded())) cm")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Nouveau scan

struct NewScanView: View {
    var onStart: (ScanSettings) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var cellCm = 10
    @State private var highConfidenceOnly = true
    @State private var maxRange: Float = 3.5
    @State private var startAtZero = true
    @State private var started = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Nom") {
                    TextField(ScanStore.defaultName(for: Date()), text: $name)
                }
                Section {
                    Toggle("Départ au point 0", isOn: $startAtZero)
                } header: {
                    Text("Point 0")
                } footer: {
                    Text("Le scan commence en visant ton point 0 (niveau fini, seuil, repère) à 30–60 cm : la hauteur de ce point devient le 0 de tout le plan. Pour mesurer la dérive, vise-le à nouveau à la fin du scan.")
                }
                Section {
                    Picker("Maille du plan", selection: $cellCm) {
                        Text("10 cm").tag(10)
                        Text("7 cm").tag(7)
                        Text("5 cm").tag(5)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Maille")
                } footer: {
                    Text("Taille d'une case du plan. Chaque case garde la position moyenne exacte de ses points : les hauteurs restent précises au centimètre même en maille de 10 cm. Une maille plus fine donne plus de détail sur les bords, au prix d'un fichier plus lourd.")
                }
                Section {
                    Toggle("Haute confiance seulement", isOn: $highConfidenceOnly)
                    Picker("Portée maximale", selection: $maxRange) {
                        Text("2,5 m").tag(Float(2.5))
                        Text("3,5 m").tag(Float(3.5))
                        Text("5 m").tag(Float(5.0))
                    }
                } header: {
                    Text("Qualité")
                } footer: {
                    Text("Le LiDAR est plus précis de près. Garde 3,5 m sauf pour atteindre un fond éloigné. Désactive « haute confiance » si le sol sombre ou mouillé reste vide.")
                }
                Section("Conseils") {
                    Label("Marque ton point 0 (croix au crayon, ruban) pour pouvoir le viser à nouveau à la fin.", systemImage: "scope")
                    Label("Avance lentement, l'iPhone vers le sol à 1–2 m, puis balaie les murs jusqu'à 2 m.", systemImage: "figure.walk")
                    Label("Grande pièce : fais des boucles qui repassent par des zones déjà scannées, et finis sur le point 0.", systemImage: "arrow.triangle.2.circlepath")
                    Label("Évite le plein soleil direct sur la zone : le LiDAR porte moins loin.", systemImage: "sun.max")
                }
                .font(.footnote)
            }
            .navigationTitle("Nouveau scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Démarrer") {
                        guard !started else { return }
                        started = true
                        onStart(ScanSettings(name: name, cellSize: Float(cellCm) / 100,
                                             minConfidence: highConfidenceOnly ? 2 : 1, maxRange: maxRange,
                                             startAtZero: startAtZero))
                    }
                    .bold()
                    .disabled(started)
                }
            }
        }
    }
}

// MARK: - Détail d'un enregistrement

struct ScanDetailView: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    let meta: ScanMeta
    @State private var shareItem: ShareItem?
    @State private var exporting = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    var body: some View {
        List {
            if let img = store.previewImage(for: meta) {
                Section {
                    Image(uiImage: img).resizable().interpolation(.none).scaledToFit()
                        .frame(maxWidth: .infinity)
                } footer: {
                    Text("Vue de dessus · quadrillage 1 m · barre noire = 1 m · gris foncé = murs")
                }
            }
            Section("Mesures") {
                row("Surface de sol scannée", "\(fr(meta.floorArea, 2)) m²")
                row("Emprise", "\(fr(meta.footprintLength)) × \(fr(meta.footprintWidth)) m")
                row("Écart de hauteur du sol (5–95 %)", "\(Int(((meta.floorHigh - meta.floorLow) * 100).rounded())) cm")
                if let ref = meta.referenceY {
                    row("Sol (5–95 %) par rapport au 0", "\(frSigned(meta.floorLow - ref)) à \(frSigned(meta.floorHigh - ref)) m")
                    row("Point 0", meta.referenceMode == "depart" ? "pris au départ" : "posé pendant le scan")
                }
                if let spread = meta.referenceSpread {
                    row("Précision du 0", "± \(max(1, Int((spread * 500).rounded()))) mm")
                }
                if let dy = meta.closureDY {
                    row("Contrôle du 0 en fin de scan", "\(frSigned(dy * 1000, 0)) mm")
                } else if meta.referenceY != nil {
                    row("Contrôle du 0 en fin de scan", "non fait (dérive inconnue)")
                }
                if let area = meta.wallArea, let cell = meta.wallCell {
                    row("Murs et parois captés", "\(fr(area, 1)) m² (cases de \(Int((cell * 100).rounded())) cm)")
                }
                if let st = meta.stakes, !st.isEmpty {
                    let sums = Stakes.summary(st)
                    let worst = sums.filter { $0.count > 1 }.map(\.drift).max()
                    row("Piquets visés", "\(sums.count) (\(sums.map(\.name).joined(separator: ", ")))"
                        + (worst.map { " · revus : écart max \(Int(($0 * 1000).rounded())) mm" } ?? ""))
                }
            }
            Section("Enregistrement") {
                row("Date", meta.createdAt.formatted(date: .long, time: .shortened))
                row("Durée", "\(Int(meta.durationSeconds / 60)) min \(Int(meta.durationSeconds) % 60) s")
                row("Maille", "\(Int((meta.grid.cellSize * 100).rounded())) cm × \(Int((meta.grid.layerHeight * 100).rounded())) cm")
                row("Points LiDAR intégrés", meta.pointCount.formatted())
                row("Cases enregistrées", meta.voxelCount.formatted())
                row("Maillage ARKit", meta.hasMesh ? "oui (mesh.obj)" : "non")
                row("Appareil", meta.device)
            }
            Section("Fichiers") {
                ForEach(store.files(for: meta), id: \.name) { f in
                    row(f.name, ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file))
                }
            }
            Section {
                Button {
                    exportZip()
                } label: {
                    HStack {
                        Label("Exporter (.zip)", systemImage: "square.and.arrow.up")
                        if exporting { Spacer(); ProgressView() }
                    }
                }
                .disabled(exporting)
                Button { newName = meta.name; renaming = true } label: { Label("Renommer", systemImage: "pencil") }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Supprimer", systemImage: "trash") }
            } footer: {
                Text("Le .zip contient scan.json (pour le serveur), points.ply, mesh.obj, floor.csv et l'aperçu. Envoie-le sur le Mac par AirDrop.")
            }
        }
        .navigationTitle(meta.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareItem) { item in ActivityView(items: [item.url]) }
        .alert("Renommer", isPresented: $renaming) {
            TextField("Nom", text: $newName)
            Button("Annuler", role: .cancel) {}
            Button("OK") { store.rename(meta, to: newName) }
        }
        .confirmationDialog("Supprimer « \(meta.name) » ?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                store.delete(meta)
                dismiss()
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func exportZip() {
        exporting = true
        let meta = self.meta
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try store.makeZip(for: meta) }
            DispatchQueue.main.async {
                exporting = false
                switch result {
                case .success(let url): shareItem = ShareItem(url: url)
                case .failure(let error): store.lastError = "Export impossible : \(error.localizedDescription)"
                }
            }
        }
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
