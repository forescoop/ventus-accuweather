package org.forescoop.ventus.accuweather

import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.forescoop.ventus.data.provider.ForecastLocation
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class AccuWeatherClientTest {
    private val apiKey = "secret-key-123"
    private val bariloche = ForecastLocation(-41.1281, -71.348, "Bariloche", "Río Negro", "Argentina", "America/Argentina/Salta")
    private val geoposition = RecordedResponseTest.fixtureText("accuweather-geoposition-bariloche.json")
    private val hourly = RecordedResponseTest.fixtureText()

    private inner class FakeClient(
        cache: AccuWeatherCache = AccuWeatherCache(),
        clock: () -> Long = { 1_797_163_200_000L },
        private val geopositionStatus: Int = 200,
        private val expires: String? = null,
        private val hourlyStatus: (Int) -> Int = { 200 },
        usage: AccuWeatherUsage = AccuWeatherUsage(InMemoryAccuWeatherUsageStore(), clock = clock),
        private val remaining: () -> Int? = { null }
    ) : AccuWeatherClient(cache = cache, usage = usage, clock = clock, retryDelaysMillis = listOf(0, 0)) {
        val sent = mutableListOf<HttpUrl>()
        val keys = mutableListOf<String>()

        override suspend fun send(url: HttpUrl, apiKey: String): AccuWeatherResponse {
            sent.add(url)
            keys.add(apiKey)
            val path = url.encodedPath
            if ("geoposition" in path) {
                return AccuWeatherResponse(geopositionStatus, if (geopositionStatus == 200) geoposition else """{"Code":"Unauthorized"}""", remaining = remaining())
            }
            val hours = url.pathSegments.first { it.endsWith("hour") }.removeSuffix("hour").toInt()
            val status = hourlyStatus(hours)
            return AccuWeatherResponse(status, if (status == 200) hourly else "", expires, remaining())
        }
    }

    private fun provider(client: AccuWeatherClient, key: String? = apiKey) =
        AccuWeatherForecastProvider({ key }, AccuWeatherRepository(client))

    private fun paths(client: FakeClient) = client.sent.map { it.encodedPath }

    private inline fun <reified T : Throwable> assertThrows(block: () -> Unit): T {
        try {
            block()
        } catch (e: Throwable) {
            if (e is T) return e
            fail("Unexpected $e")
        }
        fail("Expected ${T::class.simpleName}")
        throw AssertionError()
    }

    @Test
    fun forecastUsesTheLocationAndPassesTheKeyOnlyToTheHeader() = runBlocking {
        val client = FakeClient()
        val spot = provider(client).forecast(bariloche, listOf("accuweather"))
        assertEquals("Bariloche", spot.spotName)
        assertEquals("Argentina", spot.country)
        assertEquals(9.7, spot.forecasts.first().info!!.windSpeed("0")!!, 0.0)
        assertEquals(
            listOf(
                "https://dataservice.accuweather.com/locations/v1/cities/geoposition/search?q=-41.1281%2C-71.3480&language=en",
                "https://dataservice.accuweather.com/forecasts/v1/hourly/120hour/5857?metric=true&details=true&language=en",
            ),
            client.sent.map { it.toString().replace(Regex("language=[a-z]+"), "language=en") }
        )
        assertEquals(listOf(apiKey, apiKey), client.keys)
        client.sent.forEach {
            assertFalse(apiKey in it.toString())
            assertFalse("apikey" in it.toString().lowercase())
        }
    }

    @Test
    fun sendsTheBearerHeader() = runBlocking {
        val requests = mutableListOf<Request>()
        val http = OkHttpClient.Builder().addInterceptor { chain ->
            requests.add(chain.request())
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .header("Expires", "Sun, 13 Dec 2026 13:00:00 GMT")
                .body("[]".toResponseBody("application/json".toMediaType())).build()
        }.build()
        val client = AccuWeatherClient(http, AccuWeatherCache(), retryDelaysMillis = emptyList())
        val response = client.fetch(AccuWeatherTranslator.hourlyUrl("5857", 12, "en"), apiKey)
        assertEquals("Sun, 13 Dec 2026 13:00:00 GMT", response.expires)
        val request = requests.single()
        assertEquals("Bearer $apiKey", request.header("Authorization"))
        assertEquals("gzip,deflate", request.header("Accept-Encoding"))
        assertFalse(apiKey in request.url.toString())
    }

    @Test
    fun locationFillsNameCountryAndTimeZone() = runBlocking {
        val spot = provider(FakeClient()).forecast(ForecastLocation(-41.1281, -71.348))
        assertEquals("San Carlos de Bariloche", spot.spotName)
        assertEquals("Argentina", spot.country)
        assertEquals("America/Argentina/Salta", spot.tz)
        assertEquals(-3, spot.gmtHourOffset)
    }

    @Test
    fun missingKeyNeverCallsTheNetwork() {
        listOf(null, "", "  ").forEach { key ->
            val client = FakeClient()
            assertThrows<AccuWeatherMissingKeyException> { runBlocking { provider(client, key).forecast(bariloche) } }
            assertTrue(client.sent.isEmpty())
        }
    }

    @Test
    fun rejectedKey() {
        val client = FakeClient(geopositionStatus = 401)
        val error = assertThrows<AccuWeatherException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(401, error.statusCode)
        assertEquals(1, client.sent.size)
    }

    @Test
    fun fallsBackToShorterForecastsWhenThePlanForbidsThem() = runBlocking {
        var now = 1_797_163_200_000L
        val cache = AccuWeatherCache()
        val client = FakeClient(cache = cache, clock = { now }, hourlyStatus = { if (it > 24) 403 else 200 })
        provider(client).forecast(bariloche)
        assertEquals(
            listOf(
                "/locations/v1/cities/geoposition/search",
                "/forecasts/v1/hourly/120hour/5857",
                "/forecasts/v1/hourly/72hour/5857",
                "/forecasts/v1/hourly/24hour/5857",
            ),
            paths(client)
        )
        assertEquals(24, client.usage.planHours(AccuWeatherUsage.fingerprint(apiKey)))
        now += 3_600_000L
        provider(client).forecast(bariloche)
        assertEquals(5, client.sent.size)
        assertEquals("/forecasts/v1/hourly/24hour/5857", paths(client).last())
    }

    @Test
    fun forbiddenEverywhere() {
        val client = FakeClient(hourlyStatus = { 403 })
        val error = assertThrows<AccuWeatherException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(403, error.statusCode)
        assertEquals(5, client.sent.size)
    }

    @Test
    fun unauthorizedHourlyDoesNotFallBack() {
        val client = FakeClient(hourlyStatus = { 401 })
        val error = assertThrows<AccuWeatherException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(401, error.statusCode)
        assertEquals(2, client.sent.size)
    }

    @Test
    fun retriesServerErrorsButNotBadRequests() {
        var attempts = 0
        val flaky = FakeClient(hourlyStatus = { if (++attempts < 3) 503 else 200 })
        runBlocking { provider(flaky).forecast(bariloche) }
        assertEquals(4, flaky.sent.size)
        val bad = FakeClient(hourlyStatus = { 400 })
        val error = assertThrows<AccuWeatherException> { runBlocking { provider(bad).forecast(bariloche) } }
        assertEquals(400, error.statusCode)
        assertEquals(2, bad.sent.size)
    }

    @Test
    fun cachesLocationsAndForecastsUntilTheyExpire() = runBlocking {
        var now = 1_797_163_200_000L
        val client = FakeClient(cache = AccuWeatherCache(), clock = { now }, expires = "Sun, 13 Dec 2026 13:00:00 GMT")
        provider(client).forecast(bariloche)
        provider(client).forecast(bariloche)
        assertEquals(2, client.sent.size)
        now = 1_797_166_860_000L
        provider(client).forecast(bariloche)
        assertEquals(3, client.sent.size)
        assertEquals("/forecasts/v1/hourly/120hour/5857", paths(client).last())
        provider(client).forecast(ForecastLocation(-41.12814, -71.34796, "Bariloche"))
        assertEquals(3, client.sent.size)
    }

    @Test
    fun countsEverySentRequestButNotCacheHits() = runBlocking {
        val client = FakeClient(hourlyStatus = { if (it > 12) 403 else 200 })
        provider(client).forecast(bariloche)
        assertEquals(5, client.usage.callsThisMonth)
        provider(client).forecast(bariloche)
        assertEquals(5, client.usage.callsThisMonth)
        assertEquals(5, client.sent.size)
        assertEquals(14_000, client.usage.monthlyLimit)
        assertNull(client.usage.remainingFromServer)
        val provider = provider(client)
        assertEquals(5, provider.callsThisMonth)
        assertEquals(14_000, provider.monthlyLimit)
        assertNull(provider.remainingFromServer)
    }

    @Test
    fun retriesAndRejectionsAreCounted() {
        var attempts = 0
        val usage = AccuWeatherUsage(InMemoryAccuWeatherUsageStore(), clock = { 1_797_163_200_000L })
        runBlocking { provider(FakeClient(usage = usage, hourlyStatus = { if (++attempts < 3) 503 else 200 })).forecast(bariloche) }
        assertEquals(4, usage.callsThisMonth)
        assertThrows<AccuWeatherException> { runBlocking { provider(FakeClient(usage = usage, geopositionStatus = 401)).forecast(bariloche) } }
        assertEquals(5, usage.callsThisMonth)
    }

    @Test
    fun theMonthlyLimitStopsTheNetwork() = runBlocking {
        val clock = { 1_797_163_200_000L }
        val client = FakeClient(clock = clock, usage = AccuWeatherUsage(InMemoryAccuWeatherUsageStore(), 2, clock))
        provider(client).forecast(bariloche)
        assertEquals(2, client.usage.callsThisMonth)
        assertThrows<AccuWeatherMonthlyLimitException> { runBlocking { provider(client).forecast(ForecastLocation(-34.6, -58.4, "Buenos Aires")) } }
        assertEquals(2, client.sent.size)
        assertEquals(2, client.usage.callsThisMonth)
        provider(client).forecast(bariloche)
        assertEquals(2, client.sent.size)
    }

    @Test
    fun theCountResetsWhenTheMonthChanges() = runBlocking {
        var now = 1_798_761_540_000L
        val usage = AccuWeatherUsage(InMemoryAccuWeatherUsageStore(), 2) { now }
        val client = FakeClient(clock = { now }, usage = usage)
        provider(client).forecast(bariloche)
        assertEquals(2, usage.callsThisMonth)
        now = 1_798_761_600_000L
        assertEquals(0, usage.callsThisMonth)
        provider(client).forecast(ForecastLocation(-34.6, -58.4, "Buenos Aires"))
        assertEquals(1, usage.callsThisMonth)
        assertEquals("2026-12", AccuWeatherUsage.month(1_798_761_540_000L))
        assertEquals("2027-01", AccuWeatherUsage.month(1_798_761_600_000L))
    }

    @Test
    fun serverRemainingZeroStopsTheNetwork() = runBlocking {
        var now = 1_797_163_200_000L
        val usage = AccuWeatherUsage(InMemoryAccuWeatherUsageStore()) { now }
        val client = FakeClient(clock = { now }, usage = usage, hourlyStatus = { 403 }, remaining = { 0 })
        assertThrows<AccuWeatherMonthlyLimitException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(1, client.sent.size)
        assertEquals(0, usage.remainingFromServer)
        val other = FakeClient(clock = { now }, usage = usage, remaining = { 41 })
        provider(other, "another-key").forecast(bariloche)
        assertEquals(41, usage.remainingFromServer)
        now += 24 * 3_600_000L
        val nextDay = FakeClient(clock = { now }, usage = usage, remaining = { 5 })
        provider(nextDay).forecast(bariloche)
        assertEquals(2, nextDay.sent.size)
    }

    @Test
    fun rememberedPlanLengthSurvivesARelaunch() = runBlocking {
        val store = InMemoryAccuWeatherUsageStore()
        provider(FakeClient(usage = AccuWeatherUsage(store), hourlyStatus = { if (it > 12) 403 else 200 })).forecast(bariloche)
        val relaunched = FakeClient(usage = AccuWeatherUsage(store), hourlyStatus = { if (it > 12) 403 else 200 })
        provider(relaunched).forecast(bariloche)
        assertEquals(listOf("/locations/v1/cities/geoposition/search", "/forecasts/v1/hourly/12hour/5857"), paths(relaunched))
    }

    @Test
    fun rememberedShortestLengthForbiddenDoesNotTryLongerOnes() {
        val usage = AccuWeatherUsage(InMemoryAccuWeatherUsageStore()).apply { storePlanHours(12, AccuWeatherUsage.fingerprint(apiKey)) }
        val client = FakeClient(usage = usage, hourlyStatus = { 403 })
        val error = assertThrows<AccuWeatherException> { runBlocking { provider(client).forecast(bariloche) } }
        assertEquals(403, error.statusCode)
        assertEquals(listOf("/locations/v1/cities/geoposition/search", "/forecasts/v1/hourly/12hour/5857"), paths(client))
    }

    @Test
    fun rememberedLengthStepsDownWhenForbidden() = runBlocking {
        val usage = AccuWeatherUsage(InMemoryAccuWeatherUsageStore()).apply { storePlanHours(72, AccuWeatherUsage.fingerprint(apiKey)) }
        val client = FakeClient(usage = usage, hourlyStatus = { if (it > 24) 403 else 200 })
        provider(client).forecast(bariloche)
        assertEquals(listOf("/forecasts/v1/hourly/72hour/5857", "/forecasts/v1/hourly/24hour/5857"), paths(client).drop(1))
        assertEquals(24, usage.planHours(AccuWeatherUsage.fingerprint(apiKey)))
    }

    @Test
    fun fingerprintNeverContainsTheKey() {
        listOf(apiKey, "abc", "0123456789abcdef", "0123456789abcdef0123456789abcdef").forEach { key ->
            val fingerprint = AccuWeatherUsage.fingerprint(key)
            assertEquals(16, fingerprint.length)
            assertFalse(fingerprint == key)
            assertFalse(key in fingerprint)
            assertTrue(fingerprint.all { it in "0123456789abcdef" })
        }
        assertEquals("ba7816bf8f01cfea", AccuWeatherUsage.fingerprint("abc"))
        val store = InMemoryAccuWeatherUsageStore()
        val client = FakeClient(usage = AccuWeatherUsage(store), remaining = { 9 })
        runBlocking { provider(client).forecast(bariloche) }
        assertTrue(store.entries().isNotEmpty())
        store.entries().forEach { (key, value) ->
            assertFalse(apiKey in key)
            assertFalse(apiKey in value.toString())
        }
    }

    @Test
    fun forecastLifetimeIsClamped() {
        val now = 1_797_163_200_000L
        assertEquals(now + 60 * 60_000L, AccuWeatherCache.forecastExpiry(null, now))
        assertEquals(now + 60 * 60_000L, AccuWeatherCache.forecastExpiry(now + 60_000L, now))
        assertEquals(now + 3_600_000L, AccuWeatherCache.forecastExpiry(now + 3_600_000L, now))
        assertEquals(now + 14 * 24 * 3_600_000L, AccuWeatherCache.forecastExpiry(now + 60 * 24 * 3_600_000L, now))
    }

    @Test
    fun expiredForecastsAreDropped() {
        val cache = AccuWeatherCache()
        val now = 1_797_163_200_000L
        cache.storeForecast("u", "a", null, now)
        assertEquals("a", cache.forecast("u", now + 60_000L))
        assertNull(cache.forecast("u", now + 14 * 24 * 3_600_000L + 1))
    }

    @Test
    fun brokenResponses() {
        assertNull(runCatching { AccuWeatherClient.parseArray("not json") }.getOrNull())
        val error = assertThrows<AccuWeatherException> { AccuWeatherClient.location("[]") }
        assertNull(error.statusCode)
        assertThrows<AccuWeatherException> { AccuWeatherClient.location("null") }
    }

    @Test
    fun parsesHttpDates() {
        assertEquals(1_797_165_000_000L, AccuWeatherClient.httpDate("Sun, 13 Dec 2026 12:30:00 GMT"))
        assertNull(AccuWeatherClient.httpDate("soon"))
    }

    @Test
    fun describesItsModel() {
        val provider = AccuWeatherForecastProvider({ null })
        assertEquals("accuweather", provider.id)
        assertEquals("AccuWeather", provider.name)
        assertEquals("AW", provider.shortName)
        assertEquals(listOf("accuweather"), provider.models.map { it.id })
        assertEquals("AccuWeather", provider.models.first().provider)
        assertEquals(listOf("accuweather"), provider.defaultModelIds)
        assertEquals("accuweather", AccuWeatherForecastProvider.ID)
        assertEquals("Data from AccuWeather", AccuWeatherForecastProvider.ATTRIBUTION)
        assertEquals("https://www.accuweather.com", AccuWeatherForecastProvider.ATTRIBUTION_URL)
        assertEquals("https://developer.accuweather.com", AccuWeatherForecastProvider.API_KEY_URL)
        assertTrue(AccuWeatherForecastProvider.LOGO != 0)
        assertTrue(AccuWeatherForecastProvider.LOGO_STACKED != AccuWeatherForecastProvider.LOGO)
        assertTrue(runCatching { runBlocking { provider.searchPlaces("Bariloche", "es") } }.exceptionOrNull() is AccuWeatherException)
    }

    @Test
    fun everyModelHasASummaryInEveryLanguage() {
        listOf("en", "es", "de", "fr", "pt").forEach { language ->
            AccuWeatherModel.catalog.forEach { assertTrue("$language ${it.id}", AccuWeatherModel.summaries[language]?.get(it.id) != null) }
        }
        assertEquals(AccuWeatherModel.summary("accuweather", "en"), AccuWeatherModel.summary("accuweather", "ja"))
    }
}
