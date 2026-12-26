import Foundation
import MaxMindDB

actor GeoDatabase {
    static let shared = GeoDatabase()

    private var reader: MaxMindDBReader?
    private var cache: [String: GeoInfo] = [:]
    private let cacheCapacity = 2000
    private var cacheRing: [String] = []  // fixed-capacity ring buffer for FIFO eviction
    private var cacheRingHead = 0
    private var hasAttemptedLoad = false


    // Privacy and API settings
    var allowOnlineFallback: Bool = true
    private var lastAPITime: Date = .distantPast
    private let minAPIInterval: TimeInterval = 1.5 // ~40 req/min safe margin
    private var pendingLookups: [String: Task<GeoInfo?, Never>] = [:]
    private var failedIPs: Set<String> = []
    private let failedIPCapacity = 500

    private init() {}

    func setAllowOnlineFallback(_ allowed: Bool) {
        allowOnlineFallback = allowed
    }

    func loadDatabase() {
        if hasAttemptedLoad && reader != nil { return }
        hasAttemptedLoad = true
        let paths = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/NetScope/GeoLite2-City.mmdb"),
            Bundle.main.url(forResource: "GeoLite2-City", withExtension: "mmdb"),
        ].compactMap { $0 }

        for path in paths {
            if FileManager.default.fileExists(atPath: path.path) {
                do {
                    reader = try MaxMindDBReader(database: path)
                    failedIPs.removeAll()
                    print("[GeoDatabase] Loaded: \(path.path)")
                    return
                } catch {
                    print("[GeoDatabase] Failed to load \(path.path): \(error)")
                }
            }
        }
        print("[GeoDatabase] No local database found.")
    }

    func hasLocalDatabase() -> Bool {
        reader != nil
    }

    func lookup(ip: String) async -> GeoInfo? {
        // Skip private/local IPs — they have no public geo location
        if isPrivateIP(ip) {
            return nil
        }

        if let cached = cache[ip] {
            return cached
        }

        if failedIPs.contains(ip) {
            return nil
        }

        // Deduplicate concurrent lookups for same IP
        if let pending = pendingLookups[ip] {
            return await pending.value
        }

        let task = Task<GeoInfo?, Never> {
            defer { pendingLookups.removeValue(forKey: ip) }
            let result = await performLookup(ip: ip)
            if let result = result {
                print("[GeoDatabase] Successfully resolved \(ip) to \(result.country)")
                insertCache(ip: ip, geo: result)
            } else {
                print("[GeoDatabase] Failed to resolve \(ip)")
                markFailed(ip: ip)
            }
            return result
        }

        pendingLookups[ip] = task
        return await task.value
    }

    private func performLookup(ip: String) async -> GeoInfo? {
        // Ensure database is loaded
        if reader == nil {
            loadDatabase()
        }

        // 1. Try MaxMindDB local
        var localGeo: GeoInfo? = nil
        if let reader = reader {
            do {
                let city = try reader.city(ip)
                localGeo = GeoInfo(
                    latitude: city.location?.latitude ?? 0,
                    longitude: city.location?.longitude ?? 0,
                    city: city.city?.names[.english],
                    country: city.country?.names[.english] ?? "Unknown",
                    countryCode: city.country?.isoCode ?? "",
                    asn: nil
                )
            } catch {
                // Local lookup failed
            }
        }

        // 2. Supplement or fall back to ip-api.com when local result lacks a city
        if allowOnlineFallback {
            if localGeo == nil || localGeo?.city == nil || localGeo?.latitude == 0 {
                if let online = await lookupOnline(ip: ip) {
                    return online
                }
            }
        }

        return localGeo
    }

    private func lookupOnline(ip: String) async -> GeoInfo? {
        let now = Date()
        let waitTime = minAPIInterval - now.timeIntervalSince(lastAPITime)
        if waitTime > 0 {
            try? await Task.sleep(nanoseconds: UInt64(waitTime * 1_000_000_000))
        }
        lastAPITime = Date()

        var components = URLComponents()
        // ip-api.com free tier serves HTTP only; HTTPS returns SSL unavailable
        components.scheme = "http"
        components.host = "ip-api.com"
        components.path = "/json/\(ip)"
        components.queryItems = [
            URLQueryItem(name: "fields", value: "status,message,country,countryCode,city,lat,lon,as,query")
        ]
        guard let url = components.url else { return nil }
        do {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 8
            let session = URLSession(configuration: config)
            let (data, _) = try await session.data(from: url)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["status"] as? String == "success",
               let lat = json["lat"] as? Double,
               let lon = json["lon"] as? Double {
                return GeoInfo(
                    latitude: lat,
                    longitude: lon,
                    city: json["city"] as? String,
                    country: json["country"] as? String ?? "Unknown",
                    countryCode: json["countryCode"] as? String ?? "",
                    asn: json["as"] as? String
                )
            }
        } catch {
            print("[GeoDatabase] Online lookup failed for \(ip): \(error)")
        }
        return nil
    }

    private func markFailed(ip: String) {
        if failedIPs.count >= failedIPCapacity {
            failedIPs.removeAll(keepingCapacity: true)
        }
        failedIPs.insert(ip)
    }

    /// Own location. mode "direct" queries real broadband IP bypassing the system
    /// proxy; mode "systemProxy" follows the proxy exit / TUN route via system proxy.
    func lookupOwnLocation(mode: String = "direct") async -> GeoInfo? {
        if mode == "systemProxy" {
            if let geo = await lookupOnline(ip: "") { return geo }
        }

        let ip = await Self.fetchDirectPublicIP()
        if let ip = ip {
            var best: GeoInfo? = await lookup(ip: ip)
            if allowOnlineFallback, best?.city == nil {
                if let online = await lookupOnline(ip: ip), online.city != nil {
                    best = online
                }
            }
            if best != nil { return best }
        }
        guard allowOnlineFallback else { return nil }
        return await lookupOnline(ip: "")
    }

    private static func fetchDirectPublicIP() async -> String? {
        let config = URLSessionConfiguration.ephemeral
        // Explicitly disable proxies so Clash exit location is not returned
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 4
        let session = URLSession(configuration: config)

        let endpoints = ["https://ip.3322.net", "https://myip.ipip.net"]
        for urlString in endpoints {
            guard let url = URL(string: urlString) else { continue }
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { continue }

            let pattern = #"\b(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})\b"#
            if let match = text.range(of: pattern, options: .regularExpression) {
                let candidate = String(text[match])
                if !isPrivateIP(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    private func insertCache(ip: String, geo: GeoInfo) {
        if cacheRing.count < cacheCapacity {
            cacheRing.append(ip)
        } else {
            // Overwrite the oldest slot in the ring
            let evicted = cacheRing[cacheRingHead]
            cache.removeValue(forKey: evicted)
            cacheRing[cacheRingHead] = ip
            cacheRingHead = (cacheRingHead + 1) % cacheCapacity
        }
        cache[ip] = geo
    }
}
