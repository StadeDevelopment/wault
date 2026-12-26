package net.wault.totp

import net.wault.crypto.toBase32
import net.wault.item.TotpAlgorithm
import net.wault.item.TotpSecret
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

data class ImportedCode(
    val secret: TotpSecret,
    val label: String
)

enum class TotpImportFormat(val displayName: String) {
    OtpAuthUri("otpauth"),
    GoogleAuthenticator("Google Authenticator"),
    Aegis("Aegis"),
    TwoFas("2FAS"),
    AndOtp("andOTP")
}

data class TotpImportPreview(
    val format: TotpImportFormat,
    val codes: List<ImportedCode>,
    val skipped: Int
)

object TotpImport {

    fun preview(payload: String): TotpImportPreview? {
        val text = payload.trim()
        if (text.isEmpty()) return null

        migration(text)?.let { return it }
        uris(text)?.let { return it }
        json(text)?.let { return it }
        return null
    }

    private fun uris(text: String): TotpImportPreview? {
        val lines = text.lines().map { it.trim() }.filter { it.isNotEmpty() }
        if (lines.isEmpty()) return null
        if (lines.none { it.startsWith("otpauth://", ignoreCase = true) }) return null

        var skipped = 0
        val codes = lines.mapNotNull { line ->
            if (!line.startsWith("otpauth://", ignoreCase = true)) {
                skipped += 1
                return@mapNotNull null
            }
            val secret = OtpAuthUri.parse(line)
            if (secret == null) {
                skipped += 1
                null
            } else {
                ImportedCode(secret, labelFor(secret))
            }
        }
        if (codes.isEmpty()) return null
        return TotpImportPreview(TotpImportFormat.OtpAuthUri, codes, skipped)
    }

    private fun migration(text: String): TotpImportPreview? {
        if (!text.startsWith("otpauth-migration://", ignoreCase = true)) return null
        val data = queryParam(text, "data") ?: return null
        val bytes = decodeMigrationData(OtpAuthUri.percentDecode(data)) ?: return null
        val parsed = runCatching { GoogleAuthenticatorPayload.parse(bytes) }.getOrNull() ?: return null
        if (parsed.codes.isEmpty()) return null
        return TotpImportPreview(TotpImportFormat.GoogleAuthenticator, parsed.codes, parsed.skipped)
    }

    private fun json(text: String): TotpImportPreview? {
        val root = runCatching { Json.parseToJsonElement(text) }.getOrNull() ?: return null
        val document = root as? JsonObject
        val (format, entries) = when {
            document != null && "db" in document ->
                TotpImportFormat.Aegis to (document["db"] as? JsonObject)?.get("entries")
            document != null && "services" in document -> TotpImportFormat.TwoFas to document["services"]
            document != null -> TotpImportFormat.AndOtp to JsonArray(listOf(document))
            else -> TotpImportFormat.AndOtp to root
        }
        val records = entries as? JsonArray ?: return null
        val codes = records.mapNotNull { record ->
            (record as? JsonObject)?.let { BackupEntry(it).secret() }?.let { ImportedCode(it, labelFor(it)) }
        }
        if (codes.isEmpty()) return null
        return TotpImportPreview(format, codes, records.size - codes.size)
    }

    private fun decodeMigrationData(value: String): ByteArray? {
        val alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        val cleaned = value.trim()
            .replace(' ', '+')
            .replace('-', '+')
            .replace('_', '/')
            .filterNot { it == '\n' || it == '\r' || it == '\t' }
            .trimEnd('=')
        if (cleaned.isEmpty()) return null

        val out = ArrayList<Byte>(cleaned.length * 3 / 4 + 3)
        var buffer = 0
        var bits = 0
        for (ch in cleaned) {
            val index = alphabet.indexOf(ch)
            if (index < 0) return null
            buffer = (buffer shl 6) or index
            bits += 6
            if (bits >= 8) {
                bits -= 8
                out.add(((buffer shr bits) and 0xFF).toByte())
            }
        }
        return out.toByteArray()
    }

    internal fun labelFor(secret: TotpSecret): String = when {
        secret.issuer.isNotBlank() && secret.account.isNotBlank() ->
            "${secret.issuer} (${secret.account})"
        secret.issuer.isNotBlank() -> secret.issuer
        secret.account.isNotBlank() -> secret.account
        else -> "Authenticator"
    }

    private fun queryParam(uri: String, name: String): String? {
        val query = uri.substringAfter('?', "")
        if (query.isEmpty()) return null
        for (pair in query.split('&')) {
            val key = pair.substringBefore('=')
            if (key == name) return pair.substringAfter('=', "")
        }
        return null
    }
}

private class BackupEntry(entry: JsonObject) {
    private val scopes = listOf(entry) + listOf("info", "otp").mapNotNull { entry[it] as? JsonObject }

    fun secret(): TotpSecret? {
        val value = text("secret")?.takeIf { it.isNotBlank() } ?: return null
        val type = text("type") ?: text("tokenType") ?: "totp"
        if (!type.equals("totp", ignoreCase = true)) return null
        return TotpSecret(
            secret = OtpAuthUri.normalized(value),
            issuer = text("issuer").orEmpty(),
            account = text("name") ?: text("account") ?: text("label") ?: "",
            digits = number("digits") ?: 6,
            periodSeconds = number("period") ?: 30,
            algorithm = OtpAuthUri.algorithm(text("algorithm") ?: text("algo"))
        )
    }

    private fun primitives(key: String) = scopes.asSequence().mapNotNull { it[key] as? JsonPrimitive }

    private fun text(key: String): String? = primitives(key).firstOrNull { it.isString }?.content

    private fun number(key: String): Int? = primitives(key).filterNot { it.isString }.firstNotNullOfOrNull { it.intOrNull }
}

internal object GoogleAuthenticatorPayload {

    data class Result(val codes: List<ImportedCode>, val skipped: Int)

    fun parse(bytes: ByteArray): Result {
        val codes = ArrayList<ImportedCode>()
        var skipped = 0
        val reader = ProtoReader(bytes)

        while (reader.hasMore()) {
            val (field, wire) = reader.readTag() ?: break
            if (field == 1 && wire == 2) {
                val chunk = reader.readBytes() ?: break
                val parameters = parseParameters(chunk)
                if (parameters == null) skipped += 1 else codes.add(parameters)
            } else {
                if (!reader.skip(wire)) break
            }
        }
        return Result(codes, skipped)
    }

    private fun parseParameters(bytes: ByteArray): ImportedCode? {
        val reader = ProtoReader(bytes)
        var secretBytes: ByteArray? = null
        var name = ""
        var issuer = ""
        var algorithm = TotpAlgorithm.Sha1
        var digits = 6
        var isTotp = true

        while (reader.hasMore()) {
            val (field, wire) = reader.readTag() ?: break
            when {
                field == 1 && wire == 2 -> secretBytes = reader.readBytes() ?: return null
                field == 2 && wire == 2 -> name = reader.readBytes()?.decodeToString() ?: ""
                field == 3 && wire == 2 -> issuer = reader.readBytes()?.decodeToString() ?: ""
                field == 4 && wire == 0 -> {
                    algorithm = when (reader.readVarint()?.toInt()) {
                        2 -> TotpAlgorithm.Sha256
                        3 -> TotpAlgorithm.Sha512
                        else -> TotpAlgorithm.Sha1
                    }
                }
                field == 5 && wire == 0 -> {
                    digits = if (reader.readVarint()?.toInt() == 2) 8 else 6
                }
                field == 6 && wire == 0 -> {
                    isTotp = reader.readVarint()?.toInt() != 1
                }
                else -> if (!reader.skip(wire)) break
            }
        }

        val raw = secretBytes ?: return null
        if (raw.isEmpty()) return null
        if (!isTotp) return null

        val secret = TotpSecret(
            secret = raw.toBase32(),
            issuer = issuer,
            account = name,
            digits = digits,
            periodSeconds = 30,
            algorithm = algorithm
        )
        return ImportedCode(secret, TotpImport.labelFor(secret))
    }
}

internal class ProtoReader(private val bytes: ByteArray) {
    private var offset = 0

    fun hasMore(): Boolean = offset < bytes.size

    fun readTag(): Pair<Int, Int>? {
        val value = readVarint() ?: return null
        val field = (value ushr 3).toInt()
        val wire = (value and 0x7L).toInt()
        if (field == 0) return null
        return field to wire
    }

    fun readVarint(): Long? {
        var result = 0L
        var shift = 0
        while (offset < bytes.size && shift < 64) {
            val byte = bytes[offset].toInt() and 0xFF
            offset += 1
            result = result or ((byte and 0x7F).toLong() shl shift)
            if (byte and 0x80 == 0) return result
            shift += 7
        }
        return null
    }

    fun readBytes(): ByteArray? {
        val length = readVarint()?.toInt() ?: return null
        if (length < 0 || offset + length > bytes.size) return null
        val out = bytes.copyOfRange(offset, offset + length)
        offset += length
        return out
    }

    fun skip(wire: Int): Boolean = when (wire) {
        0 -> readVarint() != null
        1 -> { offset += 8; offset <= bytes.size }
        2 -> readBytes() != null
        5 -> { offset += 4; offset <= bytes.size }
        else -> false
    }
}
