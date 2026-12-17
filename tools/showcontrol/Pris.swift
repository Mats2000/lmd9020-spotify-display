// Pris on the screens: short cues from her private calendar ("Pris Display"), a local fixture
// file, or Show Control itself (a screen gone missing), shown a few seconds at a time on the
// LMD-9020 (a card the display draws and expires by itself) and the LED sign (her head, a word,
// a line). One at a time, each once, never replayed. See pris/README.md.

import AppKit
import EventKit
import Foundation

struct PrisCue {
    enum Source: String { case test, fixture, calendar, local }
    var id: String
    var source: Source
    var headline: String
    var action = "", led = "", scroll = ""
    var from = Date(), until = Date().addingTimeInterval(600)
    var screens: Set<PrisScreen> = [.lmd, .led]
    var made: Date?  // when it was last written in the calendar, for the timings
}

enum PrisScreen: String { case lmd, led }

final class Pris: ObservableObject {
    static let calendarName = "Pris Display"
    static let showFor = 25.0  // seconds a cue stays up, at most

    private let d = UserDefaults.standard
    @Published var on: Bool { didSet { d.set(on, forKey: "prisOn"); note(on ? "switched on" : "switched off") } }
    @Published var guests: Bool { didSet { d.set(guests, forKey: "prisGuests"); if guests { dismiss("guests") } } }
    @Published var quietFrom: Int { didSet { d.set(quietFrom, forKey: "prisQuietFrom") } }  // hours, 0-23
    @Published var quietTo: Int { didSet { d.set(quietTo, forKey: "prisQuietTo") } }
    @Published var cooldown: Int { didSet { d.set(cooldown, forKey: "prisCooldown") } }  // minutes between cues
    @Published private(set) var calendarState = "Looking for the Pris Display calendar…"
    @Published private(set) var current: PrisCue?
    @Published private(set) var lastLine = "Nothing shown yet."
    @Published private(set) var feedState = "Fast reader off: Pris Display comes through macOS Calendar only."
    let feed = PrisFeed()

    // From the show: what's in the way, what's working, and how to reach each screen.
    var blackout: () -> Bool = { false }
    var overridden: (PrisScreen) -> Bool = { _ in false }
    var ready: (PrisScreen) -> Bool = { _ in false }
    var sendLMD: ([UInt8]) -> Void = { _ in }
    var showLED: (PrisCue) -> TimeInterval = { _ in 0 }  // how long it plays
    var stopLED: () -> Void = {}

    private let store = EKEventStore()
    private var calendarCues: [PrisCue] = [], feedCues: [PrisCue] = [], fixtureCues: [PrisCue] = [], localCues: [PrisCue] = []
    // The same event from both readers counts once (the fast reader's copy when there are two).
    private var allCues: [PrisCue] {
        let fast = Set(feedCues.map(\.id))
        return feedCues + calendarCues.filter { !fast.contains($0.id) } + fixtureCues + localCues
    }
    private var firstSeen: [String: Date] = [:], seenBy: Set<String> = []  // when each cue was first read, and by which reader
    private var waits: [String: (since: Date, why: Set<String>)] = [:]
    private var acceptedAt = Date.distantPast
    private var seen: [String: Double]  // cue id -> when it was shown or let go (seconds since 1970)
    private var shownAt = Date.distantPast, shownUntil = Date.distantPast, lmdSentAt = Date.distantPast
    private var lmdID: UInt32 = 0
    private var readAt = Date.distantPast
    private let started = Date()

    init() {
        on = d.bool(forKey: "prisOn")
        guests = d.bool(forKey: "prisGuests")
        quietFrom = d.object(forKey: "prisQuietFrom") as? Int ?? 0
        quietTo = d.object(forKey: "prisQuietTo") as? Int ?? 8
        cooldown = d.object(forKey: "prisCooldown") as? Int ?? 2
        seen = d.dictionary(forKey: "prisSeen") as? [String: Double] ?? [:]
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in self?.readCalendar() }
        DisplayLog.onLine = { [weak self] line in DispatchQueue.main.async { self?.heard(line) } }
        feed.onCues = { [weak self] cues in self?.read(cues, by: "fast reader") }
        feed.onState = { [weak self] s in self?.feedState = s }
        feed.active = { [weak self] in guard let self else { return false } ; return self.on && (self.ready(.lmd) || self.ready(.led)) }
        if feed.configured { feedState = "Fast reader: starting…" }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: Asked for by hand

    // PRIS ONLINE on both screens: past on, quiet hours and the cooldown, not past Blackout or guests.
    func test() {
        offer(PrisCue(id: "test:\(Int(Date().timeIntervalSince1970))", source: .test, headline: "PRIS ONLINE",
                      action: "Show Control can reach both screens.", led: "ONLINE", scroll: "HELLO FROM PRIS"), force: true)
    }

    func dismiss(_ why: String = "dismissed") {
        guard let c = current else { return }
        if c.screens.contains(.lmd) { sendLMD(Self.packet(lmdID, seconds: 0, headline: "", action: "")) }
        if c.screens.contains(.led) { stopLED() }
        finish(c, why)
    }

    // MARK: Each second

    private func tick() {
        if let c = current {
            if blackout() { return dismiss("blackout") }
            if Date() >= shownUntil { finish(c, "shown") }
            return
        }
        if Date().timeIntervalSince(readAt) > 60 { readCalendar(); readFixture() }
        watchScreens()
        let now = Date()
        // Each cue once: what's past its window without being shown is let go, never caught up on.
        for c in allCues where seen[c.id] == nil && c.until <= now.addingTimeInterval(3) && c.from <= now {
            letGo(c, "expired")
        }
        let waiting = allCues.filter { seen[$0.id] == nil && $0.from <= now && $0.until > now.addingTimeInterval(3) }
        guard let next = waiting.min(by: { $0.from < $1.from }) else { return }
        offer(next, force: false)
    }

    // Shows a cue now if nothing holds it; else it waits (and expires with its window).
    private func offer(_ c: PrisCue, force: Bool) {
        guard current == nil else { return }
        let hold: String? = blackout() ? "blackout" : guests ? "guests" : force ? nil
            : !on ? "off" : quiet ? "quiet hours" : Date().timeIntervalSince(shownAt) < Double(cooldown * 60) ? "cooldown" : nil
        let screens = c.screens.filter { ready($0) && !overridden($0) }
        if let hold { return held(c, hold, force) }
        let live = c.screens.filter { ready($0) && overridden($0) }
        if screens.isEmpty { return held(c, live.isEmpty ? "no screen there" : "a live show on \(live.map(\.rawValue).sorted().joined(separator: "+"))", force) }
        let seconds = min(Self.showFor, max(4, c.until.timeIntervalSinceNow))
        var shown = c
        shown.screens = Set(screens)
        current = shown
        seen[c.id] = Date().timeIntervalSince1970
        saveSeen()
        shownAt = Date()
        shownUntil = Date().addingTimeInterval(seconds)
        if screens.contains(.lmd) {
            lmdID = Self.hash(c.id)
            let p = Self.packet(lmdID, seconds: Int(seconds.rounded(.up)), headline: c.headline, action: c.action)
            lmdSentAt = Date()
            sendLMD(p)
            for later in [0.15, 0.4] { DispatchQueue.main.asyncAfter(deadline: .now() + later) { [weak self] in
                if self?.current?.id == c.id { self?.sendLMD(p) }
            } }
        }
        if screens.contains(.led) {
            let plays = showLED(shown)
            shownUntil = max(shownUntil, Date().addingTimeInterval(min(Self.showFor + 3, plays)))
        }
        acceptedAt = Date()
        var how = "accepted, up on \(screens.map(\.rawValue).sorted().joined(separator: "+")) for \(Int(seconds)) s"
        if let seenAt = firstSeen[c.id] { how += ", \(Self.span(acceptedAt.timeIntervalSince(seenAt))) after it was first read" }
        if let w = waits.removeValue(forKey: c.id) { how += "; waited \(Self.span(acceptedAt.timeIntervalSince(w.since))) for \(w.why.sorted().joined(separator: ", "))" }
        if !live.isEmpty { how += "; not on \(live.map(\.rawValue).sorted().joined(separator: "+")): a live show" }
        log(c, how)
    }

    // The sign's first frame of the current cue has gone to it (Panel.swift).
    func ledFirstFrame() {
        if let c = current { log(c, "led: first frame sent \(Self.ms(acceptedAt)) after accepting") }
    }

    static func span(_ s: Double) -> String { s < 10 ? String(format: "%.1f s", s) : s < 120 ? "\(Int(s)) s" : "\(Int(s / 60)) min \(Int(s) % 60) s" }
    private static func ms(_ since: Date) -> String { "\(Int(Date().timeIntervalSince(since) * 1000)) ms" }

    private func held(_ c: PrisCue, _ why: String, _ force: Bool) {
        if force { return log(c, "not shown: \(why)") }
        var w = waits[c.id] ?? (Date(), [])
        if w.why.insert(why).inserted {
            waits[c.id] = w
            log(c, why == "cooldown" ? "waiting: cooldown (\(Self.span(Double(cooldown * 60) - Date().timeIntervalSince(shownAt))) left)" : "waiting: \(why)")
        }
    }

    private func finish(_ c: PrisCue, _ how: String) {
        current = nil
        log(c, how)
        if how != "shown" { shownUntil = .distantPast }
    }

    private func letGo(_ c: PrisCue, _ why: String) {
        seen[c.id] = Date().timeIntervalSince1970
        saveSeen()
        if let w = waits.removeValue(forKey: c.id) { log(c, "\(why) after waiting \(Self.span(Date().timeIntervalSince(w.since))) for \(w.why.sorted().joined(separator: ", "))") }
        else { log(c, why) }
    }

    private var quiet: Bool {
        let h = Calendar.current.component(.hour, from: Date())
        return quietFrom == quietTo ? false : quietFrom < quietTo ? (h >= quietFrom && h < quietTo) : (h >= quietFrom || h < quietTo)
    }

    private func saveSeen() {
        let month = Date().timeIntervalSince1970 - 31 * 86_400
        seen = seen.filter { $0.value > month }
        d.set(seen, forKey: "prisSeen")
    }

    // MARK: The calendar

    // The one calendar titled "Pris Display", or none: two of that name, or none, and nothing is read.
    private func readCalendar() {
        readAt = Date()
        let ok: Bool
        if #available(macOS 14, *) { ok = EKEventStore.authorizationStatus(for: .event) == .fullAccess } else { ok = EKEventStore.authorizationStatus(for: .event) == .authorized }
        guard ok else { return state("No calendar access: allow Show Control under Privacy & Security → Calendars.", []) }
        store.refreshSourcesIfNecessary()
        let named = store.calendars(for: .event).filter { $0.title == Self.calendarName }
        guard named.count == 1, let cal = named.first else {
            // Which accounts the Mac syncs, to see whether the Google one is among them.
            let accounts = Dictionary(grouping: store.calendars(for: .event), by: { $0.source.title }).map { "\($0.key) (\($0.value.count))" }.sorted()
            return state(named.isEmpty ? "No \"\(Self.calendarName)\" calendar on this Mac yet. Calendar accounts here: \(accounts.joined(separator: ", "))."
                         : "\(named.count) calendars are named \"\(Self.calendarName)\": none is read until only one is.", [])
        }
        let now = Date()
        let events = store.events(matching: store.predicateForEvents(withStart: now.addingTimeInterval(-6 * 3600), end: now.addingTimeInterval(86_400), calendars: [cal]))
        let cues = events.compactMap { e -> PrisCue? in
            guard !e.isAllDay, !e.hasRecurrenceRules, e.endDate > e.startDate, let title = e.title, title.hasPrefix("[PRIS]") else { return nil }
            let headline = title.dropFirst(6).trimmingCharacters(in: .whitespaces)
            guard !headline.isEmpty else { return nil }
            // Keyed by the event's own UID, as the fast reader keys it; one shown under the Mac's
            // older key counts as shown.
            let start = Int(e.startDate.timeIntervalSince1970)
            var c = PrisCue(id: "cal:\(e.calendarItemExternalIdentifier ?? e.calendarItemIdentifier):\(start)", source: .calendar, headline: headline)
            if let old = seen["cal:\(e.calendarItemIdentifier):\(start)"], seen[c.id] == nil { seen[c.id] = old }
            (c.from, c.until, c.made) = (e.startDate, e.endDate, e.lastModifiedDate ?? e.creationDate)
            Self.fields(e.notes ?? "", into: &c)
            return c
        }
        state("Reading \"\(Self.calendarName)\" (\(cal.source.title)): \(cues.count) cue\(cues.count == 1 ? "" : "s") today.", cues)
    }

    private func state(_ s: String, _ cues: [PrisCue]) {
        read(cues, by: "macOS Calendar")
        if s != calendarState { calendarState = s; note(s) }
    }

    // A reader's cues; each logged the first time that reader sees it, with how long since it was written.
    private func read(_ cues: [PrisCue], by reader: String) {
        if reader == "fast reader" { feedCues = cues } else { calendarCues = cues }
        // Each reader, the first time it reads a cue not yet shown, or one written in the last 10 minutes
        // (so both readers' timings show for a fresh one).
        for c in cues where (seen[c.id] == nil || (c.made.map { Date().timeIntervalSince($0) < 600 } ?? false)) && seenBy.insert("\(reader)|\(c.id)").inserted {
            if firstSeen[c.id] == nil { firstSeen[c.id] = Date() }
            var line = "first read by \(reader)"
            if let made = c.made { line += ", \(Self.span(Date().timeIntervalSince(made))) after it was written" }
            line += c.from > Date() ? "; starts in \(Self.span(c.from.timeIntervalSinceNow))" : "; its window is open"
            log(c, line)
        }
    }

    // ACTION:, LED: and SCROLL: lines from a description (plain text; any tags taken out).
    static func fields(_ notes: String, into c: inout PrisCue) {
        let plain = notes.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for raw in plain.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch line[..<colon].uppercased() {
            case "ACTION": c.action = value
            case "LED": c.led = value
            case "SCROLL": c.scroll = value
            default: break
            }
        }
    }

    // MARK: The fixture

    // ~/Library/Application Support/Show Control/pris-fixture.json: a list of cues to test with,
    // no Google needed: {"id", "headline", "action", "led", "scroll", "start", "end"} (ISO 8601).
    private func readFixture() {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Show Control/pris-fixture.json")
        guard let data = try? Data(contentsOf: url), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
            fixtureCues = []
            return
        }
        let iso = ISO8601DateFormatter()
        fixtureCues = list.compactMap { f in
            guard let id = f["id"], let headline = f["headline"], let from = f["start"].flatMap(iso.date), let until = f["end"].flatMap(iso.date) else { return nil }
            return PrisCue(id: "fixture:\(id)", source: .fixture, headline: headline, action: f["action"] ?? "", led: f["led"] ?? "",
                           scroll: f["scroll"] ?? "", from: from, until: until)
        }
    }

    // MARK: Show Control's own

    // A screen gone for 3 minutes, or the sign failing to draw again and again: once per incident,
    // shown on the other screen only, and let go after 10 minutes.
    private var reachedAt: [PrisScreen: Date] = [:], misses: [Date] = []
    private var raised = Set<String>()

    private func watchScreens() {
        for s in [PrisScreen.lmd, .led] where ready(s) { reachedAt[s] = Date() }
        guard Date().timeIntervalSince(started) > 180 else { return }
        for (screen, name) in [(PrisScreen.lmd, "LMD-9020"), (.led, "LED SIGN")] {
            let heard = reachedAt[screen] ?? .distantPast
            let gone = heard != .distantPast && Date().timeIntervalSince(heard) > 180
            let key = "local:\(screen.rawValue)-lost:\(Int(heard.timeIntervalSince1970))"
            if !gone { raised = raised.filter { !$0.hasPrefix("local:\(screen.rawValue)-lost") }; continue }
            guard raised.insert(key).inserted else { continue }
            localCues.append(PrisCue(id: key, source: .local, headline: "\(name) OFFLINE", action: "Not heard for 3 minutes: check its power and Wi-Fi.",
                                     led: screen == .lmd ? "LMD OFF" : "", until: Date().addingTimeInterval(600),
                                     screens: [screen == .lmd ? .led : .lmd]))
        }
        misses = misses.filter { Date().timeIntervalSince($0) < 300 }
        if misses.count >= 3 {
            let key = "local:led-render:\(Int(misses[0].timeIntervalSince1970) / 1800)"
            if raised.insert(key).inserted {
                localCues.append(PrisCue(id: key, source: .local, headline: "SIGN NOT DRAWING", action: "The LED sign keeps missing pictures: replug it.",
                                         until: Date().addingTimeInterval(600), screens: [.lmd]))
            }
            misses = []
        }
        localCues = localCues.filter { $0.until > Date() || seen[$0.id] == nil }
    }

    // The display's log lines: its answer to a cue (how long it took), and the sign missing frames.
    private func heard(_ line: String) {
        if line.contains("[panel] the panel stopped answering") { misses.append(Date()) }
        if line.hasPrefix("[panel] cue "), let c = current, line.contains(String(format: "%08x", Self.hash(c.id))), line.contains("drawn") {
            return log(c, "led: drawn on the sign \(Self.ms(acceptedAt)) after accepting")
        }
        guard line.hasPrefix("pris "), let c = current else { return }
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard parts.count >= 3, UInt32(parts[1], radix: 16) == lmdID else { return }
        if parts[2] == "up" { log(c, "lmd: took it \(Self.ms(lmdSentAt)) after it was sent") }
        if parts[2] == "drawn" { log(c, "lmd: drawn on screen \(Self.ms(acceptedAt)) after accepting") }
    }

    // MARK: The display's packet and the log

    // "LMDP", version 1, an id, seconds (0: take it down), the headline's length and bytes, the
    // action's: at most 40 and 96 bytes, cut between characters.
    static func packet(_ id: UInt32, seconds: Int, headline: String, action: String) -> [UInt8] {
        func cut(_ s: String, _ most: Int) -> [UInt8] {
            var out = ""
            for ch in s where (out + String(ch)).utf8.count <= most { out.append(ch) }
            return Array(out.utf8)
        }
        let h = cut(headline, 40), a = cut(action, 96)
        return Array("LMDP".utf8) + [1, UInt8(id >> 24 & 255), UInt8(id >> 16 & 255), UInt8(id >> 8 & 255), UInt8(id & 255),
                                     UInt8(max(0, min(30, seconds))), UInt8(h.count)] + h + [UInt8(a.count)] + a
    }

    static func hash(_ s: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return h == 0 ? 1 : h
    }

    // ~/Library/Logs/Show Control/pris.log: a cue's id and what became of it, never its words.
    private let logFile: FileHandle? = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Show Control")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("pris.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let f = try? FileHandle(forWritingTo: url)
        f?.seekToEndOfFile()
        return f
    }()
    private let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f }()

    private func log(_ c: PrisCue, _ what: String) {
        note("\(c.source.rawValue) \(c.id): \(what)")
        lastLine = "\(c.source == .test ? "Test" : c.source == .local ? "Show Control" : c.source == .fixture ? "Fixture" : "Calendar") cue: \(what), \(stamp.string(from: Date()).suffix(12).prefix(8))."
    }

    private func note(_ s: String) {
        logFile?.write(Data((stamp.string(from: Date()) + "  " + s + "\n").utf8))
        if let f = logFile, f.offsetInFile > 1_000_000 { f.truncateFile(atOffset: 0) }
    }
}
