package net.wault.ui.screens

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import net.wault.AppContainer
import net.wault.security.BiometricEnrollOutcome
import net.wault.security.DuressPasswordConflictException
import net.wault.security.enrollBiometricUnlock
import net.wault.ui.components.PasswordField
import net.wault.ui.i18n.LocalStrings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

private const val MIN_MASTER_PASSWORD_LENGTH = 12

@Composable
internal fun AccessibilityConsentDialog(onAccept: () -> Unit, onDecline: () -> Unit) {
    val strings = LocalStrings.current

    AlertDialog(
        onDismissRequest = onDecline,
        title = { Text(strings.accessibilityConsentTitle) },
        text = {
            Text(
                strings.accessibilityConsentBody,
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.verticalScroll(rememberScrollState())
            )
        },
        confirmButton = { TextButton(onClick = onAccept) { Text(strings.accessibilityConsentAccept) } },
        dismissButton = { TextButton(onClick = onDecline) { Text(strings.accessibilityConsentDecline) } }
    )
}

@Composable
internal fun BiometricEnrollDialog(
    container: AppContainer,
    onEnrolled: () -> Unit,
    onDismiss: () -> Unit
) {
    val strings = LocalStrings.current
    val scope = rememberCoroutineScope()
    var password by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text(strings.settingsBiometrics) },
        text = {
            Column {
                Text(strings.biometricNeedsPassword, style = MaterialTheme.typography.bodyMedium)
                Spacer(Modifier.height(12.dp))
                PasswordField(
                    enabled = !busy,
                    value = password,
                    onValueChange = { password = it; error = null },
                    label = strings.masterPasswordLabel,
                    isError = error != null,
                    modifier = Modifier.fillMaxWidth()
                )
                error?.let {
                    Spacer(Modifier.height(8.dp))
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    if (busy) return@TextButton
                    val submitted = password
                    busy = true
                    scope.launch {
                        val valid = container.inSession(Dispatchers.Default) {
                            container.secrets.verifyMasterPassword(submitted)
                        }
                        if (valid != true) {
                            busy = false
                            if (valid == false) error = strings.wrongCurrentPassword
                            return@launch
                        }
                        val outcome = enrollBiometricUnlock(
                            strings.biometricEnrollTitle,
                            strings.biometricEnrollSubtitle,
                            strings.cancel,
                            submitted
                        )
                        busy = false
                        when (outcome) {
                            BiometricEnrollOutcome.Success -> {
                                container.inSession { container.secrets.setBiometricEnabled(true) } ?: return@launch
                                onEnrolled()
                            }
                            BiometricEnrollOutcome.Cancelled -> onDismiss()
                            BiometricEnrollOutcome.Unavailable -> error = strings.biometricInvalidated
                            is BiometricEnrollOutcome.Failed -> error = outcome.message
                        }
                    }
                },
                enabled = password.isNotBlank() && !busy
            ) {
                Text(strings.confirm)
            }
        },
        dismissButton = {
            TextButton(enabled = !busy, onClick = onDismiss) { Text(strings.cancel) }
        }
    )
}

@Composable
internal fun ChangeMasterPasswordDialog(
    container: AppContainer,
    onDismiss: () -> Unit
) {
    val strings = LocalStrings.current
    val resetting = remember { container.secrets.canResetMasterPassword() }
    var current by remember { mutableStateOf("") }
    var next by remember { mutableStateOf("") }
    var confirmation by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }

    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }

    fun save() {
        if (busy) return
        when {
            next.length < MIN_MASTER_PASSWORD_LENGTH -> error = strings.masterPasswordTooWeak
            next != confirmation -> error = strings.masterPasswordMismatch
            else -> {
                busy = true
                val oldValue = current
                val newValue = next
                scope.launch {
                    try {
                        val changed = when {
                            resetting -> container.resetMasterPassword(newValue)
                            else -> container.changeMasterPassword(oldValue, newValue)
                        } ?: return@launch
                        if (changed) onDismiss() else error = strings.wrongCurrentPassword
                    } catch (_: DuressPasswordConflictException) {
                        error = strings.masterIsDuressPassword
                    } finally {
                        busy = false
                    }
                }
            }
        }
    }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text(if (resetting) strings.resetMasterPasswordTitle else strings.settingsChangeMasterPassword) },
        text = {
            Column {
                if (resetting) {
                    Text(strings.resetMasterPasswordBody, style = MaterialTheme.typography.bodyMedium)
                } else {
                    PasswordField(
                        enabled = !busy,
                        value = current,
                        onValueChange = { current = it; error = null },
                        label = strings.currentPasswordLabel,
                        imeAction = ImeAction.Next,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
                Spacer(Modifier.height(8.dp))
                PasswordField(
                    enabled = !busy,
                    value = next,
                    onValueChange = { next = it; error = null },
                    label = strings.newPasswordLabel,
                    imeAction = ImeAction.Next,
                    modifier = Modifier.fillMaxWidth()
                )
                Spacer(Modifier.height(8.dp))
                PasswordField(
                    enabled = !busy,
                    value = confirmation,
                    onValueChange = { confirmation = it; error = null },
                    label = strings.masterPasswordConfirmLabel,
                    onImeAction = { save() },
                    modifier = Modifier.fillMaxWidth()
                )
                error?.let {
                    Spacer(Modifier.height(8.dp))
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            TextButton(enabled = !busy, onClick = { save() }) { Text(strings.save) }
        },
        dismissButton = {
            TextButton(enabled = !busy, onClick = onDismiss) { Text(if (resetting) strings.later else strings.cancel) }
        }
    )
}

@Composable
internal fun DuressPasswordDialog(
    container: AppContainer,
    hasDuress: Boolean,
    onChanged: () -> Unit,
    onDismiss: () -> Unit
) {
    val strings = LocalStrings.current
    var password by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    fun update(value: String?) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                val worker = if (value == null) Dispatchers.IO else Dispatchers.Default
                container.inSession(worker) {
                    if (value == null) container.secrets.clearDuressPassword()
                    else container.secrets.setDuressPassword(value)
                } ?: return@launch
                onChanged()
                onDismiss()
            } catch (_: DuressPasswordConflictException) {
                error = strings.duressIsMasterPassword
            } finally {
                busy = false
            }
        }
    }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text(strings.settingsDuressPassword) },
        text = {
            Column {
                Text(strings.settingsDuressPasswordBody, style = MaterialTheme.typography.bodyMedium)
                Spacer(Modifier.height(12.dp))
                PasswordField(
                    enabled = !busy,
                    value = password,
                    onValueChange = { password = it; error = null },
                    label = strings.duressPasswordLabel,
                    isError = error != null,
                    modifier = Modifier.fillMaxWidth()
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    strings.duressPasswordWarning,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                error?.let {
                    Spacer(Modifier.height(8.dp))
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    if (password.length < MIN_MASTER_PASSWORD_LENGTH) {
                        error = strings.masterPasswordTooWeak
                        return@TextButton
                    }
                    update(password)
                },
                enabled = !busy && password.isNotBlank()
            ) {
                Text(strings.save)
            }
        },
        dismissButton = {
            if (hasDuress) {
                TextButton(onClick = {
                    update(null)
                }) {
                    Text(strings.settingsRemoveDuress, color = MaterialTheme.colorScheme.error)
                }
            } else {
                TextButton(enabled = !busy, onClick = onDismiss) { Text(strings.cancel) }
            }
        }
    )
}
