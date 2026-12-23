# JNI looks up Pointer.peer by name. JNA also reflects on UniFFI structures and callbacks.
-keep class com.sun.jna.** { *; }
-keep class computer.iroh.** { *; }
# Desktop-only JNA Native.AWT references are unavailable on Android.
-dontwarn java.awt.Component
-dontwarn java.awt.GraphicsEnvironment
-dontwarn java.awt.HeadlessException
-dontwarn java.awt.Window
