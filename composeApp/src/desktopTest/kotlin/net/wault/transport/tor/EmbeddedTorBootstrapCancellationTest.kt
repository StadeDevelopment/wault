package net.wault.transport.tor

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import net.wault.testing.JvmTestLauncher
import net.wault.transport.LoopbackTestPorts
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class EmbeddedTorBootstrapCancellationTest {

    private val limitMillis = 3_000L

    private fun <T> withStalledTor(mode: String, action: (EmbeddedTorManager, File) -> T): T {
        val root = Files.createTempDirectory("embedded-tor-stall").toFile()
        val before = JvmTestLauncher.descendants()
        try {
            val torDir = File(root, "tor").apply { mkdirs() }
            val dataDir = File(torDir, "data").apply { mkdirs() }
            val executable = JvmTestLauncher.create(torDir, "fake-tor", FakeTorProcess::class.java, mode)
            val manager = EmbeddedTorManager(
                root,
                layoutProvider = { TorLayout(torDir, executable, dataDir, null, null) },
                pidProvider = { 0L },
                onionKeyPublication = OnionKeyPublication.forRuntime(),
                portProvider = LoopbackTestPorts::tor
            )
            return action(manager, root)
        } finally {
            val leaked = JvmTestLauncher.leakedSince(before)
            root.deleteRecursively()
            assertTrue(leaked.isEmpty(), "no Tor process may outlive a cancelled bootstrap: $leaked")
        }
    }

    private suspend fun awaitBootstrapping(manager: EmbeddedTorManager) {
        withTimeout(30_000) { manager.statusFlow.first { it is TorStatus.Bootstrapping } }
    }

    private suspend fun awaitStage(root: File, stage: String) {
        withTimeout(30_000) { while (!FakeTorProcess.reached(dataDir(root), stage)) delay(50) }
    }

    private fun dataDir(root: File) = File(root, "tor/data")

    private fun elapsed(block: () -> Unit): Long {
        val start = System.nanoTime()
        block()
        return (System.nanoTime() - start) / 1_000_000
    }

    @Test
    fun cancellingTheCallerEndsABootstrapThatNeverCompletes() = withStalledTor(FakeTorProcess.STALL_BOOTSTRAP) { manager, root ->
        runBlocking {
            val boot = async(Dispatchers.Default) { manager.ensureReady(0, TorBridgeConfig()) }
            awaitBootstrapping(manager)
            awaitStage(root, FakeTorProcess.STAGE_BOOTSTRAP)
            val cancelMillis = elapsed { runBlocking { boot.cancelAndJoin() } }
            val shutdownMillis = elapsed { runBlocking { manager.shutdown() } }
            assertTrue(cancelMillis < limitMillis, "a stalled bootstrap held its caller for $cancelMillis ms")
            assertTrue(shutdownMillis < limitMillis, "shutdown after a stalled bootstrap took $shutdownMillis ms")
            assertTrue(!manager.isAlive(), "the Tor process must be stopped")
            assertTrue(!File(root, "tor/onion.key").exists(), "an aborted bootstrap must not publish an onion identity")
        }
    }

    @Test
    fun cancellingTheCallerEndsABootstrapWhoseControlPortNeverAnswers() = withStalledTor(FakeTorProcess.SILENT_CONTROL) { manager, root ->
        runBlocking {
            val started = CompletableDeferred<Unit>()
            val boot = launch(Dispatchers.Default) {
                started.complete(Unit)
                runCatching { manager.ensureReady(0, TorBridgeConfig()) }
            }
            started.await()
            awaitStage(root, FakeTorProcess.STAGE_CONTROL)
            Thread.sleep(1_000)
            val cancelMillis = elapsed { runBlocking { boot.cancelAndJoin() } }
            val shutdownMillis = elapsed { runBlocking { manager.shutdown() } }
            assertTrue(cancelMillis < limitMillis, "a silent control port held its caller for $cancelMillis ms")
            assertTrue(shutdownMillis < limitMillis, "shutdown after a silent control port took $shutdownMillis ms")
            assertTrue(!manager.isAlive(), "the Tor process must be stopped")
            assertTrue(!File(root, "tor/onion.key").exists(), "an aborted bootstrap must not publish an onion identity")
        }
    }

    @Test
    fun shutdownDoesNotWaitForABootstrapThatNeverCompletes() = withStalledTor(FakeTorProcess.STALL_BOOTSTRAP) { manager, root ->
        runBlocking {
            val boot = async(Dispatchers.Default) { runCatching { manager.ensureReady(0, TorBridgeConfig()) } }
            awaitBootstrapping(manager)
            awaitStage(root, FakeTorProcess.STAGE_BOOTSTRAP)
            val shutdownMillis = elapsed { runBlocking { manager.shutdown() } }
            val outcome = withTimeout(limitMillis) { boot.await() }
            assertTrue(shutdownMillis < limitMillis, "shutdown waited $shutdownMillis ms for a stalled bootstrap")
            assertTrue(outcome.isFailure, "a bootstrap interrupted by shutdown must fail rather than report Tor as ready")
            assertTrue(!manager.isAlive(), "the Tor process must be stopped")
        }
    }

    @Test
    fun shutdownDoesNotWaitWhileTheControlPortNeverOpens() = withStalledTor(FakeTorProcess.NO_CONTROL_PORT) { manager, root ->
        runBlocking {
            val boot = async(Dispatchers.Default) { runCatching { manager.ensureReady(0, TorBridgeConfig()) } }
            awaitBootstrapping(manager)
            withTimeout(30_000) { while (!cookieWritten(root)) delay(50) }
            Thread.sleep(500)
            val shutdownMillis = elapsed { runBlocking { manager.shutdown() } }
            val outcome = withTimeout(limitMillis) { boot.await() }
            assertTrue(shutdownMillis < limitMillis, "shutdown waited $shutdownMillis ms for a control port that never opened")
            assertTrue(outcome.isFailure, "a bootstrap interrupted by shutdown must fail rather than report Tor as ready")
            assertTrue(!manager.isAlive(), "the Tor process must be stopped")
            assertFalse(FakeTorProcess.reached(dataDir(root), FakeTorProcess.STAGE_CONTROL), "no control connection may exist without a control port")
        }
    }

    @Test
    fun aTorProcessThatExitsBeforeItsControlPortOpensFailsTheBootstrapPromptly() = withStalledTor(FakeTorProcess.EXIT_BEFORE_CONTROL) { manager, root ->
        runBlocking {
            val bootMillis = elapsed { runBlocking { runCatching { manager.ensureReady(0, TorBridgeConfig()) }.also { assertTrue(it.isFailure, "a Tor process that exited must not be reported as ready") } } }
            assertTrue(bootMillis < 10_000, "a bootstrap kept waiting $bootMillis ms for a Tor process that had already exited")
            assertTrue(!manager.isAlive(), "the Tor process must be stopped")
            assertFalse(FakeTorProcess.reached(dataDir(root), FakeTorProcess.STAGE_CONTROL), "no control connection may exist after Tor exited")
        }
    }

    private fun cookieWritten(root: File): Boolean =
        root.walkTopDown().any { it.isFile && it.length() == 32L && it.name.contains("cookie") }
}
