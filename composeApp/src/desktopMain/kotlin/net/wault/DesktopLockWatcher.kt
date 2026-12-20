package net.wault

import java.awt.AWTEvent
import java.awt.Desktop
import java.awt.EventQueue
import java.awt.Frame
import java.awt.Toolkit
import java.awt.Window
import java.awt.desktop.SystemEventListener
import java.awt.desktop.SystemSleepEvent
import java.awt.desktop.SystemSleepListener
import java.awt.desktop.UserSessionEvent
import java.awt.desktop.UserSessionListener
import java.awt.event.AWTEventListener
import java.awt.event.WindowEvent
import java.awt.event.WindowFocusListener
import java.awt.event.WindowStateListener
import javax.swing.Timer

private const val TICK_MILLIS = 1_000
private const val UNREPORTED_SLEEP_MILLIS = 5_000L
private const val INPUT_EVENTS = AWTEvent.KEY_EVENT_MASK or AWTEvent.MOUSE_EVENT_MASK or
    AWTEvent.MOUSE_MOTION_EVENT_MASK or AWTEvent.MOUSE_WHEEL_EVENT_MASK

class DesktopLockWatcher(
    private val current: () -> AppContainer?,
    private val wallClock: () -> Long = { currentTimeMillis() },
    private val monotonicClock: () -> Long = { monotonicMillis() }
) {
    private var focused = true
    private var minimised = false
    private var asleep = false
    private var sessionActive = true
    private var inBackground = false
    private var lastTickWall = wallClock()
    private var lastTickMonotonic = monotonicClock()

    fun focusLost(toOwnWindow: Boolean) {
        if (toOwnWindow) return
        focused = false
        update()
    }

    fun focusGained() {
        focused = true
        update()
    }

    fun iconified() {
        minimised = true
        update()
    }

    fun deiconified() {
        minimised = false
        update()
    }

    fun systemSleep() {
        asleep = true
        update()
    }

    fun systemWake() {
        asleep = false
        update()
    }

    fun sessionDeactivated() {
        sessionActive = false
        update()
    }

    fun sessionActivated() {
        sessionActive = true
        update()
    }

    fun userInput() {
        if (!inBackground) current()?.onUserActivity()
    }

    fun tick() {
        val wallNow = wallClock()
        val monotonicNow = monotonicClock()
        val unreported = (wallNow - lastTickWall) - (monotonicNow - lastTickMonotonic) > UNREPORTED_SLEEP_MILLIS
        lastTickWall = wallNow
        lastTickMonotonic = monotonicNow
        val container = current() ?: return
        if (inBackground) {
            container.isSessionValid()
            return
        }
        if (unreported) {
            container.onEnterBackground()
            container.onEnterForeground()
        }
        container.checkIdle()
    }

    private fun update() {
        val background = !focused || minimised || asleep || !sessionActive
        if (background == inBackground) return
        inBackground = background
        val container = current() ?: return
        if (background) {
            container.onEnterBackground()
        } else {
            container.onEnterForeground()
            container.onUserActivity()
        }
    }

    fun install(window: Window): AutoCloseable {
        val focus = object : WindowFocusListener {
            override fun windowGainedFocus(event: WindowEvent) = focusGained()
            override fun windowLostFocus(event: WindowEvent) = focusLost(toOwnWindow = event.oppositeWindow != null)
        }
        val state = WindowStateListener { event ->
            if (event.newState and Frame.ICONIFIED != 0) iconified() else deiconified()
        }
        val input = AWTEventListener { userInput() }
        val timer = Timer(TICK_MILLIS) { tick() }
        window.addWindowFocusListener(focus)
        window.addWindowStateListener(state)
        Toolkit.getDefaultToolkit().addAWTEventListener(input, INPUT_EVENTS)
        val systemListeners = installSystemListeners()
        timer.start()
        return AutoCloseable {
            timer.stop()
            window.removeWindowFocusListener(focus)
            window.removeWindowStateListener(state)
            Toolkit.getDefaultToolkit().removeAWTEventListener(input)
            systemListeners.forEach { listener ->
                runCatching { Desktop.getDesktop().removeAppEventListener(listener) }
            }
        }
    }

    private fun installSystemListeners(): List<SystemEventListener> {
        if (!Desktop.isDesktopSupported()) return emptyList()
        val desktop = Desktop.getDesktop()
        val installed = mutableListOf<SystemEventListener>()
        if (desktop.isSupported(Desktop.Action.APP_EVENT_SYSTEM_SLEEP)) {
            val sleep = object : SystemSleepListener {
                override fun systemAboutToSleep(event: SystemSleepEvent) = onEdt { systemSleep() }
                override fun systemAwoke(event: SystemSleepEvent) = onEdt { systemWake() }
            }
            if (runCatching { desktop.addAppEventListener(sleep) }.isSuccess) installed.add(sleep)
        }
        if (desktop.isSupported(Desktop.Action.APP_EVENT_USER_SESSION)) {
            val session = object : UserSessionListener {
                override fun userSessionDeactivated(event: UserSessionEvent) = onEdt { sessionDeactivated() }
                override fun userSessionActivated(event: UserSessionEvent) = onEdt { sessionActivated() }
            }
            if (runCatching { desktop.addAppEventListener(session) }.isSuccess) installed.add(session)
        }
        return installed
    }

    private fun onEdt(action: () -> Unit) {
        if (EventQueue.isDispatchThread()) action() else EventQueue.invokeLater(action)
    }
}
