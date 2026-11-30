# libtorrent4j uses JNI/SWIG callbacks from native code; R8 must not rename or strip them.
-keep class org.libtorrent4j.** { *; }
-keepclassmembers class org.libtorrent4j.** { *; }
-dontwarn org.libtorrent4j.**
