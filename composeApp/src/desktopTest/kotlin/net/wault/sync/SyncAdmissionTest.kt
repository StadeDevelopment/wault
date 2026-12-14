package net.wault.sync

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import net.wault.transport.Connection
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SyncAdmissionTest {
    private class MemoryConnection(private val frames: List<ByteArray>) : Connection {
        override val remoteAddress = "pipe://memory"
        val writes = mutableListOf<ByteArray>()
        var reads = 0
        override suspend fun receive() = frames.getOrNull(reads++)
        override suspend fun send(frame: ByteArray) {
            writes.add(frame.copyOf())
        }
        override suspend fun close() = Unit
    }

    private fun scenario(test: suspend TestScope.(SyncNode, SyncNode, List<ByteArray>) -> Unit) = runTest {
        val clock = AtomicLong()
        val sender = SyncNode("sender", backgroundScope, clock)
        val receiver = SyncNode("receiver", backgroundScope, clock)
        try {
            sender.vault.setup("synthetic sender")
            receiver.vault.setup("synthetic receiver")
            pair(sender, receiver)
            val frames = authenticate(sender, receiver)
            try {
                test(sender, receiver, frames)
            } finally {
                frames.forEach { it.fill(0) }
            }
        } finally {
            sender.close()
            receiver.close()
        }
    }

    private suspend fun authenticate(sender: SyncNode, receiver: SyncNode): List<ByteArray> = coroutineScope {
        val frames = mutableListOf<ByteArray>()
        val (left, right) = connectedPipes()
        val source = object : Connection by left {
            override suspend fun send(frame: ByteArray) {
                frames.add(frame.copyOf())
                left.send(frame)
            }
        }
        val initiator = async {
            SyncPeerAuth(sender.crypto).initiate(
                source, sender.devices.localDevice(), assertNotNull(sender.devices.peer(receiver.deviceId))
            )
        }
        val responder = SyncPeerAuth(receiver.crypto).respond(
            right, assertNotNull(right.receive()), receiver.devices.localDevice(),
            assertNotNull(receiver.devices.peer(sender.deviceId))
        )
        assertNotNull(responder).close()
        assertNotNull(initiator.await()).close()
        assertEquals(2, frames.size)
        frames
    }

    @Test
    fun unknownSenderGetsNoResponse() = scenario { _, _, frames ->
        val isolated = SyncNode("isolated", backgroundScope, AtomicLong())
        try {
            isolated.vault.setup("synthetic isolated")
            val connection = MemoryConnection(frames)
            assertFalse(isolated.service.exchange(connection, null, false))
            assertEquals(1, connection.reads)
            assertTrue(connection.writes.isEmpty())
            assertTrue(isolated.devices.peers().isEmpty())
        } finally {
            isolated.close()
        }
    }

    @Test
    fun revokedPeerCannotResumeOrUseCachedRatchet() = scenario { sender, receiver, frames ->
        val payload = byteArrayOf(1, 2)
        val initial = assertNotNull(sender.sessions.seal(receiver.deviceId, payload))
        assertContentEquals(payload, receiver.sessions.open(sender.deviceId, initial))
        val pending = assertNotNull(sender.sessions.seal(receiver.deviceId, payload))
        receiver.devices.revoke(sender.deviceId)
        assertNull(receiver.sessions.open(sender.deviceId, pending))
        val connection = MemoryConnection(frames)
        assertFalse(receiver.service.exchange(connection, null, false))
        assertEquals(1, connection.reads)
        assertTrue(connection.writes.isEmpty())
        assertNull(receiver.devices.peer(sender.deviceId))
    }

    @Test
    fun previouslySuccessfulProofCannotAuthenticateAnotherSession() = scenario { _, receiver, frames ->
        val connection = MemoryConnection(frames)
        assertFalse(receiver.service.exchange(connection, null, false))
        assertEquals(2, connection.reads)
        assertEquals(1, connection.writes.size)
        assertEquals(64, connection.writes.single().size)
    }
}
