package net.wault.crypto

actual fun platformCrypto(): CryptoApi = JvmCrypto()

actual fun platformPq(): PqCrypto = JvmPqCrypto()
