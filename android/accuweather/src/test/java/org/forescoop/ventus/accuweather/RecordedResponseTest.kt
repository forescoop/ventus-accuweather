package org.forescoop.ventus.accuweather

import com.google.gson.JsonArray
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class RecordedResponseTest {
    companion object {
        fun fixtureText(name: String = "accuweather-hourly-bariloche.json"): String = File("../../Fixtures/$name").readText()
    }

    private fun hourly(): JsonArray = JsonParser.parseString(fixtureText()).asJsonArray

    private fun translate(timeZone: String? = "America/Argentina/Salta"): JsonObject =
        AccuWeatherTranslator.spotForecastJson(hourly(), latitude = -41.1281, longitude = -71.348, altitude = 795.0, timeZone = timeZone)!!

    private fun series(json: JsonObject, key: String): JsonObject =
        json.getAsJsonObject("forecast").getAsJsonObject("accuweather").getAsJsonObject(key) ?: JsonObject()

    private fun value(json: JsonObject, key: String, hour: Int): Double? =
        series(json, key).get(hour.toString())?.asDouble

    @Test
    fun timestampsBecomeHourOffsetsFromTheFirstHour() {
        val json = translate()
        val info = json.getAsJsonObject("forecast").getAsJsonObject("accuweather")
        assertEquals(1_797_163_200L, info.get("initstamp").asLong)
        assertEquals("AccuWeather", info.get("model_name").asString)
        assertEquals((0 until 24).filter { it != 7 }.map { it.toString() }.toSet(), series(json, "WINDSPD").keySet())
        assertEquals(24, series(json, "TMP").size())
        assertEquals(0, json.getAsJsonArray("models").size())
    }

    @Test
    fun dateTimeIsUsedWithoutEpoch() {
        val items = JsonArray().apply { hourly().forEach { add(it.asJsonObject.deepCopy().apply { remove("EpochDateTime") }) } }
        val json = AccuWeatherTranslator.spotForecastJson(items)!!
        assertEquals(1_797_163_200L, json.getAsJsonObject("forecast").getAsJsonObject("accuweather").get("initstamp").asLong)
        assertEquals(22.6, value(json, "WINDSPD", 23)!!, 0.0)
    }

    @Test
    fun windIsConvertedFromKilometersPerHourToKnots() {
        val json = translate()
        assertEquals(9.7, value(json, "WINDSPD", 0)!!, 0.0)
        assertEquals(19.4, value(json, "WINDSPD", 2)!!, 0.0)
        assertEquals(0.0, value(json, "WINDSPD", 5)!!, 0.0)
        assertEquals(18.3, value(json, "GUST", 0)!!, 0.0)
        assertEquals(33.7, value(json, "GUST", 2)!!, 0.0)
    }

    @Test
    fun otherUnitsPassThrough() {
        val json = translate()
        assertEquals(14.2, value(json, "TMP", 0)!!, 0.0)
        assertEquals(10.0, value(json, "TMPE", 23)!!, 0.0)
        assertEquals(359.0, value(json, "WINDDIR", 2)!!, 0.0)
        assertEquals("N", series(json, "WINDIRNAME").get("2").asString)
        assertEquals("W", series(json, "WINDIRNAME").get("0").asString)
        assertEquals(10.0, value(json, "TCDC", 1)!!, 0.0)
        assertEquals(100.0, value(json, "TCDC", 10)!!, 0.0)
        assertEquals(44.0, value(json, "RH", 0)!!, 0.0)
    }

    @Test
    fun missingValuesStayMissing() {
        val json = translate()
        assertNull(series(json, "WINDSPD").get("7"))
        assertNotNull(series(json, "WINDDIR").get("7"))
        assertNull(series(json, "GUST").get("1"))
        assertNull(series(json, "TCDC").get("2"))
        assertNull(series(json, "RH").get("2"))
        assertNull(series(json, "APCP1").get("4"))
        assertNull(series(json, "APCP1").get("0"))
        assertEquals(0, series(json, "SLP").size())
        assertEquals(0, series(json, "LCDC").size())
    }

    @Test
    fun precipitationCoversThePrecedingHour() {
        val json = translate()
        assertEquals(0.0, value(json, "APCP1", 1)!!, 0.0)
        assertEquals(0.4, value(json, "APCP1", 11)!!, 0.0)
        assertEquals(3.0, value(json, "APCP1", 15)!!, 0.0)
        assertEquals(0.0, value(json, "APCP1", 24)!!, 0.0)
        assertEquals(23, series(json, "APCP1").size())
    }

    @Test
    fun locationTimeZoneAndSun() {
        val json = translate()
        assertEquals("America/Argentina/Salta", json.get("tz").asString)
        assertEquals(-3, json.get("gmt_hour_offset").asInt)
        assertEquals(-41.1281, json.get("lat").asDouble, 0.0)
        assertEquals(-71.348, json.get("lon").asDouble, 0.0)
        assertEquals(795, json.get("alt").asInt)
        assertEquals("06:07", json.get("sunrise").asString)
        assertEquals("21:13", json.get("sunset").asString)
    }

    @Test
    fun unknownTimeZoneFallsBackToLongitude() {
        val json = translate(timeZone = null)
        assertNull(json.get("tz"))
        assertEquals(-5, json.get("gmt_hour_offset").asInt)
    }

    @Test
    fun translatesIntoASpotForecast() {
        val spot = AccuWeatherRepository.spotForecast(translate())
        val forecast = spot.forecasts.first().info!!
        assertEquals(9.7, forecast.windSpeed("0")!!, 0.0)
        assertEquals(2.5, forecast.precipitation1("13")!!, 0.0)
    }

    @Test
    fun emptyOrBrokenResponses() {
        assertNull(AccuWeatherTranslator.spotForecastJson(JsonArray()))
        assertNull(AccuWeatherTranslator.spotForecastJson(JsonParser.parseString("""[{"DateTime":"soon"}]""").asJsonArray))
        assertNull(AccuWeatherTranslator.spotForecastJson(JsonParser.parseString("""[{"EpochDateTime":1797163200,"Temperature":{"Value":3.0}}]""").asJsonArray))
    }

    @Test
    fun geoposition() {
        val place = AccuWeatherTranslator.location(JsonParser.parseString(fixtureText("accuweather-geoposition-bariloche.json")).asJsonObject)!!
        assertEquals("5857", place.key)
        assertEquals("San Carlos de Bariloche", place.name)
        assertEquals("Argentina", place.country)
        assertEquals("Río Negro", place.region)
        assertEquals("America/Argentina/Salta", place.timeZone)
        assertEquals(-41.1281, place.latitude!!, 0.0)
        assertEquals(-71.348, place.longitude!!, 0.0)
        assertEquals(795.0, place.elevation!!, 0.0)
        assertNull(AccuWeatherTranslator.location(JsonParser.parseString("""{"Key":""}""").asJsonObject))
        assertNull(AccuWeatherTranslator.location(JsonObject()))
    }

    @Test
    fun weatherIcons() {
        val icons = hourly().take(15).map { it.asJsonObject.get("WeatherIcon").asInt }
        assertEquals(listOf(0, 0, 1, 1, 2, 2, 2, 3, 3, 3, 81, 81, 63, 63, 95), icons.map { AccuWeatherTranslator.weatherCode(it) })
        assertEquals(73, AccuWeatherTranslator.weatherCode(22))
        assertNull(AccuWeatherTranslator.weatherCode(32))
        assertNull(AccuWeatherTranslator.weatherCode(99))
    }

    @Test
    fun urls() {
        assertEquals(
            "https://dataservice.accuweather.com/locations/v1/cities/geoposition/search?q=-41.1281%2C-71.3480&language=es",
            AccuWeatherTranslator.geopositionUrl(-41.12814, -71.348, "es").toString()
        )
        assertEquals(
            "https://dataservice.accuweather.com/forecasts/v1/hourly/120hour/5857?metric=true&details=true&language=en",
            AccuWeatherTranslator.hourlyUrl("5857", 120, "en").toString()
        )
        assertTrue(runCatching { AccuWeatherTranslator.hourlyUrl("", 12, "en") }.isFailure)
    }
}
