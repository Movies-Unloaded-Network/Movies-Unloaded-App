# Kept classes: Flutter engine entry points, plugin registrants and
# Firebase SDKs (their own consumer-rules cover the rest). Everything
# else is fair game for R8 shrinking/obfuscation.
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class com.google.firebase.** { *; }
-keep class com.google.android.gms.** { *; }
# Play Feature Delivery (deferred components) is not used — Flutter's
# embedding only references these types reflectively. Suppress, don't keep.
-dontwarn com.google.android.play.core.**
# WebView bridge (AddJavascriptInterface surface) must keep its shape.
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}
# shared_preferences_android 2.5+ talks to Java over JNI (dartjni).
# Lookups are by name, so R8 must not strip or rename these classes —
# without this the app throws NoSuchMethodError on every prefs read and
# every settings switch silently disappears.
-keep class io.flutter.plugins.sharedpreferences.** { *; }
-keep class io.flutter.plugins.pathprovider.** { *; }
-keep class com.github.dart_lang.jni.** { *; }
# Belt and braces: every plugin class is fair game for JNI lookup.
-keep class io.flutter.plugins.** { *; }
-keepclasseswithmembers class * {
    native <methods>;
}
