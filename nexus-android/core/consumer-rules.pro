# The JNI bridge (src/main/cpp/nexus_jni.c) finds these by name. R8 must keep the names and the members,
# or a release build cannot deliver events, open the device key, or report an error.
-keep class nexus.android.core.NexusClient {
    native <methods>;
    void onNativeEvent(...);
    void onNativeMedia(...);
}
-keep class nexus.android.core.KeyVault {
    public static byte[] seal(java.lang.String, byte[]);
    public static byte[] open(java.lang.String, byte[]);
}
-keep class nexus.android.core.NexusException {
    <init>(int, java.lang.String);
}
-keep class nexus.android.core.NexusUpdateCore {
    native <methods>;
}
