import XCTest
@testable import Ventus
@testable import VentusAccuWeather

final class AccuWeatherForecastServiceTests: XCTestCase {
    private let bariloche = ForecastLocation(latitude: -41.1281, longitude: -71.348, name: "Bariloche", region: "Río Negro", country: "Argentina", timeZone: "America/Argentina/Salta")
    private let apiKey = "secret-key-123"

    private var suites = [String]()

    override func tearDown() {
        suites.forEach { UserDefaults().removePersistentDomain(forName: $0) }
        suites.removeAll()
        super.tearDown()
    }

    private func usage(limit: Int = AccuWeatherUsage.defaultMonthlyLimit, clock: Clock = Clock(Date(timeIntervalSince1970: 1_797_163_200))) -> AccuWeatherUsage {
        let name = "AccuWeatherTests.\(UUID().uuidString)"
        suites.append(name)
        return AccuWeatherUsage(defaults: UserDefaults(suiteName: name)!, monthlyLimit: limit, now: { clock.now })
    }

    private static func response(_ url: URL?, _ status: Int, expires: String? = nil, remaining: Int? = nil) -> HTTPURLResponse {
        var headers = [String: String]()
        headers["Expires"] = expires
        headers["RateLimit-Remaining"] = remaining.map(String.init)
        return HTTPURLResponse(url: url ?? URL(string: "https://dataservice.accuweather.com")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    private func service(
        key: String? = "secret-key-123",
        cache: AccuWeatherCache = AccuWeatherCache(),
        clock: Clock = Clock(Date(timeIntervalSince1970: 1_797_163_200)),
        usage: AccuWeatherUsage? = nil,
        recorder: RequestRecorder,
        hourlyStatus: @escaping @Sendable (Int) -> Int = { _ in 200 },
        geopositionStatus: Int = 200,
        expires: String? = nil,
        remaining: @escaping @Sendable () -> Int? = { nil }
    ) throws -> AccuWeatherForecastService {
        let geoposition = try RecordedResponseTests.fixtureData(RecordedResponseTests.geopositionFixture)
        let hourly = try RecordedResponseTests.fixtureData()
        let usage = usage ?? self.usage(clock: clock)
        return AccuWeatherForecastService(apiKey: { key }, language: { "en" }, cache: cache, usage: usage, now: { clock.now }, delays: [.zero, .zero]) { request in
            await recorder.append(request)
            let path = request.url?.path ?? ""
            if path.contains("geoposition") {
                return (geopositionStatus == 200 ? geoposition : Data(#"{"Code":"Unauthorized"}"#.utf8), Self.response(request.url, geopositionStatus, remaining: remaining()))
            }
            let hours = Int(path.components(separatedBy: "/").first { $0.hasSuffix("hour") }?.dropLast(4) ?? "") ?? 0
            let status = hourlyStatus(hours)
            return (status == 200 ? hourly : Data(), Self.response(request.url, status, expires: expires, remaining: remaining()))
        }
    }

    func testForecastUsesTheLocationAndSendsTheKeyOnlyInTheHeader() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder)
        let forecast = try await service.forecast(at: bariloche, modelIDs: ["accuweather"])
        let spot = try XCTUnwrap(forecast)
        XCTAssertEqual(spot.spotname, "Bariloche")
        XCTAssertEqual(spot.country, "Argentina")
        XCTAssertEqual(spot.forecast?.windSpeed(hh: "0"), 9.7)
        let models = try await service.modelForecasts(at: bariloche, modelIDs: [])
        XCTAssertEqual(models.count, 1)
        let requests = await recorder.requests
        XCTAssertEqual(requests.map { $0.url?.absoluteString }, [
            "https://dataservice.accuweather.com/locations/v1/cities/geoposition/search?q=-41.1281,-71.3480&language=en",
            "https://dataservice.accuweather.com/forecasts/v1/hourly/120hour/5857?metric=true&details=true&language=en",
        ])
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(apiKey)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Encoding"), "gzip,deflate")
            XCTAssertFalse(request.url?.absoluteString.contains(apiKey) ?? true)
            XCTAssertFalse(request.url?.absoluteString.lowercased().contains("apikey") ?? true)
        }
    }

    func testLocationTimeZoneAndNameFillGaps() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder)
        let bare = ForecastLocation(latitude: -41.1281, longitude: -71.348, name: "")
        let forecast = try await service.forecast(at: bare, modelIDs: [])
        let spot = try XCTUnwrap(forecast)
        XCTAssertEqual(spot.spotname, "San Carlos de Bariloche")
        XCTAssertEqual(spot.country, "Argentina")
        XCTAssertEqual(spot.tz, "America/Argentina/Salta")
        XCTAssertEqual(spot.gmtHourOffset, -3)
    }

    func testMissingKeyNeverCallsTheNetwork() async throws {
        for key in [nil, "", "  "] as [String?] {
            let recorder = RequestRecorder()
            let service = try service(key: key, recorder: recorder)
            await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.missingAPIKey)
            let count = await recorder.requests.count
            XCTAssertEqual(count, 0)
        }
    }

    func testRejectedKey() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder, geopositionStatus: 401)
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.unauthorized)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 1)
    }

    func testFallsBackToShorterForecastsWhenThePlanForbidsThem() async throws {
        let recorder = RequestRecorder()
        let cache = AccuWeatherCache()
        let clock = Clock(Date(timeIntervalSince1970: 1_797_163_200))
        let usage = usage(clock: clock)
        let service = try service(cache: cache, clock: clock, usage: usage, recorder: recorder, hourlyStatus: { $0 > 24 ? 403 : 200 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        var paths = await recorder.requests.compactMap { $0.url?.path }
        XCTAssertEqual(paths, [
            "/locations/v1/cities/geoposition/search",
            "/forecasts/v1/hourly/120hour/5857",
            "/forecasts/v1/hourly/72hour/5857",
            "/forecasts/v1/hourly/24hour/5857",
        ])
        let remembered = usage.planHours(fingerprint: AccuWeatherUsage.fingerprint(apiKey))
        XCTAssertEqual(remembered, 24)
        clock.now = clock.now.addingTimeInterval(3600)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        paths = await recorder.requests.compactMap { $0.url?.path }
        XCTAssertEqual(paths.count, 5)
        XCTAssertEqual(paths.last, "/forecasts/v1/hourly/24hour/5857")
    }

    func testForbiddenEverywhere() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder, hourlyStatus: { _ in 403 })
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.forbidden)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 5)
    }

    func testUnauthorizedHourlyDoesNotFallBack() async throws {
        let recorder = RequestRecorder()
        let service = try service(recorder: recorder, hourlyStatus: { _ in 401 })
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.unauthorized)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 2)
    }

    func testRetriesServerErrorsButNotBadRequests() async throws {
        let recorder = RequestRecorder()
        let attempts = Counter()
        let service = try service(recorder: recorder, hourlyStatus: { _ in attempts.next() < 3 ? 503 : 200 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        let count = await recorder.requests.count
        XCTAssertEqual(count, 4)
        let bad = try self.service(recorder: RequestRecorder(), hourlyStatus: { _ in 400 })
        await XCTAssertThrowsAsync(try await bad.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.http(400))
    }

    func testCachesLocationsAndForecastsUntilTheyExpire() async throws {
        let recorder = RequestRecorder()
        let cache = AccuWeatherCache()
        let clock = Clock(Date(timeIntervalSince1970: 1_797_163_200))
        let service = try service(cache: cache, clock: clock, recorder: recorder, expires: "Sun, 13 Dec 2026 13:00:00 GMT")
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        var count = await recorder.requests.count
        XCTAssertEqual(count, 2)
        clock.now = Date(timeIntervalSince1970: 1_797_166_800 + 60)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        let paths = await recorder.requests.compactMap { $0.url?.path }
        XCTAssertEqual(paths.count, 3)
        XCTAssertEqual(paths.last, "/forecasts/v1/hourly/120hour/5857")
        let nearby = ForecastLocation(latitude: -41.128_14, longitude: -71.347_96, name: "Bariloche")
        _ = try await service.forecast(at: nearby, modelIDs: [])
        count = await recorder.requests.count
        XCTAssertEqual(count, 3)
    }

    func testCountsEverySentRequestButNotCacheHits() async throws {
        let recorder = RequestRecorder()
        let usage = usage()
        let service = try service(usage: usage, recorder: recorder, hourlyStatus: { $0 > 12 ? 403 : 200 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 5)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 5)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 5)
        XCTAssertEqual(usage.monthlyLimit, 14_000)
        XCTAssertNil(usage.remainingFromServer)
        XCTAssertEqual(service.callsThisMonth, 5)
        XCTAssertEqual(service.monthlyLimit, 14_000)
        XCTAssertNil(service.remainingFromServer)
    }

    func testRetriesAndRejectionsAreCounted() async throws {
        let attempts = Counter()
        let usage = usage()
        let service = try service(usage: usage, recorder: RequestRecorder(), hourlyStatus: { _ in attempts.next() < 3 ? 503 : 200 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 4)
        let rejected = usage
        let unauthorized = try self.service(usage: rejected, recorder: RequestRecorder(), geopositionStatus: 401)
        await XCTAssertThrowsAsync(try await unauthorized.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.unauthorized)
        XCTAssertEqual(rejected.callsThisMonth, 5)
    }

    func testTheMonthlyLimitStopsTheNetwork() async throws {
        let recorder = RequestRecorder()
        let usage = usage(limit: 2)
        let cache = AccuWeatherCache()
        let service = try service(cache: cache, usage: usage, recorder: recorder)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 2)
        let elsewhere = ForecastLocation(latitude: -34.6, longitude: -58.4, name: "Buenos Aires")
        await XCTAssertThrowsAsync(try await service.forecast(at: elsewhere, modelIDs: []), AccuWeatherError.monthlyLimitReached)
        let count = await recorder.requests.count
        XCTAssertEqual(count, 2)
        XCTAssertEqual(usage.callsThisMonth, 2)
        let cached = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertNotNil(cached)
    }

    func testTheCountResetsWhenTheMonthChanges() async throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_798_761_540))
        let usage = usage(limit: 2, clock: clock)
        let recorder = RequestRecorder()
        let service = try service(cache: AccuWeatherCache(), clock: clock, usage: usage, recorder: recorder)
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 2)
        clock.now = Date(timeIntervalSince1970: 1_798_761_600)
        XCTAssertEqual(usage.callsThisMonth, 0)
        let elsewhere = ForecastLocation(latitude: -34.6, longitude: -58.4, name: "Buenos Aires")
        _ = try await service.forecast(at: elsewhere, modelIDs: [])
        XCTAssertEqual(usage.callsThisMonth, 1)
        XCTAssertEqual(AccuWeatherUsage.month(Date(timeIntervalSince1970: 1_798_761_540)), "2026-12")
        XCTAssertEqual(AccuWeatherUsage.month(Date(timeIntervalSince1970: 1_798_761_600)), "2027-01")
    }

    func testServerRemainingZeroStopsTheNetwork() async throws {
        let recorder = RequestRecorder()
        let clock = Clock(Date(timeIntervalSince1970: 1_797_163_200))
        let usage = usage(clock: clock)
        let service = try service(cache: AccuWeatherCache(), clock: clock, usage: usage, recorder: recorder, hourlyStatus: { _ in 403 }, remaining: { 0 })
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.monthlyLimitReached)
        var count = await recorder.requests.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(usage.remainingFromServer, 0)
        let otherKey = try self.service(key: "another-key", cache: AccuWeatherCache(), clock: clock, usage: usage, recorder: recorder, remaining: { 41 })
        _ = try await otherKey.forecast(at: bariloche, modelIDs: [])
        XCTAssertEqual(usage.remainingFromServer, 41)
        clock.now = clock.now.addingTimeInterval(24 * 3600)
        let nextDay = try self.service(cache: AccuWeatherCache(), clock: clock, usage: usage, recorder: recorder, remaining: { 5 })
        _ = try await nextDay.forecast(at: bariloche, modelIDs: [])
        count = await recorder.requests.count
        XCTAssertEqual(count, 5)
    }

    func testRememberedPlanLengthSurvivesARelaunch() async throws {
        let usage = usage()
        let first = try service(usage: usage, recorder: RequestRecorder(), hourlyStatus: { $0 > 12 ? 403 : 200 })
        _ = try await first.forecast(at: bariloche, modelIDs: [])
        let recorder = RequestRecorder()
        let relaunched = try service(usage: usage, recorder: recorder, hourlyStatus: { $0 > 12 ? 403 : 200 })
        _ = try await relaunched.forecast(at: bariloche, modelIDs: [])
        let paths = await recorder.requests.compactMap { $0.url?.path }
        XCTAssertEqual(paths, ["/locations/v1/cities/geoposition/search", "/forecasts/v1/hourly/12hour/5857"])
    }

    func testRememberedShortestLengthForbiddenDoesNotTryLongerOnes() async throws {
        let usage = usage()
        usage.storePlanHours(12, fingerprint: AccuWeatherUsage.fingerprint(apiKey))
        let recorder = RequestRecorder()
        let service = try service(usage: usage, recorder: recorder, hourlyStatus: { _ in 403 })
        await XCTAssertThrowsAsync(try await service.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.forbidden)
        let paths = await recorder.requests.compactMap { $0.url?.path }
        XCTAssertEqual(paths, ["/locations/v1/cities/geoposition/search", "/forecasts/v1/hourly/12hour/5857"])
    }

    func testRememberedLengthStepsDownWhenForbidden() async throws {
        let usage = usage()
        usage.storePlanHours(72, fingerprint: AccuWeatherUsage.fingerprint(apiKey))
        let recorder = RequestRecorder()
        let service = try service(usage: usage, recorder: recorder, hourlyStatus: { $0 > 24 ? 403 : 200 })
        _ = try await service.forecast(at: bariloche, modelIDs: [])
        let paths = await recorder.requests.compactMap { $0.url?.path }
        XCTAssertEqual(paths.dropFirst(), ["/forecasts/v1/hourly/72hour/5857", "/forecasts/v1/hourly/24hour/5857"])
        XCTAssertEqual(usage.planHours(fingerprint: AccuWeatherUsage.fingerprint(apiKey)), 24)
    }

    func testFingerprintNeverContainsTheKey() {
        for key in [apiKey, "abc", "0123456789abcdef", "0123456789abcdef0123456789abcdef"] {
            let fingerprint = AccuWeatherUsage.fingerprint(key)
            XCTAssertEqual(fingerprint.count, 16)
            XCTAssertNotEqual(fingerprint, key)
            XCTAssertFalse(fingerprint.contains(key), key)
            XCTAssertTrue(fingerprint.allSatisfy(\.isHexDigit))
        }
        XCTAssertEqual(AccuWeatherUsage.fingerprint("abc"), "ba7816bf8f01cfea")
        let usage = usage()
        usage.storePlanHours(12, fingerprint: AccuWeatherUsage.fingerprint(apiKey))
        let name = suites.last!
        let stored = UserDefaults(suiteName: name)!.dictionaryRepresentation()
        for (key, value) in stored where key.hasPrefix("accuweather.") {
            XCTAssertFalse(key.contains(apiKey))
            XCTAssertFalse("\(value)".contains(apiKey))
        }
    }

    func testForecastLifetimeIsClamped() {
        let now = Date(timeIntervalSince1970: 1_797_163_200)
        XCTAssertEqual(AccuWeatherCache.forecastExpiry(nil, now: now), now.addingTimeInterval(60 * 60))
        XCTAssertEqual(AccuWeatherCache.forecastExpiry(now.addingTimeInterval(60), now: now), now.addingTimeInterval(60 * 60))
        XCTAssertEqual(AccuWeatherCache.forecastExpiry(now.addingTimeInterval(3600), now: now), now.addingTimeInterval(3600))
        XCTAssertEqual(AccuWeatherCache.forecastExpiry(now.addingTimeInterval(60 * 24 * 3600), now: now), now.addingTimeInterval(14 * 24 * 3600))
    }

    func testExpiredForecastsAreDropped() async {
        let cache = AccuWeatherCache()
        let url = URL(string: "https://dataservice.accuweather.com/forecasts/v1/hourly/12hour/1")!
        let now = Date(timeIntervalSince1970: 1_797_163_200)
        await cache.storeForecast(Data("a".utf8), for: url, expires: nil, now: now)
        let fresh = await cache.forecast(for: url, now: now.addingTimeInterval(60))
        XCTAssertEqual(fresh, Data("a".utf8))
        let stale = await cache.forecast(for: url, now: now.addingTimeInterval(14 * 24 * 3600 + 1))
        XCTAssertNil(stale)
    }

    func testParsesHTTPDates() {
        XCTAssertEqual(AccuWeatherCache.httpDate("Sun, 13 Dec 2026 12:30:00 GMT"), Date(timeIntervalSince1970: 1_797_165_000))
        XCTAssertNil(AccuWeatherCache.httpDate("soon"))
        XCTAssertNil(AccuWeatherCache.httpDate(nil))
    }

    func testBrokenResponses() async throws {
        let notJSON = AccuWeatherForecastService(apiKey: { "k" }, language: { "en" }, cache: AccuWeatherCache(), usage: usage(), delays: []) { request in
            (Data("not json".utf8), Self.response(request.url, 200))
        }
        await XCTAssertThrowsAsync(try await notJSON.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.invalidResponse)
        let nowhere = AccuWeatherForecastService(apiKey: { "k" }, language: { "en" }, cache: AccuWeatherCache(), usage: usage(), delays: []) { request in
            (Data("[]".utf8), Self.response(request.url, 200))
        }
        await XCTAssertThrowsAsync(try await nowhere.forecast(at: self.bariloche, modelIDs: []), AccuWeatherError.locationNotFound)
    }

    func testFailureDescriptionsLeaveOutTheLocation() {
        XCTAssertEqual(AccuWeatherForecastService.describe(AccuWeatherError.http(503)), "http(503)")
        let timeout = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://dataservice.accuweather.com/locations/v1/cities/geoposition/search?q=59.9118,10.7664"])
        let described = AccuWeatherForecastService.describe(timeout)
        XCTAssertTrue(described.contains("\(NSURLErrorTimedOut)"), described)
        XCTAssertFalse(described.contains("59.9118"), described)
    }

    func testSearchIsLeftToOtherProviders() async {
        await XCTAssertThrowsAsync(try await AccuWeatherForecastService(apiKey: { "k" }, usage: usage()).searchPlaces("Bariloche"), AccuWeatherError.searchUnavailable)
    }

    func testDescribesItsModel() {
        let provider = AccuWeatherForecastService(apiKey: { nil }, usage: usage())
        XCTAssertEqual(provider.providerName, "AccuWeather")
        XCTAssertEqual(provider.providerShortName, "AW")
        XCTAssertEqual(provider.availableModels.map(\.id), ["accuweather"])
        XCTAssertEqual(provider.availableModels.first?.provider, "AccuWeather")
        XCTAssertEqual(provider.defaultModelIDs, ["accuweather"])
        XCTAssertEqual(provider.modelGroups.map(\.name), ["AccuWeather"])
        XCTAssertNil(provider.model(id: "9101"))
        XCTAssertEqual(AccuWeatherForecastService.providerID, "accuweather")
        XCTAssertEqual(AccuWeatherForecastService.attribution, "Data from AccuWeather")
        XCTAssertEqual(AccuWeatherForecastService.attributionURL.absoluteString, "https://www.accuweather.com")
        XCTAssertEqual(AccuWeatherForecastService.apiKeyURL.absoluteString, "https://developer.accuweather.com")
    }

    func testItIsUsedOnlyWhenTurnedOnWithAKey() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "accuweather-registry-\(UUID().uuidString)"))
        let previousStore = ForecastProviderKeys.store
        ForecastProviderKeys.store = InMemoryForecastProviderKeyStore()
        ForecastProviderRegistry.removeAllProviders()
        ForecastProviderRegistry.register(AccuWeatherForecastService.option)
        defer {
            ForecastProviderRegistry.removeAllProviders()
            ForecastProviderKeys.store = previousStore
        }
        let option = try XCTUnwrap(ForecastProviderRegistry.options.first)
        XCTAssertEqual(option.id, "accuweather")
        XCTAssertTrue(option.requiresAPIKey)
        XCTAssertFalse(option.isMixable)
        XCTAssertEqual(option.apiKeyURL, AccuWeatherForecastService.apiKeyURL)
        XCTAssertEqual(option.logo?.link, AccuWeatherForecastService.attributionURL)
        XCTAssertFalse(ForecastProviderRegistry.current(in: defaults) is AccuWeatherForecastService)
        ForecastProviderRegistry.setEnabled("accuweather", true, in: defaults)
        XCTAssertFalse(ForecastProviderRegistry.current(in: defaults) is AccuWeatherForecastService)
        ForecastProviderKeys.setAPIKey("test-key", for: "accuweather")
        XCTAssertTrue(ForecastProviderRegistry.current(in: defaults) is AccuWeatherForecastService)
    }

    func testEveryModelHasASummaryInEveryLanguage() {
        for language in ["en", "es", "de", "fr", "pt"] {
            for model in AccuWeatherModel.catalog {
                XCTAssertNotNil(AccuWeatherModel.summaries[language]?[model.id], "\(language) \(model.id)")
            }
        }
        XCTAssertEqual(AccuWeatherModel.summary(id: "accuweather", language: "ja"), AccuWeatherModel.summary(id: "accuweather", language: "en"))
    }
}

final class Clock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

actor RequestRecorder {
    private(set) var requests = [URLRequest]()
    func append(_ request: URLRequest) {
        requests.append(request)
    }
}

func XCTAssertThrowsAsync<E: Error & Equatable>(_ expression: @autoclosure () async throws -> some Any, _ expected: E, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("Expected \(expected)", file: file, line: line)
    } catch let error as E {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("Unexpected \(error)", file: file, line: line)
    }
}
