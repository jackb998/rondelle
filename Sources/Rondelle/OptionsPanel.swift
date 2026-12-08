import AppKit
import SwiftUI

/// The options of a group (Comprimi, Ridimensiona, Unisci e dividi…), in a small panel next to where the files were dropped.
/// Choosing one runs it like a wheel action; Esc or the close button cancels.
@MainActor
enum OptionsPanel {
    private static var panel: NSPanel?

    static func show(title: String, _ actions: [WheelAction], urls: [URL], at point: NSPoint) {
        close()
        let content = OptionsView(title: title, actions: actions, fileCount: urls.count) { choice in
            close()
            guard let choice else { return }
            JobRunner.run(choice, urls: urls, at: point)
        }
        let host = NSHostingController(rootView: content)
        let panel = KeyPanel(contentViewController: host)
        panel.styleMask = [.titled, .closable, .fullSizeContentView]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.title = title
        let size = host.view.fittingSize
        var frame = NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        if let screen = (NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(max(frame.minX, screen.minX + 8), screen.maxX - size.width - 8)
            frame.origin.y = min(max(frame.minY, screen.minY + 8), screen.maxY - size.height - 8)
        }
        panel.setFrame(frame, display: true)
        self.panel = panel
        // It comes in as the wheel goes out, instead of popping up.
        panel.alphaValue = Motion.enabled ? 0 : 1
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        Motion.fade(panel, to: 1)
    }

    static func close() {
        panel?.orderOut(nil)
        panel = nil
    }

    /// Takes the keyboard (Esc, arrows, Return) although it is a panel.
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { OptionsPanel.close() }
    }
}

struct OptionsView: View {
    let title: String
    let actions: [WheelAction]
    let fileCount: Int
    let choose: (WheelAction?) -> Void
    @State private var hovered: Int?

    private let columns = [GridItem(.fixed(150), spacing: 10), GridItem(.fixed(150), spacing: 10)]

    /// One line under the options that look alike, so the choice is clear without trying them.
    /// What a tool does, in a few words (wheel hub and options panel). By id first: one name can mean two tools
    /// («Ruota» turns a photo, the «Ruota» group turns a PDF's pages).
    static func hint(for action: WheelAction) -> String? {
        let key = action.key
        if key.hasSuffix("px"), key != "Misura…", let px = Int(key.dropLast(2)) { return L("Lato lungo %@ pixel", px) }
        let hints = [
            "Comprimi": "Più leggero, qualità quasi uguale",
            "Comprimi +": "Molto più leggero, qualità ridotta",
            "Peso…": "Scegli i MB massimi",
            "50%": "Metà larghezza e altezza",
            "Misura…": "Scegli il lato lungo in pixel",
            "1080p": "Full HD",
            "720p": "HD, più leggero",
            "HEVC": "Stessa risoluzione, file più piccolo",
            "2×": "Due volte più veloce",
            "0,5×": "Rallentato a metà",
            "Muto": "Video senza audio",
            "Solo audio": "Solo la traccia audio (M4A)",
            "Password": "Serve per aprire il PDF",
            "Sblocca": "Toglie la password",
            "Filigrana": "Testo su ogni pagina",
            "Numera pagine": "Numero su ogni pagina",
            "Unisci e dividi": "Più PDF in uno, o separa",
            "Organizza e dividi": "Riordina o separa",
            "Unisci": "Più file in uno, in ordine",
            "Organizza": "Riordina, ruota, dividi in più PDF",
            "Copia testo": "Negli appunti, nessun file",
            "Testo": "In un file TXT, e negli appunti",
            "Sottotitoli": "Dal parlato, in un file SRT",
            "SRT italiano": "Se si parla italiano",
            "SRT inglese": "Se si parla inglese",
            "SRT francese": "Se si parla francese",
            "Oscura": "Toglie davvero il testo coperto",
            "group.turn": "Tutte le pagine del PDF",
            "group.rotate": "Gira o ribalta la foto",
            "Ruota": "90° in senso orario",
            "Ruota sinistra": "90° in senso antiorario",
            "Ruota 180": "Mezzo giro, sottosopra",
            "Specchio verticale": "Ribalta dall'alto in basso",
            "Ruota a destra": "Tutte le pagine, 90°",
            "Ruota a sinistra": "Tutte le pagine, −90°",
            "Capovolgi": "Tutte le pagine, 180°",
            "SHA-256": "L'impronta del file, negli appunti",
            "Copia percorso": "Il percorso del file come testo",
            "Dividi": "Un PDF per pagina",
            "Estrai pagine": "Le pagine scelte, in un PDF",
            "Dividi in parti": "Più PDF, a gruppi di pagine",
            "ZIP protetto": "AES-256 con password",
            "Modifica": "Regola, ritaglia, annota",
            "Con formattazione": "Dove è possibile",
            "Senza formattazione": "Solo il testo",
            "Ridimensiona": "Meno pixel, file più leggero",
            "Specchio": "Ribalta da sinistra a destra",
            "Sfondo": "Toglie lo sfondo, resta il soggetto",
            "Testo e QR": "Legge testo e codici",
            "QR": "Legge QR e codici a barre",
            "group.metadati": "Leggi o togli data, luogo, autore",
            "Rimuovi": "Copia senza data, luogo, autore",
            "Leggi": "Mostra i dati nascosti nel file",
            "Layout": "Più foto in un'unica immagine",
            "PDF e layout": "Le foto in un PDF o in una griglia",
            "OCR": "PDF in cui si può cercare",
            "Protezione": "Password, oscura, filigrana",
            "Traduci": "Una copia in un'altra lingua",
            "In italiano": "Copia tradotta in italiano",
            "In inglese": "Copia tradotta in inglese",
            "In francese": "Copia tradotta in francese",
            "Taglia": "Tieni solo un pezzo",
            "Velocità": "Più veloce o al rallentatore",
            "Fotogramma": "Un'immagine dal centro del video",
            "group.audio": "Togli o estrai l'audio",
            "Normalizza": "Volume più alto, senza distorcere",
            "Mono": "Tutti i canali in uno",
            "group.channels": "Mono subito, o con volumi e ascolto",
            "Canali": "Mono o stereo, volume di ogni lato",
            "Bleep": "Copre parole o tratti con un beep o il silenzio",
            "Visualizzatore": "Un video MP4 con barre che si muovono con l'audio",
            "Float": "File appuntati sullo schermo, da trascinare dove servono",
            "Apri in Pages": "Apre i file in Pages",
            "Apri in Numbers": "Apre i file in Numbers",
            "Estrai": "Tira fuori i file dall'archivio",
            "AirDrop": "Ai dispositivi Apple vicini",
            "Messaggi": "In un messaggio",
            "Mail": "Allegati a una nuova email",
            "Copia": "Negli appunti, incolla con ⌘V",
            "Terminale": "Finestra nella cartella dei file",
            "Altro…": "Le altre app di condivisione",
        ]
        if let hint = hints[action.id] ?? hints[key] { return L(hint) }
        // Apps and services on the share wheel (Telegram, WhatsApp, the ones added in Settings).
        if case .share = action.work { return L("Manda i file a %@", action.title) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.bold())
                    Text(fileCount == 1 ? L("1 file") : L("%@ file", fileCount)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { choose(nil) } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help(L("Annulla"))
            }
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(actions.indices, id: \.self) { i in
                    let action = actions[i]
                    Button { choose(action) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: action.symbol ?? "doc").font(.system(size: 22, weight: .medium))
                            Text(action.title).font(.callout.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                            if let hint = Self.hint(for: action) {
                                Text(hint).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                                    .foregroundStyle(hovered == i ? Color.white.opacity(0.85) : Color.secondary)
                            }
                        }
                        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 104)
                        .foregroundStyle(hovered == i ? Color.white : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(hovered == i ? Color(nsColor: Settings.accentColor) : Color.primary.opacity(0.06)))
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        if inside { hovered = i } else if hovered == i { hovered = nil }
                        if inside { HoverFeedback.play() }
                    }
                }
            }
            if actions.contains(where: { if case .asking = $0.work { return true } else { return false } }) {
                Text(L("Le voci con «…» chiedono il valore prima di partire."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 346)
    }
}
