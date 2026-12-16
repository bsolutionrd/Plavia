package com.music.plavia.ui.screens

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.core.content.pm.PackageInfoCompat
import com.music.plavia.R
import com.music.plavia.auth.AuthStore
import com.music.plavia.data.model.Account
import com.music.plavia.data.sources.SourceRegistry
import androidx.compose.ui.res.stringResource
import java.util.Locale

internal const val SUPPORT_EMAIL = "soporte@perezsystems.com"
private const val SUBJECT_LIMIT = 120
private const val MESSAGE_LIMIT = 5_000

private val EMAIL_ADDRESS = Regex("^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$")

/** A reply address, and nothing that merely contains an @. */
internal fun isSupportEmail(value: String): Boolean = EMAIL_ADDRESS.matches(value.trim())

/**
 * The name shown for one enabled source.
 *
 * A label the user typed is fine. A URL, a query, or anything that looks like
 * a credential is not: the kind's own name ("Addon", "YouTube Music") stands
 * in, so a server address never leaves the device in this mail.
 */
internal fun supportSourceName(label: String, fallback: String): String {
    val trimmed = label.trim()
    val unsafe = trimmed.contains("://") || trimmed.contains('@') || trimmed.contains('?') ||
        trimmed.contains('=') ||
        Regex("(?i)(token|key|password|secret)").containsMatchIn(trimmed)
    return if (trimmed.isEmpty() || unsafe) fallback else trimmed
}

/** The block under the message. No tokens, no addon URLs, no account data. */
internal fun supportDiagnostics(
    versionName: String,
    versionCode: Long,
    model: String,
    androidRelease: String,
    sdk: Int,
    language: String,
    sources: List<String>,
): String = buildString {
    appendLine("App: Plavia")
    appendLine("Version: $versionName ($versionCode)")
    appendLine("Model: $model")
    appendLine("Android: $androidRelease (SDK $sdk)")
    appendLine("Language: $language")
    append("Sources: ${sources.joinToString(", ").ifBlank { "—" }}")
}

/** The body, in the shape the mail app is handed. */
internal fun supportEmailBody(
    name: String,
    email: String,
    message: String,
    diagnostics: String?,
): String = buildString {
    appendLine("Nombre: ${name.trim()}")
    appendLine("Correo: ${email.trim()}")
    appendLine()
    appendLine(message.trim())
    if (diagnostics != null) {
        appendLine()
        appendLine("— Información técnica —")
        append(diagnostics)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SupportSheet(
    account: Account?,
    onDismiss: () -> Unit,
    /** Called immediately before the mail app is opened, so the return notice is armed first. */
    onMailOpening: () -> Unit,
    /** The mail app did not open after all. Drops the return notice. */
    onMailCancelled: () -> Unit,
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val prefill = remember(account?.name, account?.email) { supportPrefill(context, account) }
    var name by remember { mutableStateOf(prefill.name) }
    var email by remember { mutableStateOf(prefill.email) }
    var subject by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var attachDiagnostics by remember { mutableStateOf(true) }
    var emailTouched by remember { mutableStateOf(false) }
    var subjectTouched by remember { mutableStateOf(false) }
    var messageTouched by remember { mutableStateOf(false) }
    var noMailApp by remember { mutableStateOf(false) }
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    val emailValid = isSupportEmail(email)
    val subjectValid = subject.trim().isNotEmpty() && subject.trim().length <= SUBJECT_LIMIT
    val messageValid = message.trim().isNotEmpty()
    val canSend = emailValid && subjectValid && messageValid

    val diagnostics = remember(attachDiagnostics) {
        if (!attachDiagnostics) null else currentDiagnostics(context)
    }
    fun body() = supportEmailBody(name, email, message, diagnostics)
    fun clearForm() {
        name = prefill.name
        email = prefill.email
        subject = ""
        message = ""
        attachDiagnostics = true
        emailTouched = false
        subjectTouched = false
        messageTouched = false
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.background,
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(bottom = 28.dp),
        ) {
            SettingsPageTitle(stringResource(R.string.support))
            SupportField(
                value = name,
                onValueChange = { name = it },
                label = stringResource(R.string.support_name),
                capitalization = KeyboardCapitalization.Words,
            )
            SupportField(
                value = email,
                onValueChange = { email = it },
                label = stringResource(R.string.support_email),
                keyboard = KeyboardType.Email,
                error = if (emailTouched && email.isNotBlank() && !emailValid) {
                    stringResource(R.string.support_email_invalid)
                } else {
                    null
                },
                onFocusLost = { emailTouched = true },
            )
            SupportField(
                value = subject,
                onValueChange = { if (it.length <= SUBJECT_LIMIT) subject = it },
                label = stringResource(R.string.support_subject),
                capitalization = KeyboardCapitalization.Sentences,
                error = if (subjectTouched && !subjectValid) {
                    stringResource(R.string.support_subject_required)
                } else {
                    null
                },
                onFocusLost = { subjectTouched = true },
            )
            SupportField(
                value = message,
                onValueChange = { if (it.length <= MESSAGE_LIMIT) message = it },
                label = stringResource(R.string.support_message),
                singleLine = false,
                capitalization = KeyboardCapitalization.Sentences,
                error = if (messageTouched && !messageValid) {
                    stringResource(R.string.support_message_required)
                } else {
                    null
                },
                onFocusLost = { messageTouched = true },
            )
            Text(
                text = "${message.length} / $MESSAGE_LIMIT",
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 24.dp, end = 24.dp, top = 4.dp),
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 8.dp, end = 20.dp, top = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Checkbox(
                    checked = attachDiagnostics,
                    onCheckedChange = { attachDiagnostics = it },
                )
                Text(
                    text = stringResource(R.string.support_attach_diagnostics),
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onBackground,
                )
            }
            Spacer(Modifier.height(16.dp))
            Box(Modifier.padding(horizontal = 20.dp)) {
                PrimaryButton(
                    text = stringResource(R.string.support_send),
                    enabled = canSend,
                    onClick = {
                        val intent = supportIntent(subject.trim(), body())
                        val mailApps = runCatching {
                            context.packageManager.queryIntentActivities(intent, 0)
                        }.getOrDefault(emptyList())
                        if (mailApps.isEmpty()) {
                            noMailApp = true
                        } else {
                            try {
                                onMailOpening()
                                context.startActivity(intent)
                                clearForm()
                                onDismiss()
                            } catch (_: ActivityNotFoundException) {
                                onMailCancelled()
                                noMailApp = true
                            }
                        }
                    },
                )
            }
        }
    }

    if (noMailApp) {
        val written = body()
        AlertDialog(
            onDismissRequest = { noMailApp = false },
            title = { Text(stringResource(R.string.support_no_mail_title)) },
            text = { Text(stringResource(R.string.support_no_mail_body, SUPPORT_EMAIL)) },
            confirmButton = {
                TextButton(onClick = { clipboard.setText(AnnotatedString(SUPPORT_EMAIL)) }) {
                    Text(stringResource(R.string.support_copy_address))
                }
            },
            dismissButton = {
                TextButton(onClick = {
                    clipboard.setText(AnnotatedString(written))
                    clearForm()
                    noMailApp = false
                    onDismiss()
                }) {
                    Text(stringResource(R.string.support_copy_message))
                }
            },
        )
    }
}

@Composable
private fun SupportField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    error: String? = null,
    singleLine: Boolean = true,
    keyboard: KeyboardType = KeyboardType.Text,
    capitalization: KeyboardCapitalization = KeyboardCapitalization.None,
    onFocusLost: () -> Unit = {},
) {
    var focused by remember { mutableStateOf(false) }
    OutlinedTextField(
        value = value,
        onValueChange = onValueChange,
        label = { Text(label) },
        singleLine = singleLine,
        minLines = if (singleLine) 1 else 4,
        isError = error != null,
        supportingText = error?.let { { Text(it) } },
        keyboardOptions = KeyboardOptions(keyboardType = keyboard, capitalization = capitalization),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 6.dp)
            .onFocusChanged { state ->
                if (state.isFocused) focused = true else if (focused) onFocusLost()
            },
    )
}

private data class SupportPrefill(val name: String, val email: String)

private fun supportPrefill(context: android.content.Context, account: Account?): SupportPrefill {
    val session = runCatching { AuthStore(context).activeSession }.getOrNull()
    val profile = session?.profiles?.firstOrNull { it.profileId == session.activeProfileId }?.name
        ?: session?.profiles?.firstOrNull()?.name
    val name = profile?.takeIf { it.isNotBlank() } ?: account?.name?.takeIf { it.isNotBlank() }.orEmpty()
    val email = account?.email?.takeIf { it.isNotBlank() }
        ?: session?.email?.takeIf { it.isNotBlank() }
        ?: ""
    return SupportPrefill(name, email)
}

private fun currentDiagnostics(context: android.content.Context): String {
    val info = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
    val sources = runCatching {
        SourceRegistry.configs.value
            .filter { it.enabled }
            .map { supportSourceName(it.label, it.kind.label) }
            .distinct()
    }.getOrDefault(emptyList())
    val language = context.resources.configuration.locales.let { locales ->
        if (!locales.isEmpty) locales[0].toLanguageTag() else Locale.getDefault().toLanguageTag()
    }
    return supportDiagnostics(
        versionName = info?.versionName ?: "—",
        versionCode = info?.let { PackageInfoCompat.getLongVersionCode(it) } ?: 0L,
        model = listOf(Build.MANUFACTURER, Build.MODEL).filter { it.isNotBlank() }.joinToString(" "),
        androidRelease = Build.VERSION.RELEASE ?: "—",
        sdk = Build.VERSION.SDK_INT,
        language = language,
        sources = sources,
    )
}

internal fun supportIntent(subject: String, body: String): Intent =
    Intent(Intent.ACTION_SENDTO).apply {
        data = Uri.parse("mailto:")
        putExtra(Intent.EXTRA_EMAIL, arrayOf(SUPPORT_EMAIL))
        putExtra(Intent.EXTRA_SUBJECT, "[Plavia Android] $subject")
        putExtra(Intent.EXTRA_TEXT, body)
    }
