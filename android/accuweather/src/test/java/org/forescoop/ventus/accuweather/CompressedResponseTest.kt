package org.forescoop.ventus.accuweather

import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.util.zip.GZIPOutputStream
import kotlin.concurrent.thread

class CompressedResponseTest {
    @Test
    fun gzippedReplyIsReadAsText() = runBlocking {
        val body = """{"wind":"41.7 km/h"}"""
        val zipped = ByteArrayOutputStream().also { out -> GZIPOutputStream(out).use { it.write(body.toByteArray()) } }.toByteArray()
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { server ->
            server.soTimeout = 10_000
            val worker = thread {
                server.accept().use { socket ->
                    val lines = socket.getInputStream().bufferedReader().lineSequence().takeWhile { it.isNotEmpty() }.toList()
                    val acceptsGzip = lines.any { it.startsWith("Accept-Encoding:", ignoreCase = true) && it.contains("gzip") }
                    val payload = if (acceptsGzip) zipped else body.toByteArray()
                    val encoding = if (acceptsGzip) "Content-Encoding: gzip\r\n" else ""
                    socket.getOutputStream().apply {
                        write("HTTP/1.1 200 OK\r\n${encoding}Content-Length: ${payload.size}\r\nConnection: close\r\n\r\n".toByteArray())
                        write(payload)
                        flush()
                    }
                }
            }
            val response = AccuWeatherClient().fetch("http://127.0.0.1:${server.localPort}/".toHttpUrl(), "secret-key-123")
            worker.join(10_000)
            assertEquals(body, response.body)
        }
    }
}
