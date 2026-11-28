import AppKit
import Observation
import SwiftUI

/// One visit to the film or paper tray: the edit when it opened, so Esc can
/// go back to it and keeping a stock is one undo step from it
/// (IMPLEMENTATION.md §5.1).
@MainActor @Observable final class TrayVisit {
    let paper: Bool
    /// The edit when the tray opened.
    let before: EditState
    /// Films only, as today.
    var query = ""
    /// The stock being tried is its copy among the favourites (where the
    /// tray opens on a favourite, or the copy last clicked or stepped to),
    /// so ← → go on from there rather than from its group.
    @ObservationIgnored var inFavourites = true

    /// The film a negative is read as: colour negatives only.
    let readAs: Bool

    /// The film tray shows Scan, its first group, rather than the current
    /// film: the photograph is read as a negative or looks like one. The
    /// check can answer after the tray opened; it moves there then, unless
    /// another film has been tried or searched for meanwhile.
    var opensOnScan: Bool

    init(paper: Bool, before: EditState, readAs: Bool = false, opensOnScan: Bool = false) {
        self.paper = paper
        self.before = before
        self.readAs = readAs && !paper
        self.opensOnScan = opensOnScan && !paper && !readAs
    }

    /// The app's undo names for a stock change.
    var action: String { paper ? "Change Paper" : readAs ? "Change Negative Film" : "Change Film" }
    /// The stock the tray opened on.
    var beforeID: String { paper ? before.paper : before.film }
}

/// The tray's order, sizes and words, kept apart from the views so they can
/// be tested.
@MainActor enum StockTrayRules {
    /// A row's picture: small, so the name beside it has the room.
    static let picture = CGSize(width: 64, height: 36)
    static let favouritesTitle = "Favourites"
    /// The star's tooltip, and what VoiceOver hears, in the heading's spelling.
    static func starHelp(favourite: Bool) -> String { favourite ? "Remove from favourites" : "Add to favourites" }
    static func starLabel(_ name: String, favourite: Bool) -> String {
        favourite ? "Remove \(name) from favourites" : "Add \(name) to favourites"
    }

    struct Section: Identifiable {
        let title: String
        let stocks: [Stock]
        let favorites: Bool
        var id: String { title }
    }

    /// The groups as shown: the favourites first under their own title
    /// (each also stays in its group), hidden while searching, as today.
    static func sections(_ groups: [StockGroup], favorites: [Stock], query: String) -> [Section] {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let matching = StockGroup.matching(query, in: groups).map { Section(title: $0.title, stocks: $0.stocks, favorites: false) }
        guard !searching, !favorites.isEmpty else { return matching }
        return [Section(title: favouritesTitle, stocks: favorites, favorites: true)] + matching
    }

    /// A tile in the row: its stock, and whether it's the favourites' copy.
    struct Place: Hashable {
        let stock: String
        let favourite: Bool
    }

    /// The order ↑ ↓ step through: the rows as shown, the favourites first.
    static func places(_ sections: [Section]) -> [Place] {
        sections.flatMap { section in section.stocks.map { Place(stock: $0.id, favourite: section.favorites) } }
    }

    /// The tile `offset` along from `current` (its favourites' copy if
    /// `inFavourites` and it has one), held at either end; from a stock not
    /// in the row, the first. A copy of the same stock next to it, the last
    /// favourite's own in the first group, is passed over, so every step
    /// tries another stock.
    static func step(from current: String, inFavourites: Bool, by offset: Int, in places: [Place]) -> Place? {
        guard !places.isEmpty else { return nil }
        guard var index = places.firstIndex(of: Place(stock: current, favourite: inFavourites)) ?? places.firstIndex(where: { $0.stock == current })
        else { return places.first }
        let direction = offset < 0 ? -1 : 1
        for _ in 0..<abs(offset) {
            var next = index + direction
            while places.indices.contains(next), places[next].stock == places[index].stock { next += direction }
            guard places.indices.contains(next) else { break }
            index = next
        }
        return places[index]
    }

    /// The section a stock's tile is shown in: with `favoritesFirst` (as the
    /// tray opens, or once stepped or clicked to among the favourites) the
    /// favourites' copy of a favourite, else its group.
    static func section(of stock: String, in sections: [Section], favoritesFirst: Bool = true) -> Int? {
        let has = { (section: Section) in section.stocks.contains { $0.id == stock } }
        if favoritesFirst, let index = sections.firstIndex(where: { $0.favorites && has($0) }) { return index }
        return sections.firstIndex { !$0.favorites && has($0) }
    }
    /// The row shown for `stock`: see `section(of:in:favoritesFirst:)`.
    static func place(of stock: String, in sections: [Section], favoritesFirst: Bool) -> Place? {
        section(of: stock, in: sections, favoritesFirst: favoritesFirst).map { Place(stock: stock, favourite: sections[$0].favorites) }
    }

    /// The foot's hint: how to try before anything is tried, how to keep or go back after.
    static func hint(before: String?) -> String {
        guard let before else { return "click to try · ↑ ↓ to step" }
        return "return keeps · esc goes back to \(before)"
    }
    /// While searching the index gives way to the count.
    static func matches(_ count: Int) -> String {
        count == 0 ? "" : "\(count) \(count == 1 ? "match" : "matches") · return tries the first"
    }
    static func noMatch(_ query: String, paper: Bool) -> String {
        "No \(paper ? "papers" : "films") match “\(query.trimmingCharacters(in: .whitespaces))”"
    }
}

/// In the inspector's column, in place of the adjustments: the stocks as a
/// list, each a small picture of the photograph developed with it beside its
/// name, under a head with Search and over a foot with the hint and Done.
/// A click tries a stock and the tray stays open (§4.5).
struct StockTray: View {
    let model: EditorModel
    let visit: TrayVisit

    var body: some View {
        let sections = Self.sections(model: model, visit: visit)
        VStack(alignment: .leading, spacing: 0) {
            TrayHead(model: model, visit: visit)
            Rectangle().fill(Theme.Film.line).frame(height: 1)
            ZStack(alignment: .topLeading) {
                // A list of its own each visit: its rows are made once with
                // the visit, so the paper's name clicked in the film tray
                // would otherwise keep the film rows under the papers' foot.
                TrayList(model: model, visit: visit, sections: sections)
                    .id(ObjectIdentifier(visit))
                if sections.isEmpty {
                    Text(StockTrayRules.noMatch(visit.query, paper: visit.paper))
                        .font(Theme.serif(16, italic: true)).foregroundStyle(Theme.Film.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 18).padding(.horizontal, Theme.Size.gutter)
                }
            }
            .frame(maxHeight: .infinity)
            Rectangle().fill(Theme.Film.line).frame(height: 1)
            TrayFoot(model: model, visit: visit, sections: sections)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.film)
        .background(TrayHitArea(model: model))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(visit.paper ? "Papers" : "Films")
    }

    static func sections(model: EditorModel, visit: TrayVisit) -> [StockTrayRules.Section] {
        let paper = visit.paper
        if visit.readAs {
            // Reading a negative: the colour negatives only.
            let groups = model.filmGroups.compactMap { group -> StockGroup? in
                let stocks = group.stocks.filter(NegativeScan.readable)
                return stocks.isEmpty ? nil : StockGroup(title: group.title, stocks: stocks)
            }
            return StockTrayRules.sections(groups, favorites: model.previews.favorites(in: model.listedFilms, paper: false).filter(NegativeScan.readable),
                                           query: visit.query)
        }
        let sections = StockTrayRules.sections(paper ? model.paperGroups : model.filmGroups,
                                               favorites: model.previews.favorites(in: paper ? model.listedPapers : model.listedFilms, paper: paper),
                                               query: visit.query)
        // Your negative, while not searching: always the first group, so
        // the order never changes from one photograph to the next.
        guard !paper, visit.query.trimmingCharacters(in: .whitespaces).isEmpty else { return sections }
        return [StockTrayRules.Section(title: "Scan", stocks: [NegativeScan.stock], favorites: false)] + sections
    }
}

/// The rows in a scroll view that follows the stock being tried.
private struct TrayList: View {
    let model: EditorModel
    let visit: TrayVisit
    let sections: [StockTrayRules.Section]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = visit.paper ? model.paper : model.film
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                TrayTiles(model: model, visit: visit)
            }
            // It opens on the current stock, or on Scan.
            .onAppear {
                DispatchQueue.main.async {
                    if visit.opensOnScan { showStart(proxy, animated: false) } else { reveal(current, proxy, centring: true) }
                }
            }
            // The check answered after the tray opened: Scan, if nothing else was tried or searched for.
            .onChange(of: visit.opensOnScan) { _, scan in
                if scan, current == visit.beforeID, visit.query.isEmpty { showStart(proxy, animated: true) }
            }
            // Each search starts at the first match; clearing it goes back to the stock.
            .onChange(of: visit.query) { _, query in
                if query.isEmpty { DispatchQueue.main.async { reveal(current, proxy, centring: true) } }
                else { showStart(proxy, animated: false) }
            }
            // Stepped to (or tried from the search's first match): shown if out of view.
            .onChange(of: current) { _, stock in reveal(stock, proxy, centring: false) }
        }
    }

    /// Shows the stock's row, the copy the arrows go on from: centred, or
    /// only if it's out of view.
    private func reveal(_ stock: String, _ proxy: ScrollViewProxy, centring: Bool) {
        guard let place = StockTrayRules.place(of: stock, in: sections, favoritesFirst: visit.inFavourites) else { return }
        if centring { proxy.scrollTo(place, anchor: .center) }
        else { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(place) } }
    }

    /// The list's first group, at its top.
    private func showStart(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let first = sections.first else { return }
        withAnimation(animated && !reduceMotion ? .easeOut(duration: 0.25) : nil) { proxy.scrollTo(first.id, anchor: .top) }
    }
}

/// The groups of rows, each under its name.
struct TrayTiles: View {
    let model: EditorModel
    let visit: TrayVisit

    var body: some View {
        let paper = visit.paper
        let previews = model.previews
        let current = paper ? model.paper : model.film
        let tried = current != visit.beforeID
        VStack(alignment: .leading, spacing: 0) {
            ForEach(StockTray.sections(model: model, visit: visit)) { section in
                VStack(alignment: .leading, spacing: 0) {
                    Text(section.title)
                        .font(Theme.serif(13.5, italic: true)).foregroundStyle(Theme.Film.dim)
                        .lineLimit(1)
                        .padding(.top, 14).padding(.bottom, 3)
                        .accessibilityAddTraits(.isHeader)
                        .id(section.id)
                    ForEach(section.stocks) { stock in
                        Group {
                            if stock.id == NegativeScan.stockID {
                                NegativeTile(selected: model.isNegative, before: tried && visit.before.params["workflow.route"].string == NegativeScan.route,
                                             choose: { visit.inFavourites = false; model.tryStock(stock.id) })
                            } else if let tile = previews.tile(stock.id, paper: paper) {
                                TrayTile(stock: stock, tile: tile, orientation: model.shownOrientation,
                                         selected: stock.id == current, before: tried && stock.id == visit.beforeID,
                                         favorite: previews.isFavorite(stock.id, paper: paper),
                                         toggleFavorite: { previews.toggleFavorite(stock.id, paper: paper) },
                                         choose: { visit.inFavourites = section.favorites; model.tryStock(stock.id) })
                            }
                        }
                        .id(StockTrayRules.Place(stock: stock.id, favourite: section.favorites))
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(section.title)
            }
        }
        .padding(.horizontal, Theme.Size.gutter)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { setShown(true) }
        .onDisappear { setShown(false) }
    }

    private func setShown(_ shown: Bool) {
        if visit.paper { model.previews.paperShown = shown } else { model.previews.filmShown = shown }
        model.pumpPreviews()
    }
}

/// A row: a small picture, and the name large beside it. The one being
/// tried is ringed in pencil and its name is in `paper` 600; the one the
/// tray opened on says "before" once another is tried.
private struct TrayRow: View {
    let name: String
    /// Under the name, where there's no "before".
    var detail: String?
    /// Not developed yet, or nothing to develop: a blank.
    var image: CGImage?
    /// How the canvas shows the photograph: the picture is developed unturned, as the preview is.
    var orientation: Orientation?
    /// An older edit of this photograph.
    var dimmed = false
    let selected: Bool
    let before: Bool
    let hovering: Bool

    var body: some View {
        let size = StockTrayRules.picture
        HStack(alignment: .center, spacing: 14) {
            Rectangle().fill(Theme.Film.blank)
                .frame(width: size.width, height: size.height)
                .overlay {
                    if let image, let orientation {
                        OrientedTileImage(image: image, orientation: orientation)
                            .frame(width: size.width, height: size.height)
                            .opacity(dimmed ? 0.55 : 1)
                    }
                }
                .clipped()
                .overlay {
                    if selected {
                        PencilRing().stroke(Theme.Film.accent, style: StrokeStyle(lineWidth: PencilRing.lineWidth, lineCap: .round))
                            .padding(EdgeInsets(top: -4, leading: -5, bottom: -4, trailing: -5))
                            .rotationEffect(PencilRing.tilt(-1))
                            .allowsHitTesting(false)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(Theme.serif(16, weight: selected ? 600 : 400))
                    .foregroundStyle(selected || hovering ? Theme.Film.paper : Theme.Film.label)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if before {
                    Text("before").font(Theme.serif(13, italic: true)).foregroundStyle(Theme.Film.dim)
                } else if let detail {
                    Text(detail).font(Theme.serif(12.5, italic: true)).foregroundStyle(Theme.Film.dim)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        // The star's place.
        .padding(.trailing, 26)
        .contentShape(Rectangle())
    }
}

/// A stock's row: the photograph developed with it, and its name.
private struct TrayTile: View {
    let stock: Stock
    let tile: PreviewTile
    let orientation: Orientation
    let selected: Bool
    let before: Bool
    let favorite: Bool
    let toggleFavorite: () -> Void
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            TrayRow(name: stock.name, image: tile.image, orientation: orientation, dimmed: tile.dimmed,
                    selected: selected, before: before, hovering: hovering)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(stock.name)
        .accessibilityLabel(stock.name)
        .accessibilityValue(selected ? (before ? "" : "Trying") : before ? "Before" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        // At the row's end, outside the row's own button so a click stars
        // rather than tries. Shown on a favourite, or while the pointer is
        // over the row.
        .overlay(alignment: .trailing) {
            if favorite || hovering {
                Button(action: toggleFavorite) {
                    StarShape()
                        .fill(favorite ? Theme.Film.accent : .clear)
                        .overlay {
                            StarShape().stroke(favorite ? Theme.Film.accent : Theme.Film.label,
                                               style: StrokeStyle(lineWidth: favorite ? 1.2 : 1.4, lineJoin: .round))
                        }
                        .frame(width: 15, height: 15)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(StockTrayRules.starHelp(favourite: favorite))
                .accessibilityLabel(StockTrayRules.starLabel(stock.name, favourite: favorite))
            }
        }
        .onHover { hovering = $0 }
    }
}

/// A tile's developed picture filling its place, mirrored and turned as the
/// canvas shows the photograph (`io.flip`, then `io.rotate_cw`): the helper
/// develops tiles unturned, as it does the preview.
struct OrientedTileImage: View {
    let image: CGImage
    let orientation: Orientation

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let quarter = orientation.turns % 2 == 1
            // Filled into the place as it is before the turn, then mirrored and turned into it.
            Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
                .frame(width: quarter ? size.height : size.width, height: quarter ? size.width : size.height)
                .scaleEffect(x: orientation.flip ? -1 : 1, y: 1)
                .rotationEffect(.degrees(Double(90 * orientation.turns)))
                .position(x: size.width / 2, y: size.height / 2)
        }
    }
}

/// The film tray's "Your negative": no develop to show, so a blank and
/// what it does under its name, ringed while the photograph is read as a
/// negative.
private struct NegativeTile: View {
    let selected: Bool
    let before: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            TrayRow(name: NegativeScan.name, detail: NegativeScan.tileText, selected: selected, before: before, hovering: hovering)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(NegativeScan.tileText)
        .accessibilityLabel(NegativeScan.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
    }
}

/// The favourite's star, from the mockup's 20 × 20 path.
struct StarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let points: [(CGFloat, CGFloat)] = [(10, 2.6), (12.2, 7.5), (17.4, 8), (13.5, 11.5), (14.6, 16.7),
                                            (10, 14), (5.4, 16.7), (6.5, 11.5), (2.6, 8), (7.8, 7.5)]
        // The path's points span 2.6…17.4 of its 20 pt box; drawn to fill `rect`.
        let scale = min(rect.width, rect.height) / 14.8
        var path = Path()
        for (index, point) in points.enumerated() {
            let p = CGPoint(x: rect.minX + (point.0 - 2.6) * scale, y: rect.minY + (point.1 - 2.6) * scale)
            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }
}

/// The tray's head: which stocks these are, and Search (films only).
private struct TrayHead: View {
    let model: EditorModel
    let visit: TrayVisit
    @State private var searching = false

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Text(visit.paper ? "Papers" : visit.readAs ? "Negative film" : "Films")
                .font(Theme.serif(16, weight: 600)).foregroundStyle(Theme.Film.paper)
                .lineLimit(1).fixedSize()
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if !visit.paper {
                TraySearchField(visit: visit, editing: $searching, submit: submit, cancel: cancel)
                    .frame(width: 150, height: 18)
                    .padding(.bottom, 1)
                    .overlay(alignment: .bottom) {
                        if searching {
                            PencilStroke().pencil(onFilm: true).frame(height: 5).offset(y: 3).allowsHitTesting(false)
                        } else {
                            Rectangle().fill(Theme.Film.line).frame(height: 1)
                        }
                    }
            }
        }
        .padding(.horizontal, Theme.Size.gutter)
        .frame(height: Theme.Size.paneHeader)
    }

    /// Return in Search tries the first match; with nothing typed it keeps.
    private func submit() {
        guard !visit.query.trimmingCharacters(in: .whitespaces).isEmpty else { return model.endTray(keep: true) }
        if let first = StockGroup.matching(visit.query, in: model.filmGroups).first?.stocks.first { model.tryStock(first.id) }
    }
    /// Esc in Search clears it; in an empty Search it goes back, as anywhere in the tray.
    private func cancel() {
        if visit.query.isEmpty { model.endTray(keep: false) } else { visit.query = "" }
    }
}

/// The tray's foot: the count while searching, the hint, the paper lock
/// (papers only) and Done.
private struct TrayFoot: View {
    let model: EditorModel
    let visit: TrayVisit
    let sections: [StockTrayRules.Section]

    var body: some View {
        let current = visit.paper ? model.paper : model.film
        let before = current == visit.beforeID ? nil : (visit.paper ? model.papers : model.films).first { $0.id == visit.beforeID }?.name
        let matches = visit.query.trimmingCharacters(in: .whitespaces).isEmpty ? "" : StockTrayRules.matches(sections.reduce(0) { $0 + $1.stocks.count })
        VStack(alignment: .leading, spacing: 6) {
            if !matches.isEmpty {
                Text(matches).font(Theme.serif(13, italic: true)).foregroundStyle(Theme.Film.label).lineLimit(1)
            }
            Text(StockTrayRules.hint(before: before))
                .font(Theme.serif(13, italic: true)).foregroundStyle(Theme.Film.dim)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if visit.paper, !visit.readAs { KeepPaperWord(model: model) }
                Spacer(minLength: 12)
                Button { model.endTray(keep: true) } label: {
                    Text("Done").font(Theme.serif(14, weight: 600)).foregroundStyle(Theme.Film.paper)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Keep this \(visit.paper ? "paper" : "film") (Return)")
            }
        }
        .padding(.horizontal, Theme.Size.gutter)
        .padding(.vertical, 10)
    }
}

/// The paper tray's switch for the paper lock (`PaperLock`): "Keep for
/// every film", and "Kept for every film" with the lock closed.
private struct KeepPaperWord: View {
    let model: EditorModel
    @State private var hovering = false

    var body: some View {
        let kept = model.previews.keepPaper
        Button { model.setKeepPaper(!kept) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(Image(systemName: kept ? "lock" : "lock.open"))
                    .font(.system(size: PrintLabelLayout.lockSize, weight: .medium))
                    .foregroundStyle(kept ? Theme.Film.accent : hovering ? Theme.Film.label : Theme.Film.dim)
                Text(kept ? "Kept for every film" : "Keep for every film")
                    .font(Theme.serif(13, italic: true))
                    .foregroundStyle(kept ? Theme.Film.paper : hovering ? Theme.Film.label : Theme.Film.dim)
                    .lineLimit(1).fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .help(kept ? ControlHelp.paperKept : ControlHelp.paperLock)
        .accessibilityLabel("Keep paper when changing film")
        .accessibilityValue(kept ? "On" : "Off")
        .accessibilityAddTraits(kept ? .isSelected : [])
    }
}

/// Search, as a word on a rule: no bezel, no focus ring, a `paper` caret.
private struct TraySearchField: NSViewRepresentable {
    let visit: TrayVisit
    @Binding var editing: Bool
    let submit: () -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        Theme.follow(field) { [weak field] in
            let font = Theme.serifFont(13.5, italic: true) as NSFont
            field?.font = font
            field?.textColor = Theme.Film.nsPaper
            field?.placeholderAttributedString = NSAttributedString(string: "Search films", attributes: [.font: font, .foregroundColor: Theme.Film.nsDim])
        }
        field.setAccessibilityLabel("Search films")
        field.delegate = context.coordinator
        field.stringValue = visit.query
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != visit.query { field.stringValue = visit.query }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TraySearchField
        init(_ parent: TraySearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if parent.visit.query != field.stringValue { parent.visit.query = field.stringValue }
        }
        func controlTextDidBeginEditing(_ notification: Notification) {
            if let editor = (notification.object as? NSTextField)?.currentEditor() as? NSTextView { InkTextField.style(editor) }
            parent.editing = true
        }
        func controlTextDidEndEditing(_ notification: Notification) { parent.editing = false }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.submit(); return true
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel(); return true
            default: return false
            }
        }
    }
}

/// Marks a view as part of the tray, or a name that opens it: a click
/// inside doesn't close the tray (`EditorModel.trayHitAreas`).
struct TrayHitArea: NSViewRepresentable {
    let model: EditorModel
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        model.trayHitAreas.add(view)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { model.trayHitAreas.add(view) }
}