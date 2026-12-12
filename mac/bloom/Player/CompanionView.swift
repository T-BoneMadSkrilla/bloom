import SwiftUI

/// The companion over or beside the game: PokeDaisy's PARTY, BATTLE and BAG, read live by its Kotlin game logic.
struct CompanionView: View {
    @ObservedObject var model: CompanionModel

    var body: some View {
        let s = model.snapshot
        VStack(spacing: 0) {
            header(s)
            if let mon = model.picked {
                Divider()
                MonDetail(model: model, mon: mon)
            } else {
                Picker("", selection: $model.tab) {
                    ForEach(CompanionModel.Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                Divider()
                Group {
                    if let notice = notice(s) {
                        Spacer()
                        Text(notice).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                        Spacer()
                    } else {
                        switch model.tab {
                        case .party: PartyList(model: model, party: s.party)
                        case .battle: BattlePane(model: model, snapshot: s)
                        case .bag: BagList(model: model, items: s.items)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func header(_ s: Snapshot) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if model.isPanel {
                Button { model.toggleLock?() } label: {
                    Image(systemName: model.panelLocked ? "lock.fill" : "lock.open")
                }
                .buttonStyle(.borderless)
                .help(model.panelLocked ? "Let the panel slide over the game" : "Lock the panel beside the game")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(s.game ?? "Reading the game…").font(.headline)
                if !s.location.isEmpty { Text(s.location).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer()
            if let money = s.money {
                Text("₽\(money.formatted())").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            if !model.panelLocked {
                Button { model.close?() } label: { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Close (C)")
            }
        }
        .padding(12)
    }

    private func notice(_ s: Snapshot) -> String? {
        if s.blocked { return "This game's makers asked PokeDaisy not to read it, so the companion stays off." }
        if s.unsupported { return "The companion doesn't know this game yet." }
        if !s.connected || s.game == nil { return s.error ?? "Reading the game…" }
        return nil
    }
}

extension Mon: Identifiable {
    var id: String { "\(species)-\(name)-\(level)" }
}

// MARK: PARTY

private struct PartyList: View {
    @ObservedObject var model: CompanionModel
    let party: [Mon]

    var body: some View {
        if party.isEmpty {
            Text("No Pokémon in the party yet.").foregroundStyle(.secondary).frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(Array(party.enumerated()), id: \.offset) { i, m in
                            Button { model.cursor = i; model.picked = m } label: { MonRow(model: model, mon: m) }
                                .buttonStyle(.plain)
                                .overlay(Cursor(on: i == model.cursor))
                                .id(i)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: model.cursor) { _, i in withAnimation { scroll.scrollTo(i) } }
            }
        }
    }
}

/// Where the buttons are, in a list.
private struct Cursor: View {
    let on: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 10).stroke(on ? Color.accentColor : .clear, lineWidth: 2)
    }
}

struct MonRow: View {
    @ObservedObject var model: CompanionModel
    let mon: Mon

    var body: some View {
        HStack(spacing: 10) {
            MonIcon(image: model.icon(mon), size: 40)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(mon.egg ? "EGG" : mon.name).font(.body.weight(.semibold))
                    if mon.shiny { Image(systemName: "sparkles").foregroundStyle(.yellow) }
                    Spacer()
                    if !mon.egg { Text("Lv \(mon.level)").font(.callout.monospacedDigit()) }
                }
                if !mon.egg {
                    HpBar(hp: mon.hp, maxHp: mon.maxHp)
                    HStack(spacing: 4) {
                        ForEach(mon.types, id: \.self) { TypeTag(type: $0) }
                        if !mon.status.isEmpty { StatusTag(status: mon.status) }
                        Spacer()
                        Text("\(mon.hp)/\(mon.maxHp)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
        .contentShape(Rectangle())
    }
}

private struct MonDetail: View {
    @ObservedObject var model: CompanionModel
    let mon: Mon

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                MonIcon(image: model.icon(mon), size: 56)
                VStack(alignment: .leading) {
                    Text(mon.name).font(.title3.weight(.semibold))
                    if mon.name != mon.speciesName { Text(mon.speciesName).foregroundStyle(.secondary) }
                    HStack { ForEach(mon.types, id: \.self) { TypeTag(type: $0) } }
                }
                Spacer()
                Text("Lv \(mon.level)").font(.title3.monospacedDigit())
            }
            HpBar(hp: mon.hp, maxHp: mon.maxHp)
            if let item = mon.item, !item.isEmpty { LabeledContent("Held item", value: item) }
            if let ability = mon.ability, !ability.isEmpty { LabeledContent("Ability", value: ability) }
            Text("MOVES").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            ForEach(mon.moves, id: \.self) { MoveRow(move: $0, verdict: false) }
            MatchupLists(mon: mon)
            HStack {
                Spacer()
                Button("Back") { model.picked = nil }
            }
        }
        .padding(16)
        }
    }
}

// MARK: BATTLE

private struct BattlePane: View {
    @ObservedObject var model: CompanionModel
    let snapshot: Snapshot

    var body: some View {
        if !snapshot.inBattle {
            Text("Not in a battle.").foregroundStyle(.secondary).frame(maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("FOE").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    ForEach(Array(snapshot.battleOpponent.enumerated()), id: \.offset) { _, foe in
                        VStack(alignment: .leading, spacing: 8) {
                            MonRow(model: model, mon: foe)
                            MatchupLists(mon: foe)
                        }
                    }
                    if snapshot.enemyParty.count > 1 {
                        Text("FOE TEAM").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            ForEach(Array(snapshot.enemyParty.enumerated()), id: \.offset) { i, m in
                                MonIcon(image: model.icon(m), size: 32)
                                    .opacity(m.hp == 0 ? 0.3 : 1)
                                    .overlay(RoundedRectangle(cornerRadius: 6)
                                        .stroke(i == snapshot.enemyActive ? Color.accentColor : .clear, lineWidth: 2))
                            }
                        }
                    }
                    Divider()
                    Text("YOU").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    ForEach(Array(snapshot.battlePlayer.enumerated()), id: \.offset) { _, me in
                        VStack(alignment: .leading, spacing: 6) {
                            MonRow(model: model, mon: me)
                            ForEach(me.moves, id: \.self) { MoveRow(move: $0, verdict: true) }
                        }
                    }
                }
                .padding(12)
            }
        }
    }
}

private struct MatchupLists: View {
    let mon: Mon

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row("WEAK TO", mon.weak)
            row("RESISTS", mon.resist)
            row("IMMUNE", mon.immune)
        }
    }

    @ViewBuilder private func row(_ title: String, _ list: [Matchup]) -> some View {
        if !list.isEmpty {
            HStack(alignment: .top) {
                Text(title).font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                FlowTags(tags: list.map { "\($0.type) \($0.label)" }, colors: list.map { TypeColors.of($0.type) })
            }
        }
    }
}

private struct MoveRow: View {
    let move: Move
    let verdict: Bool

    var body: some View {
        HStack(spacing: 8) {
            TypeTag(type: move.type)
            Text(move.name).font(.callout.weight(.medium))
            Spacer()
            if verdict, let vs = move.vs.first {
                Text(vs.label).font(.caption.weight(.bold)).foregroundStyle(Self.verdictColor(vs.pct))
            }
            if move.power > 0 { Text("\(move.power)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            Text("\(move.pp)/\(move.maxPp > 0 ? move.maxPp : move.pp) PP").font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    static func verdictColor(_ pct: Int) -> Color {
        switch pct {
        case 0: return .gray
        case ..<100: return .orange
        case 100: return .secondary
        default: return .green
        }
    }
}

// MARK: BAG

private struct BagList: View {
    @ObservedObject var model: CompanionModel
    let items: [Item]
    private static let pockets = ["ITEMS", "POKé BALLS", "TMs & HMs", "BERRIES", "KEY ITEMS", "MEDICINE", "MAIL",
                                  "BATTLE ITEMS", "MEGA STONES"]

    var body: some View {
        if items.isEmpty {
            Text("The bag is empty.").foregroundStyle(.secondary).frame(maxHeight: .infinity)
        } else {
            // The cursor counts the items in the order shown (pocket by pocket), as model.rowCount does.
            let rows = items.enumerated().sorted { ($0.element.pocket, $0.offset) < ($1.element.pocket, $1.offset) }
            ScrollViewReader { scroll in
                List {
                    ForEach(Dictionary(grouping: rows.indices, by: { rows[$0].element.pocket }).keys.sorted(), id: \.self) { pocket in
                        Section(pocket < Self.pockets.count ? Self.pockets[pocket] : "OTHER") {
                            ForEach(rows.indices.filter { rows[$0].element.pocket == pocket }, id: \.self) { i in
                                let item = rows[i].element
                                HStack {
                                    Text(item.name)
                                    Spacer()
                                    if item.qty > 1 { Text("×\(item.qty)").monospacedDigit().foregroundStyle(.secondary) }
                                }
                                .listRowBackground(i == model.cursor ? Color.accentColor.opacity(0.25) : Color.clear)
                                .id(i)
                            }
                        }
                    }
                }
                .onChange(of: model.cursor) { _, i in withAnimation { scroll.scrollTo(i) } }
            }
        }
    }
}

// MARK: pieces

struct MonIcon: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).interpolation(.none).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
    }
}

struct HpBar: View {
    let hp: Int
    let maxHp: Int

    var body: some View {
        let f = maxHp > 0 ? min(max(Double(hp) / Double(maxHp), 0), 1) : 0
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(f > 0.5 ? Color.green : f > 0.2 ? Color.yellow : Color.red)
                    .frame(width: g.size.width * f)
            }
        }
        .frame(height: 6)
    }
}

struct TypeTag: View {
    let type: String

    var body: some View {
        Text(type.uppercased())
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(TypeColors.of(type)))
    }
}

struct StatusTag: View {
    let status: String

    var body: some View {
        Text(status)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(status == "FNT" ? Color.gray : Color.purple))
    }
}

private struct FlowTags: View {
    let tags: [String]
    let colors: [Color]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 4, alignment: .leading)], alignment: .leading,
                  spacing: 4) {
            ForEach(Array(tags.enumerated()), id: \.offset) { i, tag in
                Text(tag.uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(colors[i]))
            }
        }
    }
}

enum TypeColors {
    static func of(_ type: String) -> Color {
        let key = type.uppercased().split(separator: " ").first.map(String.init) ?? ""
        switch key {
        case "NORMAL": return Color(red: 0.66, green: 0.66, blue: 0.47)
        case "FIRE": return Color(red: 0.93, green: 0.50, blue: 0.19)
        case "WATER": return Color(red: 0.39, green: 0.56, blue: 0.94)
        case "ELECTRIC": return Color(red: 0.85, green: 0.70, blue: 0.10)
        case "GRASS": return Color(red: 0.47, green: 0.78, blue: 0.30)
        case "ICE": return Color(red: 0.45, green: 0.78, blue: 0.78)
        case "FIGHTING", "FIGHT": return Color(red: 0.75, green: 0.19, blue: 0.16)
        case "POISON": return Color(red: 0.64, green: 0.24, blue: 0.63)
        case "GROUND": return Color(red: 0.80, green: 0.68, blue: 0.36)
        case "FLYING": return Color(red: 0.66, green: 0.56, blue: 0.95)
        case "PSYCHIC", "PSYCHC": return Color(red: 0.98, green: 0.33, blue: 0.53)
        case "BUG": return Color(red: 0.62, green: 0.69, blue: 0.10)
        case "ROCK": return Color(red: 0.71, green: 0.63, blue: 0.21)
        case "GHOST": return Color(red: 0.45, green: 0.34, blue: 0.59)
        case "DRAGON": return Color(red: 0.44, green: 0.21, blue: 0.99)
        case "DARK": return Color(red: 0.44, green: 0.34, blue: 0.27)
        case "STEEL": return Color(red: 0.55, green: 0.55, blue: 0.65)
        case "FAIRY": return Color(red: 0.84, green: 0.52, blue: 0.68)
        default: return .gray
        }
    }
}
