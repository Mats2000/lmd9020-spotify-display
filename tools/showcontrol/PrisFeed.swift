// Pris Display read straight from Google, faster than macOS Calendar's sync: the calendar's secret
// iCal address (read-only, that one calendar and nothing else, no API key), kept in the login
// keychain. Read every 7 s while a cue could show, every minute otherwise, backing off on errors.
// EventKit (Pris.swift) stays as the fallback; both feed the same cues, deduped by event UID.

import Foundation
import Security

final class PrisFeed {
    private static let service = "Show Control: Pris Display iCal"

    var onCues: (([PrisCue]) -> Void)?
    var onState: ((String) -> Void)?
    var active: () -> Bool = { false }  // cues on and a screen there: read often
    private(set) var configured = false
    private var url: URL?
    private var backoff = 0.0, busy = false, timer: Timer?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.urlCache = nil
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    // The keychain is read off the main thread: after an update macOS may ask to allow it, and the
    // window mustn't wait on that answer.
    init() {
        DispatchQueue.global(qos: .utility).async {
            let saved = Self.load().flatMap(URL.init(string:))
            DispatchQueue.main.async {
                guard self.url == nil, let saved else { return }
                (self.url, self.configured) = (saved, true)
                self.onState?("Fast reader: starting…")
                self.schedule(3)  // after EventKit's first read, so cues it has already shown are known
            }
        }
    }

    // Keeps the address if it's a Google Calendar secret iCal address; the calendar's own name is
    // checked on each read (anything but Pris Display is refused).
    func set(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), u.scheme == "https", u.host == "calendar.google.com", u.path.hasPrefix("/calendar/ical/"),
              u.path.contains("/private-"), u.path.hasSuffix(".ics"), Self.save(t) else { return false }
        (url, configured, backoff) = (u, true, 0)
        schedule(0.2)
        return true
    }

    func forget() {
        Self.delete()
        (url, configured) = (nil, false)
        timer?.invalidate()
        onCues?([])
        onState?("Fast reader off: Pris Display comes through macOS Calendar only.")
    }

    private func schedule(_ seconds: Double) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.read() }
    }

    private func read() {
        guard let url else { return }
        guard !busy else { return schedule(2) }
        busy = true
        let asked = Date()
        session.dataTask(with: url) { [weak self] data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let parsed = data.flatMap { String(data: $0, encoding: .utf8) }.flatMap(Self.parse)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard error == nil, code == 200, let parsed else {
                    self.backoff = min(300, max(15, self.backoff * 2))
                    self.onState?("Fast reader: no answer (\(error != nil ? "no connection" : "HTTP \(code)")); again in \(Int(self.backoff)) s.")
                    return self.schedule(self.backoff)
                }
                guard parsed.name == Pris.calendarName else {
                    self.onCues?([])
                    self.onState?("Fast reader: that address isn't Pris Display's, so it isn't read. Paste Pris Display's own.")
                    return self.schedule(300)
                }
                self.backoff = 0
                self.onCues?(parsed.cues)
                self.onState?("Fast reader on: Pris Display straight from Google (\(Int(Date().timeIntervalSince(asked) * 1000)) ms a read).")
                self.schedule(self.active() ? 7 : 60)
            }
        }.resume()
    }

    // MARK: The iCal

    // The calendar's name and its [PRIS] events from six hours ago to a day ahead: timed, not
    // recurring, not cancelled. Nil if it isn't a calendar at all.
    static func parse(_ ics: String) -> (name: String, cues: [PrisCue])? {
        var lines: [String] = []
        for raw in ics.components(separatedBy: "\n") {
            let l = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if (l.hasPrefix(" ") || l.hasPrefix("\t")) && !lines.isEmpty { lines[lines.count - 1] += l.dropFirst() } else { lines.append(l) }
        }
        guard lines.first?.hasPrefix("BEGIN:VCALENDAR") == true else { return nil }
        var name = "", cues: [PrisCue] = [], event: [String: (head: String, value: String)]?
        var repeats = false
        let now = Date()
        for l in lines {
            if l == "BEGIN:VEVENT" { (event, repeats) = ([:], false); continue }
            if l == "END:VEVENT" {
                if let e = event, !repeats, let c = cue(e), c.until > now.addingTimeInterval(-6 * 3600), c.from < now.addingTimeInterval(86_400) { cues.append(c) }
                event = nil
                continue
            }
            guard let colon = l.firstIndex(of: ":") else { continue }
            let head = String(l[..<colon]), value = String(l[l.index(after: colon)...])
            let key = head.split(separator: ";").first.map(String.init) ?? head
            if event == nil {
                if key == "X-WR-CALNAME" { name = unescape(value) }
                continue
            }
            if key == "RRULE" || key == "RDATE" || key == "RECURRENCE-ID" { repeats = true }
            event?[key] = (head, value)
        }
        return (name, cues)
    }

    private static func cue(_ e: [String: (head: String, value: String)]) -> PrisCue? {
        guard let uid = e["UID"]?.value, let title = e["SUMMARY"].map({ unescape($0.value) }), title.hasPrefix("[PRIS]"),
              e["STATUS"]?.value != "CANCELLED", let from = e["DTSTART"].flatMap(date), let until = e["DTEND"].flatMap(date), until > from else { return nil }
        let headline = title.dropFirst(6).trimmingCharacters(in: .whitespaces)
        guard !headline.isEmpty else { return nil }
        var c = PrisCue(id: "cal:\(uid):\(Int(from.timeIntervalSince1970))", source: .calendar, headline: headline)
        (c.from, c.until) = (from, until)
        c.made = (e["LAST-MODIFIED"] ?? e["CREATED"]).flatMap(date)
        Pris.fields(unescape(e["DESCRIPTION"]?.value ?? ""), into: &c)
        return c
    }

    // A date-time (UTC, a named zone, or the Mac's own); nil for a whole day.
    private static func date(_ p: (head: String, value: String)) -> Date? {
        guard !p.head.contains("VALUE=DATE;") && !p.head.hasSuffix("VALUE=DATE"), p.value.count >= 15 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        if p.value.hasSuffix("Z") { f.timeZone = TimeZone(identifier: "UTC") }
        else if let tz = p.head.components(separatedBy: "TZID=").dropFirst().first?.split(separator: ";").first { f.timeZone = TimeZone(identifier: String(tz)) }
        return f.date(from: String(p.value.prefix(15)))
    }

    private static func unescape(_ s: String) -> String {
        var out = "", escaped = false
        for ch in s {
            if escaped {
                out.append(ch == "n" || ch == "N" ? "\n" : ch)
                escaped = false
            } else if ch == "\\" { escaped = true } else { out.append(ch) }
        }
        return out
    }

    // MARK: The keychain

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: Pris.calendarName]
    }

    private static func load() -> String? {
        var q = query()
        (q[kSecReturnData as String], q[kSecMatchLimit as String]) = (true, kSecMatchLimitOne)
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func save(_ s: String) -> Bool {
        delete()
        var q = query()
        q[kSecValueData as String] = Data(s.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    private static func delete() { SecItemDelete(query() as CFDictionary) }
}
