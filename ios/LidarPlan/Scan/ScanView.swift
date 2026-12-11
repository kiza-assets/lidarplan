import SwiftUI
import RealityKit
import ARKit

/// Nombres à la française : 1,15
func fr(_ v: Float, _ digits: Int = 2) -> String {
    String(format: "%.\(digits)f", v).replacingOccurrences(of: ".", with: ",")
}

/// Signe explicite pour les hauteurs : +0,12 / −1,15
func frSigned(_ v: Float, _ digits: Int = 2) -> String {
    (v >= 0 ? "+" : "−") + fr(abs(v), digits)
}

struct ARViewContainer: UIViewRepresentable {
    let session: ScanSession

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disablePersonOcclusion,
                              .disableGroundingShadows, .disableCameraGrain]
        session.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct ScanView: View {
    @StateObject private var session: ScanSession
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmCancel = false
    @State private var confirmFinish = false
    @State private var bigMap = false
    @State private var saveError: String?

    init(settings: ScanSettings) {
        _session = StateObject(wrappedValue: ScanSession(settings: settings))
    }

    var body: some View {
        ZStack {
            ARViewContainer(session: session)
                .ignoresSafeArea()

            Crosshair(highlight: session.awaitingZero || session.stakeTarget != nil)

            VStack(spacing: 8) {
                topBar
                aimPanel
                Spacer()
                if session.awaitingZero {
                    zeroPanel
                } else if session.stakeTarget != nil {
                    stakePanel
                } else {
                    bottomBar
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if session.isSaving {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView().tint(.white).scaleEffect(1.4)
                    Text("Enregistrement du scan…").foregroundStyle(.white).font(.headline)
                }
            }
        }
        .statusBarHidden()
        .onAppear {
            Diag.shared.log("écran de scan affiché")
            session.resumeIfStopped()
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            session.stop()
        }
        .confirmationDialog("Contrôle du 0", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Viser le 0 d'abord", role: .cancel) {}
            Button("Terminer quand même") { finishScan() }
        } message: {
            Text("Reviens au-dessus de ton 0 et vise-le avec la croix quelques secondes : l'écart mesuré dit de combien le scan a dérivé. Sans ce contrôle, les cotes du plan ne sont pas garanties.")
        }
        .confirmationDialog("Abandonner ce scan ?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Abandonner sans enregistrer", role: .destructive) {
                session.stop()
                dismiss()
            }
            Button("Continuer le scan", role: .cancel) {}
        }
        .alert("Erreur", isPresented: Binding(get: { session.errorMessage != nil || saveError != nil },
                                              set: { if !$0 { session.errorMessage = nil; saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.errorMessage ?? saveError ?? "")
        }
    }

    // MARK: - Bandeau du haut

    private var topBar: some View {
        HStack(alignment: .top, spacing: 8) {
            Button { confirmCancel = true } label: {
                Image(systemName: "xmark").font(.headline).frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .background(.ultraThinMaterial, in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(session.awaitingZero ? Color.orange : (session.isRecording ? Color.red : Color.gray))
                        .frame(width: 10, height: 10)
                    Text(statusTitle).font(.subheadline.bold())
                    Text(timeString(session.recordingSeconds)).font(.subheadline.monospacedDigit())
                }
                Text(statsLine).font(.caption.monospacedDigit())
                Text(heightLine).font(.caption.monospacedDigit())
                if let line = stakesLine {
                    Text(line).font(.caption.monospacedDigit())
                        .foregroundStyle(stakeDriftTooLarge ? Color.orange : Color.primary)
                }
                Text(session.diagLine).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))

            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            if let msg = session.trackingMessage ?? (session.thermalWarning ? "iPhone chaud : fais une pause" : nil) {
                Text(msg)
                    .font(.footnote.bold())
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.orange.opacity(0.9), in: Capsule())
                    .foregroundStyle(.black)
                    .offset(y: 40)
            }
        }
    }

    private var statusTitle: String {
        if session.sessionEnded { return "Scan terminé" }
        if session.awaitingZero { return "Étape 1 : le point 0" }
        return session.isRecording ? "Scan en cours" : "En pause"
    }

    private var statsLine: String {
        let s = session.stats
        guard s.hasFloor else { return "Vise le sol et balaie lentement" }
        let murs = s.wallArea >= 0.1 ? " · murs \(fr(s.wallArea, 1)) m²" : ""
        return "Sol \(fr(s.floorArea, 1)) m² · emprise \(fr(s.footprintLength)) × \(fr(s.footprintWidth)) m" + murs
    }

    private var heightLine: String {
        let s = session.stats
        guard s.hasFloor else { return "Maille \(Int((session.settings.cellSize * 100).rounded())) cm" }
        let spread = Int(((s.floorHigh - s.floorLow) * 100).rounded())
        if let ref = session.referenceY {
            return "Sol de \(frSigned(s.floorLow - ref)) à \(frSigned(s.floorHigh - ref)) m (écart \(spread) cm)"
        }
        return "Écart de hauteur du sol : \(spread) cm (5–95 %)"
    }

    /// « Piquets (cm / 0) : A +0,2 · B −1,4 (revu 12 mm) » : hauteur lue de chaque tête par rapport au 0.
    /// Les têtes étant coupées au niveau du 0, un écart = dérive du suivi (ou tête mal réglée).
    private var stakesLine: String? {
        let sums = Stakes.summary(session.stakes)
        guard !sums.isEmpty else { return nil }
        let ref = session.referenceY
        let parts = sums.map { s -> String in
            var t = s.name
            if let ref { t += " " + frSigned((s.last.y - ref) * 100, 1) }
            if s.count > 1 { t += " (revu \(Int((s.drift * 1000).rounded())) mm)" }
            return t
        }
        return "Piquets" + (ref != nil ? " (cm / 0)" : "") + " : " + parts.joined(separator: " · ")
    }

    private var stakeDriftTooLarge: Bool {
        Stakes.summary(session.stakes).contains { $0.count > 1 && $0.drift > 0.01 }
    }

    // MARK: - Visée (comme un niveau laser)

    private var aimPanel: some View {
        HStack {
            Spacer()
            VStack(spacing: 2) {
                if let p = session.aimPoint {
                    if let ref = session.referencePoint {
                        let dh = p.y - ref.y
                        let dist = simd_length(SIMD2(p.x - ref.x, p.z - ref.z))
                        Text("Visée \(frSigned(dh, 3)) m").font(.headline.monospacedDigit())
                        Text("à \(fr(dist)) m du 0 (à plat)").font(.caption.monospacedDigit())
                        if let c = session.closure, dist < 0.05 {
                            Text("Contrôle du 0 : écart \(frSigned(c.x * 1000, 0)) mm")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(abs(c.x) <= 0.01 ? Color.green : Color.orange)
                            if abs(c.x) > 0.01 {
                                Text("Dérive > 1 cm : refais une boucle par les zones déjà scannées")
                                    .font(.caption2).foregroundStyle(Color.orange)
                            }
                        }
                    } else {
                        Text("Vise un repère puis « 0 ici »").font(.caption)
                    }
                } else {
                    Text("Visée : pas de mesure").font(.caption)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            Spacer()
        }
        .padding(.top, session.trackingMessage == nil && !session.thermalWarning ? 0 : 34)
    }

    // MARK: - Étape 1 : prise du point 0

    private var zeroPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Départ au point 0").font(.headline)
            Text("Tiens l'iPhone à 30–60 cm au-dessus de ton point 0 (niveau fini, seuil, repère), la croix dessus, et ne bouge plus : le 0 se prend tout seul en une seconde. Ensuite, scanne toute la pièce.")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView(value: Double(min(1, session.zeroProgress)))
                .tint(.orange)
            Text(session.zeroHint).font(.subheadline.bold().monospacedDigit())
            HStack(spacing: 10) {
                Button("Prendre le 0 maintenant") { session.captureZeroNow() }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(session.aimPoint == nil)
                Button("Commencer sans 0") { session.skipZero() }
                    .buttonStyle(.bordered)
            }
            .font(.subheadline.bold())
        }
        .padding(14)
        .foregroundStyle(.white)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Visée d'un piquet (le scan continue)

    private var stakePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Piquet \(session.stakeTarget ?? "")").font(.headline)
            Text("Tiens l'iPhone à 30–60 cm au-dessus de la tête du piquet, la croix au centre de la tête, et ne bouge plus : la visée se prend toute seule en une seconde.")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView(value: Double(min(1, session.stakeProgress)))
                .tint(.yellow)
            Text(session.stakeHint).font(.subheadline.bold().monospacedDigit())
            HStack(spacing: 10) {
                Button("Prendre maintenant") { session.captureStakeNow() }
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                    .disabled(session.aimPoint == nil)
                Button("Annuler") { session.cancelStake() }
                    .buttonStyle(.bordered)
            }
            .font(.subheadline.bold())
        }
        .padding(14)
        .foregroundStyle(.white)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Bas : carte + commandes

    private var bottomBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            MinimapView(session: session)
                .frame(width: bigMap ? 300 : 170, height: bigMap ? 300 : 170)
                .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { bigMap.toggle() } }

            Spacer(minLength: 0)

            VStack(spacing: 10) {
                Menu {
                    Toggle("Tapis coloré (AR)", isOn: $session.showCarpet)
                    Toggle("Tapis des murs (AR)", isOn: $session.showWallCarpet)
                    Toggle("Maillage ARKit", isOn: $session.showMesh)
                    if session.referencePoint != nil {
                        Button("Effacer le 0", role: .destructive) { session.clearReference() }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 56, height: 56)
                }
                .background(.ultraThinMaterial, in: Circle())

                Menu {
                    Button("Nouveau piquet (\(Stakes.nextName(session.stakes)))") { session.startStake() }
                    ForEach(Stakes.names(session.stakes), id: \.self) { n in
                        Button("Revoir le piquet \(n)") { session.startStake(n) }
                    }
                } label: {
                    VStack(spacing: 0) {
                        Image(systemName: "flag.fill").font(.title3)
                        Text("Piquet").font(.caption2.bold())
                    }
                    .frame(width: 56, height: 56)
                } primaryAction: {
                    session.startStake()
                }
                .disabled(session.sessionEnded)
                .background(.ultraThinMaterial, in: Circle())

                Button { session.setReferenceAtAim() } label: {
                    VStack(spacing: 0) {
                        Image(systemName: "scope").font(.title3)
                        Text("0 ici").font(.caption2.bold())
                    }
                    .frame(width: 56, height: 56)
                }
                .disabled(session.aimPoint == nil)
                .background(.ultraThinMaterial, in: Circle())

                Button { session.toggleRecording() } label: {
                    Image(systemName: session.isRecording ? "pause.fill" : "record.circle")
                        .font(.title2).frame(width: 56, height: 56)
                }
                .disabled(session.sessionEnded)
                .background(.ultraThinMaterial, in: Circle())

                Button {
                    // Un 0 a été pris mais jamais revisé : sans ce contrôle, la dérive du scan reste inconnue.
                    if session.referencePoint != nil && session.closure == nil && !session.sessionEnded {
                        confirmFinish = true
                    } else {
                        finishScan()
                    }
                } label: {
                    Text(session.sessionEnded ? "Réessayer" : "Terminer")
                        .font(.headline).padding(.horizontal, 14).frame(height: 48)
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.isSaving || session.stats.pointCount == 0)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }
    }

    private func finishScan() {
        session.finish(into: store) { result in
            switch result {
            case .success:
                store.reload()
                dismiss()
            case .failure(let error):
                saveError = "Enregistrement impossible : \(error.localizedDescription)"
            }
        }
    }

    private func timeString(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Réticule central : le point visé est mesuré au LiDAR sous ce réticule.
struct Crosshair: View {
    var highlight = false

    var body: some View {
        let color = highlight ? Color.orange : Color.white
        ZStack {
            Circle().stroke(color, lineWidth: highlight ? 3 : 2).frame(width: highlight ? 34 : 26, height: highlight ? 34 : 26)
            Rectangle().fill(color).frame(width: 2, height: 10)
            Rectangle().fill(color).frame(width: 10, height: 2)
        }
        .shadow(color: .black.opacity(0.6), radius: 2)
        .allowsHitTesting(false)
    }
}

/// Mini-carte vue de dessus : une case = un pixel, couleur = hauteur du sol, gris foncé = murs.
struct MinimapView: View {
    @ObservedObject var session: ScanSession

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.55))
            if let m = session.minimap {
                GeometryReader { geo in
                    let w = CGFloat(m.maxI - m.minI + 1), h = CGFloat(m.maxK - m.minK + 1)
                    let pad: CGFloat = 8
                    let s = min((geo.size.width - 2 * pad) / w, (geo.size.height - 2 * pad - 14) / h)
                    let ox = (geo.size.width - w * s) / 2
                    let oy = pad + (geo.size.height - 2 * pad - 14 - h * s) / 2
                    let toView: (Float, Float) -> CGPoint = { x, z in
                        CGPoint(x: ox + CGFloat(x / m.cellSize - Float(m.minI)) * s,
                                y: oy + CGFloat(z / m.cellSize - Float(m.minK)) * s)
                    }
                    ZStack(alignment: .topLeading) {
                        Image(decorative: m.image, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: w * s, height: h * s)
                            .offset(x: ox, y: oy)
                        Canvas { ctx, _ in
                            // Repère « 0 ».
                            if let r = session.referencePoint {
                                let p = toView(r.x, r.z)
                                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.white))
                            }
                            // Position et direction de l'iPhone.
                            let c = toView(session.cameraXZ.x, session.cameraXZ.y)
                            let a = CGFloat(session.cameraHeading)
                            var tri = Path()
                            tri.move(to: CGPoint(x: c.x + 11 * cos(a), y: c.y + 11 * sin(a)))
                            tri.addLine(to: CGPoint(x: c.x + 6 * cos(a + 2.4), y: c.y + 6 * sin(a + 2.4)))
                            tri.addLine(to: CGPoint(x: c.x + 6 * cos(a - 2.4), y: c.y + 6 * sin(a - 2.4)))
                            tri.closeSubpath()
                            ctx.fill(tri, with: .color(.white))
                            ctx.stroke(tri, with: .color(.black), lineWidth: 1)
                        }
                        legend(m)
                            .frame(width: geo.size.width - 16)
                            .offset(x: 8, y: geo.size.height - 18)
                    }
                }
            } else {
                Text("La carte apparaît\ndès les premiers points")
                    .font(.caption2).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.8))
            }
        }
    }

    private func legend(_ m: MinimapState) -> some View {
        let ref = session.referenceY
        let low = ref.map { frSigned(m.low - $0) } ?? "bas"
        let high = ref.map { frSigned(m.high - $0) } ?? "haut"
        return HStack(spacing: 4) {
            Text(low).font(.system(size: 9).monospacedDigit())
            LinearGradient(colors: (0...4).map { n in
                let c = HeightColormap.color(Float(n) / 4)
                return Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
            }, startPoint: .leading, endPoint: .trailing)
            .frame(height: 6).clipShape(Capsule())
            Text(high).font(.system(size: 9).monospacedDigit())
        }
        .foregroundStyle(.white)
    }
}
