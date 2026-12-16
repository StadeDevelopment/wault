# Keep annotations and signatures that reflection-based libraries rely on.
-keepattributes *Annotation*, InnerClasses, Signature, Exceptions, EnclosingMethod

# kotlinx.serialization generates companion serializers that R8 cannot see are used.
# Without these the vault payloads, sync frames and pairing offers fail to decode.
-keepclassmembers class kotlinx.serialization.json.** { *** Companion; }
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class net.wault.**$$serializer { *; }
-keepclassmembers class net.wault.** { *** Companion; }
-keepclasseswithmembers class net.wault.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keepclassmembers @kotlinx.serialization.Serializable class net.wault.** {
    *** Companion;
    *** INSTANCE;
    kotlinx.serialization.KSerializer serializer(...);
}
-dontnote kotlinx.serialization.**

# Sealed hierarchies serialised polymorphically (ItemContent, SyncMessage, PairingMessage).
-keep class net.wault.item.ItemContent { *; }
-keep class net.wault.item.ItemContent$* { *; }
-keep class net.wault.sync.SyncMessage { *; }
-keep class net.wault.sync.SyncMessage$* { *; }
-keep class net.wault.sync.PairingMessage { *; }
-keep class net.wault.sync.PairingMessage$* { *; }

# BouncyCastle resolves algorithms by name at runtime.
-keep class org.bouncycastle.** { *; }
-dontwarn org.bouncycastle.**
-dontwarn javax.naming.**

# Ktor networking used by the LAN and Tor transports.
-keep class io.ktor.** { *; }
-keepclassmembers class io.ktor.** { volatile <fields>; }
-dontwarn io.ktor.**

-keep class app.cash.sqldelight.** { *; }
-dontwarn app.cash.sqldelight.**

-dontwarn org.slf4j.**
-dontwarn java.lang.management.**
-dontwarn kotlinx.coroutines.**

# Entry points the framework instantiates by name.
-keep class net.wault.MainActivity { *; }
-keep class net.wault.WaultApplication { *; }
-keep class net.wault.autofill.WaultAutofillService { *; }
-keep class net.wault.autofill.AutofillUnlockActivity { *; }
-keep class net.wault.autofill.WaultAccessibilityService { *; }
-keep class net.wault.autofill.AccessibilityFillActivity { *; }

-keep class com.sun.jna.Callback { *; }
-keep class com.sun.jna.Callback$UncaughtExceptionHandler { *; }
-keep class com.sun.jna.CallbackReference { *; }
-keep class com.sun.jna.CallbackReference$AttachOptions { *; }
-keep class com.sun.jna.FromNativeConverter { *; }
-keep class com.sun.jna.IntegerType { *; }
-keep class com.sun.jna.JNIEnv { *; }
-keep class com.sun.jna.LastErrorException { *; }
-keep class com.sun.jna.Native {
    <fields>;
    static void dispose();
    static java.lang.String toString(...);
    static com.sun.jna.Library load(...);
    static byte[] getBytes(...);
    static char[] toCharArray(java.lang.String);
    static *** fromNative(...);
    static java.lang.Class nativeType(java.lang.Class);
    static java.lang.Object toNative(...);
    static long open(java.lang.String);
    static void detach(boolean);
}
-keep class com.sun.jna.Native$ffi_callback { *; }
-keep class com.sun.jna.NativeMapped { *; }
-keep class com.sun.jna.Pointer { *; }
-keep class com.sun.jna.PointerType { *; }
-keep class com.sun.jna.Structure { *; }
-keep class com.sun.jna.Structure$ByValue { *; }
-keep class com.sun.jna.** { *; }
-dontwarn java.awt.Component
-dontwarn java.awt.GraphicsEnvironment
-dontwarn java.awt.HeadlessException
-dontwarn java.awt.Window
-keep class com.sun.jna.Structure$FFIType$FFITypes { *; }
-keep class com.sun.jna.ToNativeConverter { *; }
-keep class com.sun.jna.WString { *; }
-keep @interface com.sun.jna.Structure$FieldOrder
-keep,allowobfuscation,allowshrinking @com.sun.jna.Structure$FieldOrder class *
-keepclassmembers class * extends com.sun.jna.Structure {
    public <fields>;
    public <init>();
}
-keepclassmembers interface * extends com.sun.jna.Callback {
    <methods>;
}
-keepclassmembers class * implements com.sun.jna.Callback {
    <methods>;
}
