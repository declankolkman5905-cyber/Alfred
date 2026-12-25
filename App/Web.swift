import Foundation
import Darwin

struct JarvisError: LocalizedError {
    var message: String
    var next = false
    var gone = false
    /// Set only when the AI service itself failed, as words that follow its name: another service may then be asked.
    /// Never set for the network or the spending limit.
    var why: String?
    /// No AI can be asked at all: no internet, no key, or a spending limit. OfflineBrain then does what it can.
    var out = false
    /// When resting models are why: the sentence saying when one is likely to work again.
    var back: String?
    /// One of the service's models is resting after a limit, whatever the last one tried said.
    var limit = false
    /// The spending limit leaves no room for this call. A service that costs no more may still be asked.
    var overLimit = false
    /// The service refused the request for its size.
    var tooLong = false
    var errorDescription: String? { message }
}

func urlEncode(_ s: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}

enum Net {
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static func get(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval = 20) async throws -> (Int, String) {
        guard let url = URL(string: urlString) else { throw JarvisError(message: "Bad link: \(urlString)") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
    }

    static func postJSON(_ urlString: String, headers: [String: String], body: [String: Any], timeout: TimeInterval = 60) async throws -> (Int, Data) {
        guard let url = URL(string: urlString) else { throw JarvisError(message: "Bad link: \(urlString)") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch let e as URLError where e.code == .timedOut {
            throw JarvisError(message: "The service took too long to answer. Please try again.", next: true, why: tooSlow)
        } catch {
            throw JarvisError(message: "I can't reach the internet right now.", out: true)
        }
    }
    static let tooSlow = "took too long"

    /// Sends a prepared request and returns the status and raw bytes (cloud voice audio).
    static func send(_ req: URLRequest) async throws -> (Int, Data) {
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    static func json(_ s: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }
}

enum RX {
    static func all(_ pattern: String, _ s: String, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
        }
    }
    static func first(_ pattern: String, _ s: String) -> [String]? { all(pattern, s).first }
    static func replace(_ pattern: String, _ s: String, with t: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }
}

enum HTML {
    static func decode(_ s: String) -> String {
        var out = s
        let named: [(String, String)] = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "),
                                         ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"), ("&rsquo;", "’"), ("&lsquo;", "‘"),
                                         ("&rdquo;", "”"), ("&ldquo;", "“"), ("&amp;", "&")]
        for (k, v) in named { out = out.replacingOccurrences(of: k, with: v) }
        for m in RX.all("&#(x?[0-9a-fA-F]+);", out) {
            let body = m[1]
            let n = body.lowercased().hasPrefix("x") ? Int(body.dropFirst(), radix: 16) : Int(body)
            if let n = n, n > 0, let sc = Unicode.Scalar(n) { out = out.replacingOccurrences(of: m[0], with: String(Character(sc))) }
        }
        return out
    }
    static func strip(_ s: String) -> String {
        decode(RX.replace("<[^>]+>", s, with: " "))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func realLink(_ href: String) -> String {
        var h = decode(href)
        if let u = RX.first("[?&]uddg=([^&]+)", h)?[1], let d = u.removingPercentEncoding { h = d }
        if h.hasPrefix("//") { h = "https:" + h }
        return h
    }
}

enum Web {
    /// Free web search (DuckDuckGo), with Wikipedia as a fallback.
    static func search(_ q: String) async -> String {
        let query = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return "Empty query." }
        var results: [(title: String, url: String, snippet: String)] = []
        if let r = try? await Net.get("https://html.duckduckgo.com/html/?q=" + urlEncode(query), headers: ["Accept-Language": "en-US,en;q=0.9"], timeout: 15), r.0 == 200 {
            let links = RX.all("<a[^>]*class=\"[^\"]*result__a[^\"]*\"[^>]*href=\"([^\"]+)\"[^>]*>(.*?)</a>", r.1)
            let snips = RX.all("class=\"[^\"]*result__snippet[^\"]*\"[^>]*>(.*?)</(?:a|div|td)>", r.1)
            for (i, l) in links.enumerated() where results.count < 6 {
                let url = HTML.realLink(l[1])
                if !url.hasPrefix("http") || url.contains("duckduckgo.com/y.js") { continue }
                results.append((HTML.strip(l[2]), url, i < snips.count ? HTML.strip(snips[i][1]) : ""))
            }
        }
        if results.isEmpty, let r = try? await Net.get("https://lite.duckduckgo.com/lite/?q=" + urlEncode(query), timeout: 15), r.0 == 200 {
            let links = RX.all("<a[^>]+href=\"([^\"]+)\"[^>]*class=['\"]result-link['\"][^>]*>(.*?)</a>", r.1)
            let snips = RX.all("class=['\"]result-snippet['\"][^>]*>(.*?)</td>", r.1)
            for (i, l) in links.prefix(6).enumerated() {
                results.append((HTML.strip(l[2]), HTML.realLink(l[1]), i < snips.count ? HTML.strip(snips[i][1]) : ""))
            }
        }
        if !results.isEmpty {
            return results.enumerated().map { "\($0.offset + 1). \($0.element.title)\n\($0.element.snippet)\n\($0.element.url)" }.joined(separator: "\n\n")
        }
        let w = await wikipedia(query)
        return w.isEmpty ? "Search failed (the search site may be blocking requests). Try get_news, or read_webpage on a site you know." : "Web search unavailable; Wikipedia says: " + w
    }

    static func wikipedia(_ q: String) async -> String {
        let h = ["User-Agent": "JarvisApp/1.0 (personal assistant)"]
        guard let r = try? await Net.get("https://en.wikipedia.org/w/api.php?action=query&list=search&srlimit=1&format=json&srsearch=" + urlEncode(q), headers: h, timeout: 10),
              let j = Net.json(r.1), let query = j["query"] as? [String: Any],
              let hit = (query["search"] as? [[String: Any]])?.first, let title = hit["title"] as? String else { return "" }
        let slug = title.replacingOccurrences(of: " ", with: "_")
        var extract = HTML.strip(hit["snippet"] as? String ?? "")
        if let s = try? await Net.get("https://en.wikipedia.org/api/rest_v1/page/summary/" + urlEncode(slug), headers: h, timeout: 10),
           let sj = Net.json(s.1), let e = sj["extract"] as? String { extract = e }
        return "\(title): \(extract.prefix(1200)) (https://en.wikipedia.org/wiki/\(urlEncode(slug)))"
    }

    /// Pauses before a news retry. Swapped for a no-op in tests.
    static let newsDelays: [TimeInterval] = [0.4, 1.0]
    /// Swapped in tests so a rate-limited news reply can be tried again.
    static var newsFetch: (String) async throws -> (Int, String) = { try await Net.get($0, timeout: 15) }
    static var newsPause: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }

    /// Headlines from Google News (no key needed). A 429 or server error is tried again before giving up.
    static func news(_ topic: String) async -> String {
        let region = Locale.current.region?.identifier ?? "US"
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let qs = "hl=\(lang)-\(region)&gl=\(region)&ceid=\(region):\(lang)"
        let t = topic.trimmingCharacters(in: .whitespaces)
        let url = t.isEmpty ? "https://news.google.com/rss?\(qs)" : "https://news.google.com/rss/search?q=\(urlEncode(t))&\(qs)"
        var rss: (Int, String)?
        for attempt in 0...newsDelays.count {
            guard !Task.isCancelled else { return "The news service is unavailable right now." }
            let reply = try? await newsFetch(url)
            if let reply, reply.0 == 200 { rss = reply; break }
            let canRetry = reply == nil || reply!.0 == 429 || (500..<600).contains(reply!.0)
            if !canRetry || attempt == newsDelays.count { break }
            await newsPause(newsDelays[attempt])
        }
        guard let r = rss else { return "The news service is unavailable right now." }
        let items = RX.all("<item>(.*?)</item>", r.1).prefix(8).map { m -> String in
            func tag(_ name: String) -> String {
                HTML.decode((RX.first("<\(name)[^>]*>(.*?)</\(name)>", m[1])?[1] ?? "").replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: ""))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return "- \(tag("title"))"
        }
        return items.isEmpty ? "No headlines found." : (t.isEmpty ? "Top headlines:\n" : "Headlines about \(t):\n") + items.joined(separator: "\n")
    }

    // MARK: - Read a page, but never a local or private network address

    static func normalizedHost(_ raw: String) -> String {
        var host = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host
    }

    /// Why a link cannot be read, or nil when it is an http(s) link on a public host.
    static func pageURLProblem(_ link: String) -> String? {
        let u = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: u), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let rawHost = c.host, !rawHost.isEmpty, c.user == nil, c.password == nil else {
            return "Only web links can be read."
        }
        let host = normalizedHost(rawHost)
        guard !host.isEmpty, !host.contains("%"), !host.contains(".."), !host.contains(" ") else { return "Only web links can be read." }
        if isLocalHost(host) { return "Alfred will not read local or private network addresses." }
        return nil
    }

    static func isLocalHost(_ rawHost: String) -> Bool {
        let host = normalizedHost(rawHost)
        if host == "localhost" || [".localhost", ".local", ".internal", ".lan", ".home.arpa"].contains(where: { host.hasSuffix($0) }) {
            return true
        }
        if let v4 = ipv4Bytes(host) { return !isPublicIPv4(v4) }
        if host.contains(":") { return ipv6Bytes(host).map { !isPublicIPv6($0) } ?? true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        // Numeric shorthand (127.1, 2130706433), hex IPv4 (0x7f.0.0.1), and single-label names are local.
        if !labels.isEmpty && labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) { return true }
        if host.hasPrefix("0x") || labels.contains(where: { $0.hasPrefix("0x") }) { return true }
        return !host.contains(".")   // single-label names (router, nas) are on the local network
    }

    static func ipv4Bytes(_ host: String) -> [UInt8]? {
        var addr = in_addr()
        guard inet_pton(AF_INET, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: addr) { Array($0.prefix(4)) }
    }

    static func ipv6Bytes(_ host: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: addr) { Array($0.prefix(16)) }
    }

    static func isPublicIPv4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        let (a, c, d) = (b[0], b[1], b[2])
        if a == 0 || a == 10 || a == 127 || a >= 224 || a == 255 { return false }
        if a == 100 && (64...127).contains(c) { return false }
        if a == 169 && c == 254 { return false }
        if a == 172 && (16...31).contains(c) { return false }
        if a == 192 && c == 168 { return false }
        if a == 192 && c == 0 && d == 0 { return false }
        if a == 192 && c == 0 && d == 2 { return false }
        if a == 198 && (c == 18 || c == 19) { return false }
        if a == 198 && c == 51 && d == 100 { return false }
        if a == 203 && c == 0 && d == 113 { return false }
        return true
    }

    static func isPublicIPv6(_ b: [UInt8]) -> Bool {
        guard b.count == 16 else { return false }
        if b.allSatisfy({ $0 == 0 }) { return false } // ::
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return false } // ::1
        if b[0] == 0xff { return false } // multicast
        if (b[0] & 0xfe) == 0xfc { return false } // unique local fc00::/7
        if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return false } // link-local fe80::/10
        if b[0] == 0xfe && (b[1] & 0xc0) == 0xc0 { return false } // site-local fec0::/10
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return isPublicIPv4(Array(b[12..<16])) } // ::ffff:0:0/96
        if b[0..<12].allSatisfy({ $0 == 0 }) { return isPublicIPv4(Array(b[12..<16])) } // IPv4-compatible
        if b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b && b[4..<12].allSatisfy({ $0 == 0 }) { return isPublicIPv4(Array(b[12..<16])) } // NAT64
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8 { return false } // documentation 2001:db8::/32
        if b[0] == 0x20 && b[1] == 0x02 { return isPublicIPv4(Array(b[2..<6])) } // 6to4
        return true
    }

    /// Looks up a host and says whether every address is public. Unresolvable names are left to URLSession to fail.
    static func hostIsPublicSync(_ host: String) -> Bool {
        let h = normalizedHost(host)
        if isLocalHost(h) { return false }
        if ipv4Bytes(h) != nil || ipv6Bytes(h) != nil { return true }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(h, nil, &hints, &res) == 0, let first = res else { return true }
        defer { freeaddrinfo(first) }
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let p = cur {
            let ai = p.pointee
            if let sa = ai.ai_addr {
                if ai.ai_family == AF_INET {
                    let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    let bytes = withUnsafeBytes(of: sin.sin_addr) { Array($0.prefix(4)) }
                    if !isPublicIPv4(bytes) { return false }
                } else if ai.ai_family == AF_INET6 {
                    let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    let bytes = withUnsafeBytes(of: sin6.sin6_addr) { Array($0.prefix(16)) }
                    if !isPublicIPv6(bytes) { return false }
                }
            }
            cur = ai.ai_next
        }
        return true
    }

    static func hostIsPublic(_ host: String) async -> Bool {
        await Task.detached(priority: .userInitiated) { hostIsPublicSync(host) }.value
    }

    /// Follows a public redirect, but stops before a local or private one.
    private final class PublicPageDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let link = request.url?.absoluteString, Web.pageURLProblem(link) == nil,
                  let host = request.url?.host, Web.hostIsPublicSync(host) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    static func readPage(_ link: String) async -> String {
        let u = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = pageURLProblem(u) { return problem }
        guard let host = URLComponents(string: u)?.host, await hostIsPublic(host) else {
            return "Alfred will not read local or private network addresses."
        }
        guard let url = URL(string: u) else { return "Only web links can be read." }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(Net.ua, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,text/plain;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let delegate = PublicPageDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, resp) = try? await session.data(for: req) else { return "Couldn't load that page." }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if (300..<400).contains(status) { return "That link redirects to a local or private address, so I won't open it." }
        if status >= 400 { return "That page returned error \(status)." }
        let html = String(decoding: data, as: UTF8.self)
        let title = HTML.strip(RX.first("<title[^>]*>(.*?)</title>", html)?[1] ?? "")
        var body = RX.replace("<(script|style|noscript|svg|nav|footer|header|aside|form)\\b.*?</\\1>", html, with: " ")
        body = RX.replace("<br\\s*/?>|</(p|div|li|h\\d|tr|section|article)>", body, with: "\n")
        body = HTML.decode(RX.replace("<[^>]+>", body, with: " "))
            .replacingOccurrences(of: "[ \\t\\r]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\n\\s*\\n+", with: "\n", options: .regularExpression)
        return "Title: \(title)\nURL: \(u)\n\n\(ContextBudget.cut(body.trimmingCharacters(in: .whitespacesAndNewlines), characters: 7000))"
    }

    static let wmo: [Int: String] = [0: "clear", 1: "mostly clear", 2: "partly cloudy", 3: "overcast", 45: "fog", 48: "freezing fog",
        51: "light drizzle", 53: "drizzle", 55: "heavy drizzle", 61: "light rain", 63: "rain", 65: "heavy rain", 66: "freezing rain",
        67: "freezing rain", 71: "light snow", 73: "snow", 75: "heavy snow", 77: "snow grains", 80: "showers", 81: "showers",
        82: "heavy showers", 85: "snow showers", 86: "heavy snow showers", 95: "thunderstorms", 96: "thunderstorms with hail", 99: "severe thunderstorms"]

    /// Weather from Open-Meteo (no key). Pass a place name, or coordinates for "here".
    static func weather(place: String, here: (lat: Double, lon: Double, label: String)?, imperial: Bool) async -> String {
        var lat = 0.0, lon = 0.0, label = ""
        let p = place.trimmingCharacters(in: .whitespaces)
        if !p.isEmpty {
            guard let r = try? await Net.get("https://geocoding-api.open-meteo.com/v1/search?count=1&language=en&format=json&name=" + urlEncode(p)),
                  let j = Net.json(r.1), let g = (j["results"] as? [[String: Any]])?.first,
                  let la = g["latitude"] as? Double, let lo = g["longitude"] as? Double else { return "I couldn't find a place called \"\(p)\"." }
            lat = la; lon = lo
            label = [g["name"] as? String, g["admin1"] as? String, g["country_code"] as? String].compactMap { $0 }.joined(separator: ", ")
        } else if let h = here {
            lat = h.lat; lon = h.lon; label = h.label.isEmpty ? "your location" : h.label
        } else {
            return "Location is unavailable and no home city is set. Ask the user which city."
        }
        let units = imperial ? "&temperature_unit=fahrenheit&wind_speed_unit=mph" : ""
        let url = "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max&forecast_days=4&timezone=auto" + units
        guard let r = try? await Net.get(url), let j = Net.json(r.1), let c = j["current"] as? [String: Any] else { return "The weather service didn't respond." }
        let T = imperial ? "°F" : "°C"
        func num(_ v: Any?) -> Double { (v as? Double) ?? Double(v as? Int ?? 0) }
        var out = "Weather for \(label): \(Int(num(c["temperature_2m"]).rounded()))\(T) (feels \(Int(num(c["apparent_temperature"]).rounded()))\(T)), \(wmo[Int(num(c["weather_code"]))] ?? "unknown"), wind \(Int(num(c["wind_speed_10m"]).rounded())) \(imperial ? "mph" : "km/h"), humidity \(Int(num(c["relative_humidity_2m"])))%."
        if let d = j["daily"] as? [String: Any], let days = d["time"] as? [String] {
            let codes = d["weather_code"] as? [Any] ?? [], hi = d["temperature_2m_max"] as? [Any] ?? [], lo = d["temperature_2m_min"] as? [Any] ?? []
            let rain = d["precipitation_probability_max"] as? [Any] ?? []
            for (i, day) in days.enumerated() where i < codes.count && i < hi.count && i < lo.count {
                let name = i == 0 ? "Today" : i == 1 ? "Tomorrow" : day
                out += "\n\(name): \(wmo[Int(num(codes[i]))] ?? "?"), high \(Int(num(hi[i]).rounded()))\(T), low \(Int(num(lo[i]).rounded()))\(T)" + (i < rain.count ? ", rain chance \(Int(num(rain[i])))%" : "") + "."
            }
        }
        return out
    }
}
