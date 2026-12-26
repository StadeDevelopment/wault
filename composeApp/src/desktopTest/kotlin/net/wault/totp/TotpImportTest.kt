package net.wault.totp

import net.wault.item.TotpSecret
import net.wault.crypto.base32ToBytes
import net.wault.item.TotpAlgorithm
import kotlin.io.encoding.Base64
import kotlin.io.encoding.ExperimentalEncodingApi
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(ExperimentalEncodingApi::class)
class TotpImportTest {

    private fun varint(value: Int): ByteArray {
        var v = value
        val out = ArrayList<Byte>()
        while (true) {
            val b = v and 0x7F
            v = v ushr 7
            if (v == 0) {
                out.add(b.toByte()); break
            }
            out.add((b or 0x80).toByte())
        }
        return out.toByteArray()
    }

    private fun lengthDelimited(field: Int, payload: ByteArray): ByteArray =
        varint((field shl 3) or 2) + varint(payload.size) + payload

    private fun varintField(field: Int, value: Int): ByteArray =
        varint((field shl 3) or 0) + varint(value)

    /** Builds a Google Authenticator migration payload the same way the real export does. */
    private fun googlePayload(
        secret: ByteArray,
        name: String,
        issuer: String,
        algorithm: Int = 1,
        digits: Int = 1,
        type: Int = 2
    ): String {
        val params = lengthDelimited(1, secret) +
            lengthDelimited(2, name.encodeToByteArray()) +
            lengthDelimited(3, issuer.encodeToByteArray()) +
            varintField(4, algorithm) +
            varintField(5, digits) +
            varintField(6, type)
        val body = lengthDelimited(1, params)
        val encoded = Base64.Default.encode(body)
        val escaped = encoded.replace("+", "%2B").replace("/", "%2F").replace("=", "%3D")
        return "otpauth-migration://offline?data=$escaped"
    }

    @Test
    fun `a single otpauth uri imports`() {
        val preview = TotpImport.preview("otpauth://totp/GitHub:eren?secret=JBSWY3DPEHPK3PXP&issuer=GitHub")
        assertNotNull(preview)
        assertEquals(TotpImportFormat.OtpAuthUri, preview.format)
        assertEquals(1, preview.codes.size)
        assertEquals("JBSWY3DPEHPK3PXP", preview.codes[0].secret.secret)
        assertEquals("GitHub", preview.codes[0].secret.issuer)
    }

    @Test
    fun `several uris on separate lines all import`() {
        val payload = """
            otpauth://totp/One:a?secret=JBSWY3DPEHPK3PXP&issuer=One
            otpauth://totp/Two:b?secret=KRSXG5CTMVRXEZLU&issuer=Two
        """.trimIndent()
        val preview = TotpImport.preview(payload)
        assertNotNull(preview)
        assertEquals(2, preview.codes.size)
    }

    @Test
    fun `a google authenticator export decodes to the same secret`() {
        val raw = "JBSWY3DPEHPK3PXP".base32ToBytes()
        val preview = TotpImport.preview(googlePayload(raw, "eren", "GitHub"))

        assertNotNull(preview)
        assertEquals(TotpImportFormat.GoogleAuthenticator, preview.format)
        assertEquals(1, preview.codes.size)

        val imported = preview.codes[0].secret
        assertEquals("JBSWY3DPEHPK3PXP", imported.secret)
        assertEquals("GitHub", imported.issuer)
        assertEquals("eren", imported.account)
        assertEquals(6, imported.digits)
        assertEquals(TotpAlgorithm.Sha1, imported.algorithm)
    }

    @Test
    fun `a google export carries sha256 and eight digits through`() {
        val raw = "JBSWY3DPEHPK3PXP".base32ToBytes()
        val preview = TotpImport.preview(
            googlePayload(raw, "a", "Svc", algorithm = 2, digits = 2)
        )
        assertNotNull(preview)
        val imported = preview.codes[0].secret
        assertEquals(TotpAlgorithm.Sha256, imported.algorithm)
        assertEquals(8, imported.digits)
    }

    @Test
    fun `a google export skips counter based entries`() {
        val raw = "JBSWY3DPEHPK3PXP".base32ToBytes()
        val preview = TotpImport.preview(googlePayload(raw, "a", "Svc", type = 1))
        assertNull(preview, "an HOTP-only export has nothing a TOTP vault can use")
    }

    @Test
    fun `an imported google secret still generates a working code`() {
        val raw = "JBSWY3DPEHPK3PXP".base32ToBytes()
        val preview = TotpImport.preview(googlePayload(raw, "eren", "GitHub"))
        assertNotNull(preview)

        val totp = Totp(net.wault.crypto.platformCrypto())
        val direct = totp.hotp(
            net.wault.item.TotpSecret(secret = "JBSWY3DPEHPK3PXP"),
            counter = 1
        )
        val roundTripped = totp.hotp(preview.codes[0].secret, counter = 1)

        assertEquals(
            direct,
            roundTripped,
            "a secret that survives export and import must produce the same code"
        )
    }

    @Test
    fun `an aegis backup imports`() {
        val payload = """
            {"version":1,"header":{},"db":{"version":2,"entries":[
              {"type":"totp","uuid":"x","name":"eren","issuer":"GitHub","info":{"secret":"JBSWY3DPEHPK3PXP","algo":"SHA1","digits":6,"period":30}}
            ]}}
        """.trimIndent()
        val preview = TotpImport.preview(payload)
        assertNotNull(preview)
        assertEquals(TotpImportFormat.Aegis, preview.format)
        assertEquals("JBSWY3DPEHPK3PXP", preview.codes[0].secret.secret)
        assertEquals("GitHub", preview.codes[0].secret.issuer)
    }

    @Test
    fun `a 2fas backup imports`() {
        val payload = """
            {"services":[{"name":"GitHub","secret":"JBSWY3DPEHPK3PXP","otp":{"issuer":"GitHub","digits":6,"period":30}}],"schemaVersion":4}
        """.trimIndent()
        val preview = TotpImport.preview(payload)
        assertNotNull(preview)
        assertEquals(TotpImportFormat.TwoFas, preview.format)
        assertEquals("JBSWY3DPEHPK3PXP", preview.codes[0].secret.secret)
    }

    @Test
    fun `secrets are normalised so spaced keys still work`() {
        val payload = """[{"secret":"jbsw y3dp ehpk 3pxp","issuer":"Svc","name":"a"}]"""
        val preview = TotpImport.preview(payload)
        assertNotNull(preview)
        assertEquals("JBSWY3DPEHPK3PXP", preview.codes[0].secret.secret)
    }

    @Test
    fun `labels fall back sensibly`() {
        val preview = TotpImport.preview("otpauth://totp/JustAnAccount?secret=JBSWY3DPEHPK3PXP")
        assertNotNull(preview)
        assertTrue(preview.codes[0].label.isNotBlank())
    }

    @Test
    fun `junk is refused rather than imported as an empty list`() {
        assertNull(TotpImport.preview(""))
        assertNull(TotpImport.preview("hello world"))
        assertNull(TotpImport.preview("https://example.com"))
        assertNull(TotpImport.preview("otpauth-migration://offline?data=not-base64!!"))
    }

    @Test
    fun `a truncated google payload is refused rather than crashing`() {
        val raw = "JBSWY3DPEHPK3PXP".base32ToBytes()
        val full = googlePayload(raw, "eren", "GitHub")
        val data = full.substringAfter("data=")
        val truncated = "otpauth-migration://offline?data=" + data.take(data.length / 2)
        TotpImport.preview(truncated)
    }

    @Test
    fun `every aegis entry imports with its own algorithm and the rest are counted`() {
        val payload = """
            {"version":1,"header":{"slots":null},"db":{"version":3,"entries":[
              {"type":"totp","uuid":"a","name":"first","issuer":"One","note":"a } b","info":{"secret":"JBSWY3DPEHPK3PXP","algo":"SHA1","digits":6,"period":30}},
              {"type":"totp","uuid":"b","name":"second","issuer":"Two","info":{"secret":"KRSXG5CTMVRXEZLU","algo":"SHA256","digits":8,"period":60}},
              {"type":"totp","uuid":"c","name":"third","issuer":"Three","info":{"secret":"MFRGGZDFMZTWQ2LK","algo":"SHA512","digits":6,"period":30}},
              {"type":"hotp","uuid":"d","name":"counter","issuer":"Four","info":{"secret":"JBSWY3DPEHPK3PXP","algo":"SHA1","digits":6,"counter":1}},
              {"type":"steam","uuid":"e","name":"steam","issuer":"Five","info":{"secret":"JBSWY3DPEHPK3PXP","algo":"SHA1","digits":5,"period":30}}
            ]}}
        """.trimIndent()
        val preview = assertNotNull(TotpImport.preview(payload))
        assertEquals(TotpImportFormat.Aegis, preview.format)
        assertEquals(
            listOf(
                TotpSecret("JBSWY3DPEHPK3PXP", "One", "first", 6, 30, TotpAlgorithm.Sha1),
                TotpSecret("KRSXG5CTMVRXEZLU", "Two", "second", 8, 60, TotpAlgorithm.Sha256),
                TotpSecret("MFRGGZDFMZTWQ2LK", "Three", "third", 6, 30, TotpAlgorithm.Sha512)
            ),
            preview.codes.map { it.secret }
        )
        assertEquals(2, preview.skipped)
    }

    @Test
    fun `every 2fas service imports with its own algorithm and the rest are counted`() {
        val payload = """
            {"services":[
              {"name":"One","secret":"JBSWY3DPEHPK3PXP","otp":{"account":"first","issuer":"Issuer One","digits":6,"period":30,"algorithm":"SHA1","tokenType":"TOTP"}},
              {"name":"Two","secret":"KRSXG5CTMVRXEZLU","otp":{"account":"second","digits":8,"period":60,"algorithm":"SHA256","tokenType":"TOTP"}},
              {"name":"Three","secret":"JBSWY3DPEHPK3PXP","otp":{"digits":6,"counter":1,"algorithm":"SHA1","tokenType":"HOTP"}},
              {"name":"Four","secret":""}
            ],"schemaVersion":4}
        """.trimIndent()
        val preview = assertNotNull(TotpImport.preview(payload))
        assertEquals(TotpImportFormat.TwoFas, preview.format)
        assertEquals(
            listOf(
                TotpSecret("JBSWY3DPEHPK3PXP", "Issuer One", "One", 6, 30, TotpAlgorithm.Sha1),
                TotpSecret("KRSXG5CTMVRXEZLU", "", "Two", 8, 60, TotpAlgorithm.Sha256)
            ),
            preview.codes.map { it.secret }
        )
        assertEquals(2, preview.skipped)
    }

    @Test
    fun `an andotp list imports every entry`() {
        val payload = """
            [{"secret":"JBSWY3DPEHPK3PXP","issuer":"One","label":"first","digits":6,"type":"TOTP","algorithm":"SHA1","period":30},
             {"secret":"KRSXG5CTMVRXEZLU","issuer":"Two","label":"\\u015fifre \\"x\\"","digits":6,"type":"TOTP","algorithm":"SHA512","period":30}]
        """.trimIndent().replace("\\\\", "\\")
        val preview = assertNotNull(TotpImport.preview(payload))
        assertEquals(TotpImportFormat.AndOtp, preview.format)
        assertEquals(listOf("first", "\u015fifre \"x\""), preview.codes.map { it.secret.account })
        assertEquals(TotpAlgorithm.Sha512, preview.codes[1].secret.algorithm)
    }

    @Test
    fun `an encrypted or damaged backup is refused`() {
        assertNull(TotpImport.preview("""{"version":1,"header":{},"db":"c2VhbGVk"}"""))
        assertNull(TotpImport.preview("""{"services":[],"servicesEncrypted":"abc"}"""))
        assertNull(TotpImport.preview("""{"db":{"entries":[{"secret":"JBSWY3DPEHPK3PXP""""))
    }
}
