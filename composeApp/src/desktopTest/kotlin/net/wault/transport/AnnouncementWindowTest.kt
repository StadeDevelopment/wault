package net.wault.transport

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class AnnouncementWindowTest {
    private var now = 5_000L
    private val window = AnnouncementWindow { now }

    @Test
    fun nothingIsAnnouncedOutsideAPairingWindow() {
        assertFalse(window.isOpen())
        now += 60_000
        assertFalse(window.isOpen())
    }

    @Test
    fun aPairingWindowAnnouncesOnlyUntilItsLimit() {
        window.open(durationMillis = 600_000)
        assertTrue(window.isOpen())
        now += 599_999
        assertTrue(window.isOpen())
        now += 1
        assertFalse(window.isOpen())
    }

    @Test
    fun closingEndsTheWindowImmediately() {
        window.open(durationMillis = 600_000)
        window.close()
        assertFalse(window.isOpen())
    }

    @Test
    fun aContinuousWindowKeepsAnnouncingWithoutPairing() {
        val continuous = AnnouncementWindow(continuous = true) { now }
        assertTrue(continuous.isOpen())
        now += 3_600_000
        assertTrue(continuous.isOpen())
    }

    @Test
    fun anInvalidDurationNeverOpensTheWindow() {
        window.open(durationMillis = 0)
        assertFalse(window.isOpen())
        window.open(durationMillis = -1)
        assertFalse(window.isOpen())
    }
}
