package net.wault.transport

import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class LinkEncryptionTest {

    @Test
    fun rejectsNonKeyExchangeAndInvalidPeerKeyWithoutApplicationTraffic() = runTest {
        for (firstFrame in listOf(byteArrayOf(1), LinkEncryption.keyExchangeFrame(ByteArray(32)))) {
            val frames = mutableListOf<ByteArray>()
            var closed = false
            val raw = object : Connection {
                override val remoteAddress = "lan://test"
                override suspend fun send(frame: ByteArray) { frames.add(frame) }
                override suspend fun receive(): ByteArray = firstFrame
                override suspend fun close() { closed = true }
            }
            val link = EncryptedLinkConnection(raw)
            assertFailsWith<LinkNegotiationFailed> { link.send(byteArrayOf(2)) }
            assertTrue(closed)
            assertNotNull(LinkEncryption.peerKeyFrom(frames.single()))
        }
    }

    @Test
    fun negotiationTimeoutClosesWithoutSendingApplicationFrames() = runTest {
        val frames = mutableListOf<ByteArray>()
        var closed = false
        val raw = object : Connection {
            override val remoteAddress = "lan://test"
            override suspend fun send(frame: ByteArray) { frames.add(frame) }
            override suspend fun receive(): ByteArray? = awaitCancellation()
            override suspend fun close() { closed = true }
        }
        val link = EncryptedLinkConnection(raw)

        assertFailsWith<LinkNegotiationFailed> { link.send("message".encodeToByteArray()) }
        assertFailsWith<LinkNegotiationFailed> { link.receive() }
        assertTrue(closed)
        assertNotNull(LinkEncryption.peerKeyFrom(frames.single()))
    }
}
