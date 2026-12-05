// Copyright (c) 2026 nadogaebal. All rights reserved. (LICENSE 참고)
// 예전 macOS 런치패드: 전체 화면 7×5 격자, 쪽 넘김, 검색, 폴더, 끌어서 정리, 흔들기 모드·삭제, F4 단축키.
import SwiftUI
import AppKit
import Carbon
import simd
import ServiceManagement

let cols = 7, rows = 5, perPage = cols * rows
let folderCols = 6, folderRows = 4   // 폴더 한 쪽에 6×4

// 첫 화면 한 칸: 앱(path) 또는 폴더(name + apps)
struct Entry: Codable, Identifiable {
    var id = UUID()
    var path: String? = nil
    var name = ""
    var apps: [String] = []
    var key: String { path ?? id.uuidString }
}

struct Grid {
    let size: CGSize, cols: Int, rows: Int, cw: CGFloat, ch: CGFloat
    init(size: CGSize, cols: Int, rows: Int, frac: CGFloat) {
        self.size = size; self.cols = cols; self.rows = rows
        cw = size.width * frac / CGFloat(cols); ch = size.height / CGFloat(rows)
    }
    init(cells: Int, cols: Int, cw: CGFloat, ch: CGFloat) {
        rows = max(1, (cells + cols - 1) / cols); self.cols = cols; self.cw = cw; self.ch = ch
        size = CGSize(width: cw * CGFloat(cols), height: ch * CGFloat(rows))
    }
    var left: CGFloat { (size.width - cw * CGFloat(cols)) / 2 }
    var icon: CGFloat { min(cw, ch) * 0.62 }
    var per: Int { cols * rows }
    func center(_ i: Int, page: Int) -> CGPoint {
        let p = i / per, s = i % per
        return CGPoint(x: CGFloat(p - page) * size.width + left + (CGFloat(s % cols) + 0.5) * cw,
                       y: (CGFloat(s / cols) + 0.5) * ch)
    }
    // 손가락 위치의 칸 번호, 그리고 아이콘 한가운데(폴더 만들기) 위인지
    func slot(_ p: CGPoint, page: Int) -> (index: Int, near: Bool)? {
        let col = Int(floor((p.x - left) / cw)), row = Int(floor(p.y / ch))
        guard (0..<cols).contains(col), (0..<rows).contains(row) else { return nil }
        let i = page * per + row * cols + col, c = center(i, page: page)
        return (i, hypot(p.x - c.x, p.y - (c.y - 10)) < icon * 0.4)
    }
}

struct Drag {
    let key: String, ctx: UUID?   // ctx: 폴더 안에서 끄는 중이면 그 폴더
    var loc: CGPoint
    var moved = false
    var out = false
    var merge: UUID? = nil
    var target: CGPoint? = nil   // merge 대상 칸 가운데
    var sink = false             // 폴더로 빨려 들어가는 중
    var hover: Int? = nil   // 순서 바꾸기를 기다리는 칸
    let start = Date()
}

let categories = ["productivity": "생산성", "utilities": "유틸리티", "developer-tools": "개발자 도구",
    "social-networking": "소셜 네트워킹", "entertainment": "엔터테인먼트", "music": "음악",
    "photography": "사진", "video": "비디오", "education": "교육", "business": "비즈니스",
    "graphics-design": "그래픽 및 디자인", "news": "뉴스", "finance": "금융", "lifestyle": "라이프스타일",
    "reference": "참고", "travel": "여행", "weather": "날씨", "sports": "스포츠",
    "healthcare-fitness": "건강 및 피트니스", "medical": "의료"]

// 앱이 Info.plist에 적어 둔 분류의 한국어 이름(없으면 nil)
func category(_ p: String) -> String? {
    guard let c = (Bundle(path: p)?.infoDictionary?["LSApplicationCategoryType"] as? String)?
        .components(separatedBy: ".").last else { return nil }
    return c.hasSuffix("games") ? "게임" : categories[c]
}

func folderName(_ a: String, _ b: String) -> String { category(a) ?? category(b) ?? "폴더" }

@Observable final class Model {
    var entries: [Entry] = []
    var names: [String: String] = [:]
    var icons: [String: NSImage] = [:]
    var deletable: Set<String> = []    // 지울 수 있는 앱: 시스템 앱(/System, 읽기 전용)만 빼고 모두
    var query = "" { didSet { selected = 0; page = 0 } }
    var page = 0
    var selected = 0
    var editing = false { didSet { if !editing { picked = [] } } }
    var picked: Set<String> = []   // ⌘+클릭으로 고른 앱
    var openFolder: UUID? { didSet { folderPage = 0 } }
    var folderPage = 0
    var drag: Drag?
    var shown = false
    var persist = true
    @ObservationIgnored var lastEdgeFlip = Date.distantPast

    var list: [Entry] {
        guard !query.isEmpty else { return entries }
        return entries.flatMap { $0.path.map { [$0] } ?? $0.apps }
            .filter { (names[$0] ?? "").localizedCaseInsensitiveContains(query) }
            .map { Entry(path: $0) }
    }
    var pageCount: Int { max(1, (list.count + perPage - 1) / perPage) }
    var folderPages: Int {
        let n = entries.first { $0.id == openFolder }?.apps.count ?? 0
        return max(1, (n + folderCols * folderRows - 1) / (folderCols * folderRows))
    }
    func icon(_ p: String) -> NSImage { icons[p] ?? NSWorkspace.shared.icon(forFile: p) }

    func flip(_ d: Int) {
        if openFolder != nil {   // 폴더가 열려 있으면 폴더 안 쪽을 넘김
            let p = min(max(folderPage + d, 0), folderPages - 1)
            if p != folderPage { withAnimation(.spring(duration: 0.25)) { folderPage = p } }
            return
        }
        let p = min(max(page + d, 0), pageCount - 1)
        if p != page { withAnimation(.spring(duration: 0.25)) { page = p } }
    }
    func moveSel(_ d: Int) {
        guard !list.isEmpty else { return }
        selected = min(max(selected + d, 0), list.count - 1)
        if selected / perPage != page { withAnimation(.spring(duration: 0.25)) { page = selected / perPage } }
    }

    // 설치된 앱을 다시 읽어 배치에 반영: 지워진 앱은 빼고 새 앱은 끝에 붙임
    func sync() {
        let fm = FileManager.default
        var found: [String] = []
        for d in ["/Applications", "/Applications/Utilities", "/System/Applications",
                  "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".app") {
                let p = d + "/" + f
                guard p != Bundle.main.bundlePath, !found.contains(where: { $0.hasSuffix("/" + f) }) else { continue }
                found.append(p)
                if names[p] == nil {
                    var n = fm.displayName(atPath: p)
                    if n.hasSuffix(".app") { n.removeLast(4) }
                    names[p] = n
                    icons[p] = NSWorkspace.shared.icon(forFile: p)
                }
            }
        }
        deletable = Set(found.filter { !$0.hasPrefix("/System/") })
        if entries.isEmpty, persist, let d = UserDefaults.standard.data(forKey: "layout"),
           let e = try? JSONDecoder().decode([Entry].self, from: d) { entries = e }
        apply(installed: found)
        save()
    }

    func apply(installed: [String]) {
        let set = Set(installed)
        entries = entries.compactMap { e in
            if let p = e.path { return set.contains(p) ? e : nil }
            var f = e
            f.apps = f.apps.filter(set.contains)
            return f.apps.count > 1 ? f : f.apps.first.map { Entry(path: $0) }
        }
        let known = Set(entries.flatMap { $0.path.map { [$0] } ?? $0.apps })
        entries += installed.filter { !known.contains($0) }
            .sorted { (names[$0] ?? $0).localizedStandardCompare(names[$1] ?? $1) == .orderedAscending }
            .map { Entry(path: $0) }
    }

    // 자동 정리: 밖에 있는 앱을 분류별 폴더로 묶음. 같은 이름 폴더가 있으면 거기 넣고,
    // 분류가 없거나 그 분류 앱이 하나뿐이면 그대로 둠. 이미 있는 폴더 속 앱은 건드리지 않음.
    func organize(_ cat: (String) -> String? = category) {
        var count: [String: Int] = [:]
        for e in entries {
            if let p = e.path { if let c = cat(p) { count[c, default: 0] += 1 } }
            else { count[e.name, default: 0] += 2 }
        }
        var out = entries, at: [String: Int] = [:]
        for (i, e) in out.enumerated() where e.path == nil && at[e.name] == nil { at[e.name] = i }
        for i in out.indices {
            guard let p = out[i].path, let c = cat(p), count[c]! > 1 else { continue }
            if let j = at[c] { out[j].apps.append(p); out[i] = Entry() }   // 빈 칸은 아래에서 지움
            else { at[c] = i; out[i] = Entry(name: c, apps: [p]) }
        }
        out.removeAll { $0.path == nil && $0.apps.isEmpty }
        withAnimation(.spring(duration: 0.4)) { entries = out; page = min(page, pageCount - 1) }
        save()
    }

    // 고른 앱을 한 폴더로 묶음: 폴더는 처음 고른 칸 자리에 생김
    func groupPicked() {
        let ps = entries.compactMap { $0.path }.filter { picked.contains($0) }
        guard ps.count > 1, let at = entries.firstIndex(where: { $0.path == ps[0] }) else { return }
        let name = ps.lazy.compactMap { category($0) }.first ?? "폴더"
        withAnimation(.spring(duration: 0.4)) {
            entries.removeAll { $0.path.map(picked.contains) == true }
            entries.insert(Entry(name: name, apps: ps), at: min(at, entries.count))
            picked = []
            page = min(page, pageCount - 1)
        }
        save()
    }

    func save() {
        guard persist, let d = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(d, forKey: "layout")
    }

    // MARK: 누르기·끌기 (한 제스처로 누름, 길게 누름, 끌기를 모두 처리)
    func changed(_ key: String, ctx: UUID?, _ v: DragGesture.Value, _ g: Grid) {
        if drag == nil {
            drag = Drag(key: key, ctx: ctx, loc: v.location)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                if let s = self, s.drag?.key == key, s.drag?.moved == false, s.query.isEmpty { s.editing = true }
            }
        }
        guard drag?.key == key else { return }
        drag!.loc = v.location
        guard query.isEmpty, drag!.moved || hypot(v.translation.width, v.translation.height) > 6 else { return }
        if !drag!.moved { withAnimation(.spring(duration: 0.25)) { drag!.moved = true } }   // 집어 들 때 살짝 커짐
        editing = true
        if let fid = ctx { moveInFolder(fid, key, v.location, g) } else { moveInMain(key, v.location, g) }
    }

    func ended(_ key: String, tap: () -> Void) {
        guard let d = drag, d.key == key else { return }
        // 폴더에 넣을 땐 제자리로 돌아가지 않고 대상 칸으로 작아지며 빨려 들어간 뒤 합침
        if d.moved, d.ctx == nil, let t = d.merge, let c = d.target {
            withAnimation(.easeIn(duration: 0.2)) { drag!.loc = c; drag!.sink = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let s = self else { return }
                withAnimation(.spring(duration: 0.35, bounce: 0.3)) { s.drag = nil; s.merge(key, into: t) }
                s.save()
            }
            return
        }
        withAnimation(.spring(duration: 0.35, bounce: 0.2)) { drag = nil }   // 놓으면 제자리로 미끄러져 들어감
        if !d.moved {
            if Date().timeIntervalSince(d.start) < 0.5 { tap() }
            return
        }
        if let fid = d.ctx {
            if d.out { moveOut(key, from: fid) }
        }
        save()
    }

    func moveInMain(_ key: String, _ loc: CGPoint, _ g: Grid) {
        if loc.x < 30 || loc.x > g.size.width - 30 {   // 화면 가장자리로 끌면 옆 쪽으로
            if Date().timeIntervalSince(lastEdgeFlip) > 0.7 { flip(loc.x < 30 ? -1 : 1); lastEdgeFlip = Date() }
            return
        }
        drag?.merge = nil
        guard let from = entries.firstIndex(where: { $0.key == key }),
              let (idx, near) = g.slot(loc, page: page) else { return }
        if near, idx < entries.count, idx != from, entries[from].path != nil {
            drag?.merge = entries[idx].id
            drag?.target = g.center(idx, page: page)
            drag?.hover = nil
            return
        }
        // 지나가기만 할 땐 안 비킴: 한 칸 위에 0.2초 머물러야 순서를 바꿈(폴더에 넣으러 가는 길에 피하지 않게)
        let to = min(idx, entries.count - 1)
        guard to != from else { drag?.hover = nil; return }
        guard drag?.hover != to else { return }
        drag?.hover = to
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let s = self, s.drag?.key == key, s.drag?.hover == to, s.drag?.merge == nil,
                  let f = s.entries.firstIndex(where: { $0.key == key }) else { return }
            withAnimation(.smooth(duration: 0.4)) { s.move(&s.entries, f, to) }
            s.drag?.hover = nil
        }
    }

    func moveInFolder(_ fid: UUID, _ path: String, _ loc: CGPoint, _ g: Grid) {
        guard let fi = entries.firstIndex(where: { $0.id == fid }) else { return }
        let inside = CGRect(origin: .zero, size: g.size).insetBy(dx: -30, dy: -80).contains(loc)
        drag?.out = !inside
        if inside, loc.x < 0 || loc.x > g.size.width {   // 폴더 양옆 가장자리로 끌면 옆 쪽으로
            if Date().timeIntervalSince(lastEdgeFlip) > 0.7 { flip(loc.x < 0 ? -1 : 1); lastEdgeFlip = Date() }
            return
        }
        guard inside, let (idx, _) = g.slot(loc, page: folderPage),
              let from = entries[fi].apps.firstIndex(of: path) else { return }
        withAnimation(.smooth(duration: 0.4)) { move(&entries[fi].apps, from, min(idx, entries[fi].apps.count - 1)) }
    }

    // 끄는 중인 아이콘이면 손가락 위치, 아니면 nil
    func lifted(_ key: String, _ ctx: UUID?) -> CGPoint? {
        guard let d = drag, d.moved, d.key == key, d.ctx == ctx else { return nil }
        return d.loc
    }

    // 애니메이션은 부르는 쪽에서 감쌈: inout은 함수가 끝난 뒤에 써 넣어서 여기서 감싸면 애니메이션이 안 걸림
    func move<T>(_ a: inout [T], _ from: Int, _ to: Int) {
        guard from != to else { return }
        a.insert(a.remove(at: from), at: to)
    }

    // 앱을 다른 앱 위에 놓으면 폴더가 생기고, 폴더 위에 놓으면 들어감
    func merge(_ key: String, into tid: UUID) {
        guard let ai = entries.firstIndex(where: { $0.key == key }), let p = entries[ai].path else { return }
        entries.remove(at: ai)
        guard let ti = entries.firstIndex(where: { $0.id == tid }) else { return }
        if let t = entries[ti].path {
            entries[ti] = Entry(name: folderName(t, p), apps: [t, p])
        } else {
            entries[ti].apps.append(p)
        }
    }

    // 폴더 밖으로 끌어 놓으면 폴더 바로 뒤로 빠짐. 한 개만 남으면 폴더가 풀림.
    func moveOut(_ path: String, from fid: UUID) {
        guard let fi = entries.firstIndex(where: { $0.id == fid }) else { return }
        entries[fi].apps.removeAll { $0 == path }
        entries.insert(Entry(path: path), at: fi + 1)
        if entries[fi].apps.count == 1 { entries[fi] = Entry(path: entries[fi].apps[0]) }
        openFolder = nil
    }

    func tapMain(_ e: Entry) {
        if !query.isEmpty, let p = e.path { launch(p) }
        else if let p = e.path, NSEvent.modifierFlags.contains(.command) {
            editing = true
            if !picked.insert(p).inserted { picked.remove(p) }
        }
        else if e.path == nil { openFolder = e.id }
        else if editing { editing = false }
        else { launch(e.path!) }
    }
    func tapInFolder(_ p: String) { editing ? (editing = false) : launch(p) }

    func trash(_ p: String) {
        // 확인 창 없음: 휴지통이라 되살릴 수 있고, 확인 창이 런치패드 창(.statusBar) 뒤로 숨었음
        NSWorkspace.shared.recycle([URL(fileURLWithPath: p)]) { _, err in
            DispatchQueue.main.async {
                if err != nil {  // 앱 스토어 앱은 관리자 소유라 Finder에 맡겨 암호를 묻게 함
                    (NSApp.delegate as? AppDelegate)?.hide()  // 암호 창이 런치패드 뒤에 가리지 않게
                    let esc = p.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                    var e: NSDictionary?
                    NSAppleScript(source: "tell application \"Finder\" to delete (POSIX file \"\(esc)\" as alias)")?
                        .executeAndReturnError(&e)
                }
                self.sync()
            }
        }
    }
}

func launch(_ p: String) {
    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: .init()) { _, _ in }
    (NSApp.delegate as? AppDelegate)?.hide()
}

// 독 설정(persistent-apps) 끝에 앱을 더하고 독을 다시 띄움. 이미 있으면 안 더함
func addToDock(_ p: String) {
    let d = UserDefaults(suiteName: "com.apple.dock")!
    var apps = d.array(forKey: "persistent-apps") as? [[String: Any]] ?? []
    let url = URL(fileURLWithPath: p).absoluteString
    let has = apps.contains { (($0["tile-data"] as? [String: Any])?["file-data"] as? [String: Any])?["_CFURLString"] as? String == url }
    guard !has else { return }
    apps.append(["tile-data": ["file-data": ["_CFURLString": url, "_CFURLStringType": 15]], "tile-type": "file-tile"])
    d.set(apps, forKey: "persistent-apps"); d.synchronize()
    Process.launchedProcess(launchPath: "/usr/bin/killall", arguments: ["Dock"])
}

// MARK: 화면

struct FolderIcon: View {
    let apps: [String], m: Model, size: CGFloat
    var body: some View {
        let s = size * 0.19, gap = size * 0.05  // 가장자리 여백 ~0.09: 둥근 모서리에 안 붙게
        RoundedRectangle(cornerRadius: size * 0.22).fill(.white.opacity(0.25))
            .frame(width: size * 0.85, height: size * 0.85)
            .overlay(
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(s), spacing: gap), count: 3), spacing: gap) {
                    ForEach(apps.prefix(9), id: \.self) { Image(nsImage: m.icon($0)).resizable().frame(width: s, height: s) }
                }
                .frame(width: s * 3 + gap * 2, height: s * 3 + gap * 2, alignment: .top)
            )
            .frame(width: size, height: size)
    }
}

struct TileFace: View {
    let m: Model, e: Entry, g: Grid
    var body: some View {
        let merging = m.drag?.merge == e.id
        TimelineView(.animation(paused: !m.editing)) { t in
            VStack(spacing: 6) {
                ZStack(alignment: .topLeading) {
                    if merging {
                        RoundedRectangle(cornerRadius: g.icon * 0.22).fill(.white.opacity(0.3))
                            .frame(width: g.icon * 1.05, height: g.icon * 1.05)
                            .frame(width: g.icon, height: g.icon)
                    }
                    if let p = e.path {
                        Image(nsImage: m.icon(p)).resizable().frame(width: g.icon, height: g.icon)
                    } else {
                        FolderIcon(apps: e.apps, m: m, size: g.icon)
                    }
                    if let p = e.path, m.picked.contains(p) {
                        RoundedRectangle(cornerRadius: g.icon * 0.22).fill(.white.opacity(0.3))
                            .frame(width: g.icon * 1.05, height: g.icon * 1.05)
                            .frame(width: g.icon, height: g.icon)
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 22))
                            .symbolRenderingMode(.palette).foregroundStyle(.white, .blue)
                            .frame(width: g.icon, height: g.icon, alignment: .bottomTrailing)
                    }
                    if m.editing, let p = e.path, m.deletable.contains(p) {
                        Button { m.trash(p) } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 22))
                                .symbolRenderingMode(.palette).foregroundStyle(.black, .white.opacity(0.9))
                        }
                        .buttonStyle(.plain).offset(x: -4, y: -4)
                    }
                }
                .scaleEffect(merging ? 1.12 : 1)
                .animation(.spring(duration: 0.25), value: merging)
                Text(e.path.map { m.names[$0] ?? "" } ?? e.name)
                    .font(.system(size: 13)).foregroundStyle(.white)
                    .lineLimit(1).frame(maxWidth: g.cw * 0.9).shadow(radius: 2)
            }
            .rotationEffect(.degrees(m.editing
                ? sin(t.date.timeIntervalSinceReferenceDate * 22 + Double(abs(e.key.hashValue % 100))) * 1.5 : 0))
        }
        .frame(width: g.cw, height: g.ch)
    }
}

struct Tile: View {
    let m: Model, e: Entry, g: Grid, ctx: UUID?
    let tap: () -> Void
    var body: some View {
        let lifted = m.drag?.moved == true && m.drag?.key == e.key
        let sink = lifted && m.drag?.sink == true
        let pressed = m.drag?.key == e.key && m.drag?.moved == false
        TileFace(m: m, e: e, g: g)
            .brightness(pressed ? -0.3 : 0)
            .scaleEffect(sink ? 0.35 : lifted ? 1.12 : 1)
            .opacity(sink ? 0 : lifted ? 0.9 : 1)
            .shadow(color: .black.opacity(lifted ? 0.35 : 0), radius: 12, y: 6)
            // 칸 전체가 아니라 아이콘+이름만 눌리게(빈틈을 누르면 닫히도록). 이름 줄 높이는 약 22pt
            .contentShape(Path(CGRect(x: (g.cw - g.icon * 1.15) / 2, y: (g.ch - g.icon - 22) / 2,
                                      width: g.icon * 1.15, height: g.icon + 22)))
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(ctx == nil ? "grid" : "folder"))
                .onChanged { m.changed(e.key, ctx: ctx, $0, g) }
                .onEnded { _ in m.ended(e.key, tap: tap) })
            .contextMenu {
                if let p = e.path {
                    Button("독에 추가") { addToDock(p) }
                    Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                    if m.deletable.contains(p) { Divider(); Button("휴지통으로 옮기기") { m.trash(p) } }
                }
            }
    }
}

struct FolderPanel: View {
    @Bindable var m: Model
    let fid: UUID, main: Grid
    var body: some View {
        if let fi = m.entries.firstIndex(where: { $0.id == fid }) {
            // 한 쪽은 6×4까지, 넘치면 쪽을 나눔. 폴더 창이 화면을 넘치면 바깥 배치가 바뀌며 무한 반복으로 멈춤
            let apps = m.entries[fi].apps.map { Entry(path: $0) }
            let g = Grid(cells: min(apps.count, folderCols * folderRows), cols: min(max(apps.count, 1), folderCols),
                         cw: main.cw, ch: main.ch)
            let dragging = m.drag?.moved == true && m.drag?.ctx == fid
                VStack(spacing: 10) {
                    TextField("폴더 이름", text: $m.entries[fi].name)
                        .textFieldStyle(.plain).font(.system(size: 28, weight: .semibold))
                        .multilineTextAlignment(.center).foregroundStyle(.white).frame(width: 400)
                        .onSubmit { m.save() }
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(apps.enumerated()), id: \.element.key) { i, e in
                            // 끄는 중엔 잘라 내지 않고(끌어낸 아이콘이 잘려서) 다른 쪽 앱을 숨김
                            let here = i / g.per == m.folderPage || m.lifted(e.key, fid) != nil
                            let shown = !dragging || here
                            Tile(m: m, e: e, g: g, ctx: fid) { m.tapInFolder(e.path!) }
                                .position(m.lifted(e.key, fid) ?? g.center(i, page: m.folderPage))
                                .zIndex(m.lifted(e.key, fid) == nil ? 0 : 1)
                                .opacity(shown ? 1 : 0).allowsHitTesting(here)   // .mask는 그림만 자르고 누르기는 못 막음
                        }
                    }
                    .frame(width: g.size.width, height: g.size.height)
                    // 평소엔 폴더 폭 밖을 잘라 쪽이 옆으로 밀려 들어오게 함(위아래는 안 자름)
                    .mask { Rectangle().frame(width: dragging ? 100_000 : g.size.width, height: 100_000) }
                    .coordinateSpace(name: "folder")
                    if m.folderPages > 1 {
                        HStack(spacing: 10) {
                            ForEach(0..<m.folderPages, id: \.self) { i in
                                Circle().fill(.white.opacity(i == m.folderPage ? 0.9 : 0.35))
                                    .frame(width: 8, height: 8)
                                    .onTapGesture { m.flip(i - m.folderPage) }
                            }
                        }
                    }
                }
                .padding(30)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30))
                .overlay(RoundedRectangle(cornerRadius: 30).stroke(.white.opacity(0.15)))
                .shadow(color: .black.opacity(0.3), radius: 30, y: 10)
                .environment(\.colorScheme, .dark)
                .onDisappear { m.save() }
        }
    }
}

struct LaunchView: View {
    @Bindable var m: Model
    @FocusState private var searchFocused: Bool
    @State private var gridFrame = CGRect.zero   // 격자 자리(화면 기준), 폴더가 열릴 자리 계산용
    @State private var screen = CGSize(width: 1, height: 1)

    var body: some View {
        ZStack {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.7))
                TextField("검색", text: $m.query)
                    .textFieldStyle(.plain).foregroundStyle(.white)
                    .focused($searchFocused)
                    .onSubmit { if let p = m.list[safe: m.selected]?.path { launch(p) } }
            }
            .padding(.vertical, 5).padding(.horizontal, 10).frame(width: 240)
            .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.25)))
            // 흔들기 모드일 때만 보이는 자동 정리 버튼
            .overlay(alignment: .leading) {
                if m.editing && m.query.isEmpty {
                    HStack(spacing: 8) {
                        if m.picked.count > 1 {
                            Button("\(m.picked.count)개 폴더로 묶기") { m.groupPicked() }
                                .buttonStyle(.plain).foregroundStyle(.white)
                                .padding(.vertical, 5).padding(.horizontal, 10)
                                .background(.blue.opacity(0.7), in: Capsule())
                        }
                        Button("폴더 자동 정리") { m.organize() }
                            .buttonStyle(.plain).foregroundStyle(.white)
                            .padding(.vertical, 5).padding(.horizontal, 10)
                            .background(.white.opacity(0.2), in: Capsule())
                    }
                    .fixedSize().offset(x: 250)
                }
            }
            .padding(.top, 50).padding(.bottom, 30)

            GeometryReader { geo in
                let g = Grid(size: geo.size, cols: cols, rows: rows, frac: 0.8)
                let list = m.list
                ZStack(alignment: .topLeading) {
                    ForEach(Array(list.enumerated()), id: \.element.key) { i, e in
                        Tile(m: m, e: e, g: g, ctx: nil) { m.tapMain(e) }
                            .background {
                                if !m.query.isEmpty && i == m.selected {
                                    RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.2))
                                        .frame(width: g.icon * 1.4, height: g.ch * 0.92)
                                }
                            }
                            .position(m.lifted(e.key, nil) ?? g.center(i, page: m.page))
                            .zIndex(m.lifted(e.key, nil) == nil ? 0 : 1)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .coordinateSpace(name: "grid")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("screen")) } action: { gridFrame = $0 }
            }

            HStack(spacing: 10) {
                ForEach(0..<m.pageCount, id: \.self) { i in
                    Circle().fill(.white.opacity(i == m.page ? 0.9 : 0.35))
                        .frame(width: 8, height: 8)
                        .onTapGesture { m.flip(i - m.page) }
                }
            }
            .opacity(m.pageCount > 1 ? 1 : 0)
            .padding(.vertical, 40)
        }
        .blur(radius: m.openFolder == nil ? 0 : 24)

        if let f = m.openFolder {
            let g = Grid(size: gridFrame.size, cols: cols, rows: rows, frac: 0.8)
            let c = m.list.firstIndex { $0.id == f }.map { g.center($0, page: m.page) }
                .map { CGPoint(x: $0.x + gridFrame.minX, y: $0.y + gridFrame.minY) }
                ?? CGPoint(x: screen.width / 2, y: screen.height / 2)
            Color.black.opacity(0.25).contentShape(Rectangle())
                .onTapGesture { m.editing ? (m.editing = false) : (m.openFolder = nil) }
                .transition(.opacity)
            FolderPanel(m: m, fid: f, main: g)
                .transition(.scale(scale: 0.2, anchor: UnitPoint(x: c.x / screen.width, y: c.y / screen.height))
                    .combined(with: .opacity))
        }
        }
        .coordinateSpace(name: "screen")
        .onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0 }
        .animation(.spring(duration: 0.35, bounce: 0.15), value: m.openFolder)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 아이콘이 없는 빈 곳: 흔들기 중이면 멈추고, 아니면 닫음
        .background(Color.black.opacity(0.25).contentShape(Rectangle()).onTapGesture {
            m.editing ? (m.editing = false) : (NSApp.delegate as? AppDelegate)?.hide()
        })
        .scaleEffect(m.shown ? 1 : 1.08)
        .onChange(of: m.shown) { if m.shown { searchFocused = true } }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: 창, 키, 단축키

// 앱을 앞으로 부르지 않는 패널이라 다른 앱 전체 화면 공간에서도 그 자리에 뜸
final class KeyWindow: NSPanel {
    override var canBecomeKey: Bool { true } // 테두리 없는 창도 글자 입력을 받게
}

var hotKeyAction: (() -> Void)?

func registerHotKey() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in hotKeyAction?(); return noErr }, 1, &spec, nil, nil)
    var ref: EventHotKeyRef?
    RegisterEventHotKey(UInt32(kVK_F4), 0, EventHotKeyID(signature: 0x4C504144, id: 1),
                        GetApplicationEventTarget(), 0, &ref)
}

// MARK: 네 손가락 오므리기(열기)·벌리기(닫기)
// 시스템은 이 오므리기를 앱에 알려 주지 않아서, 트랙패드 손가락 위치를 내부 기능(MultitouchSupport)으로 직접 읽음.
struct PinchDetector {
    var lo: Float = 0, hi: Float = 0   // 네 손가락을 댄 뒤 가장 좁았던·넓었던 벌어짐
    var done = false
    // 손가락 4개(엄지 포함)일 때만 판단. true = 오므림, false = 벌림, nil = 아직 아님
    // 처음 댄 순간이 아니라 그동안 가장 넓었던(좁았던) 때와 비교해서, 손가락을 대며 살짝 움직여도 놓치지 않음
    mutating func feed(_ pts: [SIMD2<Float>]) -> Bool? {
        guard pts.count == 4 else { lo = 0; hi = 0; done = false; return nil }
        let c = pts.reduce(SIMD2<Float>(), +) / 4
        let spread = pts.map { simd_distance($0, c) }.reduce(0, +) / 4
        if hi == 0 { lo = spread; hi = spread; return nil }
        lo = min(lo, spread); hi = max(hi, spread)
        guard !done else { return nil }
        if spread < hi * 0.75 { done = true; return true }
        if spread > lo * 1.3 { done = true; return false }
        return nil
    }
}

var pinch = PinchDetector()   // 트랙패드 콜백 스레드에서만 씀
var pinchAction: ((Bool) -> Void)?
typealias MTCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

let touchCallback: MTCallback = { _, data, n, _, _ in
    // 손가락 하나당 96바이트, 32바이트 위치에 0~1로 맞춘 x, y가 있음
    let pts = (0..<Int(n)).compactMap { i in
        data.map { SIMD2($0.load(fromByteOffset: i * 96 + 32, as: Float.self),
                         $0.load(fromByteOffset: i * 96 + 36, as: Float.self)) }
    }
    if let pinchIn = pinch.feed(pts) { DispatchQueue.main.async { pinchAction?(pinchIn) } }
    return 0
}

// shortcut: 켜 둔 뒤 새로 연결한 매직 트랙패드는 잠자기에서 깨어날 때 다시 잡힘
func startTrackpads() {
    guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
          let cl = dlsym(h, "MTDeviceCreateList"), let reg = dlsym(h, "MTRegisterContactFrameCallback"),
          let st = dlsym(h, "MTDeviceStart") else { NSLog("Launchpad: 트랙패드 기능 없음"); return }
    let createList = unsafeBitCast(cl, to: (@convention(c) () -> Unmanaged<CFArray>).self)
    let register = unsafeBitCast(reg, to: (@convention(c) (UnsafeRawPointer, MTCallback) -> Void).self)
    let start = unsafeBitCast(st, to: (@convention(c) (UnsafeRawPointer, Int32) -> Int32).self)
    let list = createList().takeUnretainedValue()   // 일부러 놓지 않음: 장치가 계속 살아 있어야 함
    for i in 0..<CFArrayGetCount(list) {
        guard let d = CFArrayGetValueAtIndex(list, i) else { continue }
        register(d, touchCallback)
        _ = start(d, 0)
    }
    NSLog("Launchpad: 트랙패드 %d개 연결", CFArrayGetCount(list))
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let m = Model()
    var window: NSWindow!
    var acc: CGFloat = 0
    var lastFlip = Date.distantPast
    var menuOpen = false

    func applicationDidFinishLaunching(_ n: Notification) {
        let ev = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = ev?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem

        window = KeyWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]   // 다른 앱 전체 화면 위에도 뜨게
        window.hidesOnDeactivate = false
        // 앱이 앞으로 안 나와서 다른 곳을 누르면 창 포커스가 빠지는 걸로 닫음
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [unowned self] _ in
            DispatchQueue.main.async { if NSApp.keyWindow == nil && !self.menuOpen { self.hide() } }
        }
        // 우클릭 메뉴가 뜨면 창 포커스가 잠깐 빠져서 런치패드가 닫혔음: 메뉴가 떠 있는 동안은 안 닫음
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [unowned self] _ in menuOpen = true }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [unowned self] _ in
            menuOpen = false
            window.makeKey()
        }
        window.backgroundColor = .clear
        window.isOpaque = false
        let blur = NSVisualEffectView()
        blur.material = .fullScreenUI
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: LaunchView(m: m))
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        window.contentView = blur

        NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .flagsChanged]) { [unowned self] in handle($0) }
        hotKeyAction = { [unowned self] in window.isVisible ? hide() : show() }
        registerHotKey()
        pinchAction = { [unowned self] pinchIn in pinchIn ? show() : hide() }
        startTrackpads()
        // 잠자기에서 깨면 트랙패드 연결이 끊겨서 다시 붙임
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            startTrackpads()
        }
        // 처음 한 번만 로그인 항목에 넣음(시스템 설정에서 끄면 그대로 둠)
        if !UserDefaults.standard.bool(forKey: "loginItemSet") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "loginItemSet")
        }
        if atLogin { m.sync() } else { show() }
        if CommandLine.arguments.contains("--organize") { m.organize() }   // 터미널에서 한 번 정리할 때
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { show(); return false }
    // 다른 앱으로 넘어가면 사라짐(앱은 계속 켜져 있어서 다음엔 바로 뜸)
    func applicationDidResignActive(_ n: Notification) { hide() }

    func show() {
        guard !(m.shown && window.isVisible) else { return }
        m.sync()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        window.setFrame(screen.frame, display: true)
        window.contentView?.subviews.first?.frame = window.contentView!.bounds
        // 일반 앱의 메뉴 창은 다른 앱 전체 화면 위에 못 떠서 우클릭 메뉴가 바로 닫힘: 떠 있는 동안만 보조 앱으로
        NSApp.setActivationPolicy(.accessory)
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; window.animator().alphaValue = 1 }
        withAnimation(.easeOut(duration: 0.2)) { m.shown = true }
    }

    func hide() {
        guard m.shown else { return }
        withAnimation(.easeIn(duration: 0.15)) { m.shown = false }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; window.animator().alphaValue = 0 }) { [self] in
            guard !m.shown else { return }
            window.orderOut(nil)
            NSApp.setActivationPolicy(.regular)
            m.query = ""; m.editing = false; m.openFolder = nil; m.drag = nil
            m.save()
            if NSApp.isActive { NSApp.hide(nil) }
        }
    }

    func handle(_ e: NSEvent) -> NSEvent? {
        switch e.type {
        case .flagsChanged where e.keyCode == 58 || e.keyCode == 61:   // Option 누르고 있으면 흔들기
            if e.modifierFlags.contains(.option) { m.editing = true } else if m.drag == nil { m.editing = false }
            return e
        case .keyDown:
            if e.keyCode == 53 {   // Esc: 폴더 → 흔들기 → 런치패드 순서로 닫음
                if m.openFolder != nil { m.openFolder = nil }
                else if m.editing { m.editing = false }
                else { hide() }
                return nil
            }
            guard m.openFolder == nil else { return e }   // 폴더 이름 고칠 땐 화살표를 글자 칸에 넘김
            let searching = !m.query.isEmpty
            switch e.keyCode {
            case 123: searching ? m.moveSel(-1) : m.flip(-1); return nil   // ←
            case 124: searching ? m.moveSel(1) : m.flip(1); return nil     // →
            case 125 where searching: m.moveSel(cols); return nil          // ↓
            case 126 where searching: m.moveSel(-cols); return nil         // ↑
            default: return e
            }
        default:
            // 트랙패드 두 손가락 쓸기·마우스 휠로 쪽 넘김. 관성 스크롤은 무시해서 한 번에 한 쪽만.
            guard e.momentumPhase.isEmpty,
                  Date().timeIntervalSince(lastFlip) > 0.2 else { return nil }
            if e.phase == .began { acc = 0 }
            acc += e.scrollingDeltaX + e.scrollingDeltaY
            if abs(acc) > (e.hasPreciseScrollingDeltas ? 15 : 1) {
                m.flip(acc < 0 ? 1 : -1)
                acc = 0
                lastFlip = Date()
            }
            return nil
        }
    }
}

// 배치 규칙 자체 점검: ./Launchpad --selftest
func selfTest() {
    let m = Model()
    m.persist = false
    m.names = ["/a.app": "A", "/b.app": "B", "/c.app": "C"]
    m.apply(installed: ["/c.app", "/a.app", "/b.app"])
    precondition(m.entries.map(\.key) == ["/a.app", "/b.app", "/c.app"], "새 앱은 이름순")
    m.merge("/b.app", into: m.entries[0].id)
    precondition(m.entries.count == 2 && m.entries[0].apps == ["/a.app", "/b.app"] && m.entries[0].name == "폴더", "폴더 만들기")
    m.merge("/c.app", into: m.entries[0].id)
    precondition(m.entries.count == 1 && m.entries[0].apps.count == 3, "폴더에 넣기")
    m.query = "b"
    precondition(m.list.map(\.key) == ["/b.app"], "폴더 안 앱도 검색")
    m.query = ""
    let fid = m.entries[0].id
    m.moveOut("/c.app", from: fid)
    m.moveOut("/b.app", from: fid)
    precondition(m.entries.map(\.key) == ["/a.app", "/b.app", "/c.app"], "하나 남으면 폴더 풀림")
    m.entries = [Entry(path: "/a.app"), Entry(name: "f", apps: ["/b.app", "/x.app"])]
    m.apply(installed: ["/a.app", "/b.app", "/d.app"])
    precondition(m.entries.map(\.key) == ["/a.app", "/b.app", "/d.app"], "지운 앱 빠지고 새 앱은 끝에")
    let cat = ["/a.app": "생산성", "/b.app": "생산성", "/c.app": "음악", "/d.app": "게임", "/e.app": "게임"]
    m.entries = ["/a.app", "/c.app", "/d.app", "/x.app", "/b.app"].map { Entry(path: $0) } + [Entry(name: "게임", apps: ["/f.app", "/g.app"])]
    m.organize { cat[$0] }
    precondition(m.entries[0].apps == ["/a.app", "/b.app"] && m.entries[1].path == "/c.app"
        && m.entries[2].path == "/x.app" && m.entries[3].apps == ["/f.app", "/g.app", "/d.app"] && m.entries.count == 4,
        "자동 정리: 분류별 폴더, 하나뿐인 분류·분류 없음은 그대로, 같은 이름 폴더에 넣음")
    m.entries = [Entry(name: "폴더", apps: ["/a.app", "/b.app"]), Entry(name: "폴더", apps: ["/c.app", "/d.app"])]
    m.organize { cat[$0] }
    precondition(m.entries.count == 2, "이미 있는 폴더끼리는 안 합침")
    m.entries = [Entry(name: "f", apps: (0..<30).map { "/\($0).app" })]
    m.openFolder = m.entries[0].id
    m.flip(1); m.flip(1)
    precondition(m.folderPages == 2 && m.folderPage == 1 && m.page == 0, "폴더 안 쪽 넘기기")
    m.openFolder = nil
    precondition(m.folderPage == 0, "폴더 닫으면 첫 쪽으로")
    let g = Grid(size: CGSize(width: 700, height: 500), cols: 7, rows: 5, frac: 1)
    precondition(g.slot(CGPoint(x: 150, y: 140), page: 1)?.index == 43 && g.slot(CGPoint(x: 150, y: 140), page: 1)?.near == true, "칸 계산")
    var pd = PinchDetector()
    let wide: [SIMD2<Float>] = [[0.2, 0.2], [0.8, 0.2], [0.5, 0.8], [0.5, 0.1]], tight = wide.map { ($0 - [0.5, 0.4]) * 0.5 + [0.5, 0.4] }
    precondition(pd.feed(wide) == nil && pd.feed(tight) == true && pd.feed(tight) == nil, "네 손가락 오므리기는 한 번만")
    precondition(pd.feed([]) == nil && pd.feed(tight) == nil && pd.feed(wide) == false, "네 손가락 벌리기")
    let mid = wide.map { ($0 - [0.5, 0.4]) * 0.72 + [0.5, 0.4] }, wider = wide.map { ($0 - [0.5, 0.4]) * 1.1 + [0.5, 0.4] }
    precondition(pd.feed([]) == nil && pd.feed(wide) == nil && pd.feed(wider) == nil && pd.feed(mid) == true, "살짝 벌렸다 오므려도 잡음")
    precondition(pd.feed([]) == nil && pd.feed(wide) == nil && pd.feed(wide.map { ($0 - [0.5, 0.4]) * 0.9 + [0.5, 0.4] }) == nil, "조금 움직인 건 무시")
    precondition(pd.feed([]) == nil && pd.feed(Array(wide.prefix(3))) == nil && pd.feed(Array(tight.prefix(3))) == nil, "세 손가락은 무시")
    m.entries = ["/a.app", "/b.app", "/c.app", "/d.app"].map { Entry(path: $0) }
    m.picked = ["/d.app", "/b.app"]; m.groupPicked()
    precondition(m.entries.count == 3 && m.entries[1].apps == ["/b.app", "/d.app"] && m.picked.isEmpty, "고른 앱 묶기")
    print("selftest ok")
}

if CommandLine.arguments.contains("--selftest") { selfTest(); exit(0) }
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
