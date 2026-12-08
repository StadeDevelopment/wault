package net.wault.crypto

actual fun platformCrypto(): CryptoApi = JvmCrypto()
